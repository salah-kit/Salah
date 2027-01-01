import Foundation
import Observation
import SalahCore
import SalahWidgets
import SwiftUI
import UIKit
import WidgetKit

/// The order a changed preference reaches the surfaces outside the app.
///
/// The Live Activity is on screen now, so a new language or setting reaches it first. The
/// notifications take longer to schedule and aren't seen until they fire.
@MainActor struct IOSSurfaceRefresh {
  var activity: () async -> Void
  var notifications: () async -> Void

  /// A newer change cancels this one before its notifications are scheduled twice.
  func run() async {
    await activity()
    guard !Task.isCancelled else { return }
    await notifications()
  }
}

/// The composition root owns side effects. Views and domain state never construct system services.
@MainActor @Observable
final class IOSAppRuntime {
  let store: IOSAppStore
  let location: IOSLocationService
  let citySearch: IOSCitySearchService
  let notifications: IOSNotificationService
  let audio: IOSAudioService
  let activities: IOSActivityCoordinator
  let watch: IOSWatchSync
  private(set) var widgetError: String?
  @ObservationIgnored private let widgets: IOSWidgetPublisher
  @ObservationIgnored private let holdToPublish: IOSSettledAction.Hold
  @ObservationIgnored private lazy var publication = IOSSettledAction(
    whileOpen: { [weak self] in self?.foreground == true }, hold: holdToPublish,
    action: { [weak self] in self?.publishSettings() })
  @ObservationIgnored private let placeNamer: any IOSPlaceNaming
  @ObservationIgnored private var placeNameTask: Task<Void, Never>?
  @ObservationIgnored private var hadEnabledAlerts: Bool?
  @ObservationIgnored private var unanswered: IOSPlaceQuestion?
  @ObservationIgnored private var refreshTask: Task<Void, Never>?
  @ObservationIgnored private var stopObservation: DarwinSignal.Observation?
  @ObservationIgnored private var preferencesObservation: DarwinSignal.Observation?
  @ObservationIgnored private var foreground = false
  /// Whether Salah has just been started and doesn't know yet what for. Until its scene comes to
  /// the front, iOS says the same of a start for the screen as of one in the background.
  @ObservationIgnored private var isStarting = true
  /// Whether the next activation follows a launch or a stay in the background, rather than a
  /// moment under Control Center or a system alert.
  @ObservationIgnored private var returning = true
  /// Whether Salah was opened and hasn't published its settings since.
  @ObservationIgnored private var wasOpened = false
  @ObservationIgnored private let isTesting: Bool
  @ObservationIgnored private let backgroundWork: IOSBackgroundWork

  /// A test passes doubles for what iOS owns.
  init(
    configuration: IOSLaunchConfiguration = IOSLaunchConfiguration(),
    notifications: IOSNotificationService = IOSNotificationService(),
    activities: IOSActivityCoordinator = IOSActivityCoordinator(),
    watch: IOSWatchSync = IOSWatchSync(),
    backgroundWork: IOSBackgroundWork = IOSBackgroundWork(),
    audio: IOSAudioService = IOSAudioService(),
    widgets: IOSWidgetPublisher = IOSWidgetPublisher(),
    holdToPublish: @escaping IOSSettledAction.Hold = IOSSettledAction.backgroundTime
  ) {
    store = IOSAppStore(repository: configuration.repository, now: configuration.now)
    location = IOSLocationService()
    citySearch = IOSCitySearchService()
    self.notifications = notifications
    self.audio = audio
    self.activities = activities
    self.watch = watch
    self.backgroundWork = backgroundWork
    self.widgets = widgets
    self.holdToPublish = holdToPublish
    isTesting = configuration.isTesting
    placeNamer = configuration.isTesting ? IOSFixturePlaceNamer() : IOSMapKitPlaceNamer()
    connect()
    // iOS can launch Salah in the background for the watch's request, before any scene.
    watch.send(store.preferences)
  }

  private func connect() {
    store.onPreferencesChanged = { [weak self] _ in self?.preferencesChanged() }
    store.onStopPlayback = { [weak self] in self?.audio.stop() }
    store.onPlayPrayer = { [weak self] event in self?.play(event: event) }
    store.hasQueuedDua = { [audio] in audio.hasQueuedDua }
    location.onLocationChanged = { [weak self] location in
      guard let self, self.store.preferences.useCurrentLocation else { return }
      self.store.updatePreferences { $0.location = location }
    }
    location.onAuthorizationChanged = { [weak self] status in
      self?.store.setLocationPermission(status)
    }
    notifications.onAuthorizationChanged = { [weak self] status in
      guard let self else { return }
      let previous = self.store.notificationPermission
      self.store.setNotificationPermission(status)
      if previous != status { self.preferencesChanged() }
    }
    notifications.onOpenURL = { [weak self] url in self?.store.handle(url: url) }
    notifications.onRenew = { [weak self] in await self?.renewAlerts() }
    audio.onPlaybackChanged = { [weak self] playing in
      guard let self else { return }
      if !playing {
        self.store.setPlayback(nil)
      } else if var playback = self.store.playback {
        playback.isDua = self.audio.isPlayingDua
        self.store.setPlayback(playback)
      }
      self.publishPlayback()
      Task {
        await self.activities.refresh(settings: self.store.settings, isForeground: self.foreground)
      }
    }
    stopObservation = DarwinSignal.stopAudio.observe { [weak self] in self?.audio.stop() }
    IOSAudioStopper.stopInProcess = { [weak self] in await self?.stopFromIntent() }
    preferencesObservation = DarwinSignal(name: IOSSharedPreferencesStore.changedSignalName).observe
    {
      [weak self] in
      guard let self, !self.isTesting else { return }
      self.store.refresh()
      self.preferencesChanged()
    }
  }

  func activate() async {
    foreground = true
    isStarting = false
    store.refresh()
    if hadEnabledAlerts == nil { hadEnabledAlerts = store.preferences.hasEnabledAlerts }
    location.refreshAuthorization()
    if store.preferences.useCurrentLocation { location.requestLocation() }
    await notifications.refreshAuthorization()
    wasOpened = true
    publication.request()
    unanswered = nil
    namePlace()
    watch.send(store.preferences)
    // Coming back to Salah shows its activity again, even one the person swiped away. The
    // scene can leave the foreground while this waits.
    let returning = returning && foreground
    if foreground { self.returning = false }
    await activities.refresh(
      settings: store.settings, isForeground: foreground, returning: returning)
    await refreshNotifications()
    submitBackgroundWork()
  }

  /// `inBackground` is false while the scene is only inactive, under Control Center or an alert.
  func deactivate(inBackground: Bool = true) {
    // iOS can also start Salah in the background, for work Salah asked for. That start never
    // leaves the foreground, and must not replace the request that caused it.
    let leavesForeground = foreground
    foreground = false
    if inBackground { returning = true }
    // Widgets come into sight again, also in Notification Center and on the Lock Screen, where
    // the scene is only inactive.
    publication.finish()
    location.stopHeading()
    citySearch.cancel()
    if leavesForeground { submitBackgroundWork() }
  }

  /// iOS starts Salah without showing it for a cleared alert, for the watch's request and for a
  /// control. Each start renews the alerts, so they go on without anyone opening Salah.
  func renewAlertsAfterLaunch() {
    Task { await renew() }
  }

  /// Schedules the next days while Salah isn't on screen, and returns once they're in place. iOS
  /// runs Salah for that.
  func renewAlerts() async {
    isStarting = false
    await renew()
  }

  private func renew() async {
    guard !isTesting else { return }
    store.refresh()
    await refreshNotifications()
    if needsBackgroundWork { await backgroundWork.submitMissing() }
  }

  func runClock() async {
    var seconds = 0
    while !Task.isCancelled {
      let previousDay = store.today
      store.tick()
      if previousDay != store.today { preferencesChanged() }
      seconds += 1
      if seconds.isMultiple(of: 30) {
        await activities.refresh(settings: store.settings, isForeground: foreground)
      }
      do { try await Task.sleep(for: .seconds(1)) } catch { return }
    }
  }

  func timeContextChanged() {
    store.refresh()
    preferencesChanged()
  }

  private func preferencesChanged() {
    askForNotificationsIfAnAlertWasTurnedOn()
    if store.preferences.muteSounds { audio.stop() }
    audio.setVolume(store.preferences.playbackVolume)
    if !store.preferences.useCurrentLocation { location.cancelLocation() }
    publication.request()
    namePlace()
    watch.send(store.preferences)
    refreshTask?.cancel()
    refreshTask = Task { [weak self] in
      guard let self else { return }
      await IOSSurfaceRefresh(
        activity: {
          await self.activities.refresh(
            settings: self.store.settings, isForeground: self.foreground)
        },
        notifications: { await self.refreshNotifications() }
      ).run()
    }
  }

  /// Looks the saved place's name up in Salah's language when no name is kept for it yet,
  /// once for each place and language. Offline, the saved name stays until another place or
  /// language, or a return to the app, asks again.
  private func namePlace() {
    var seeded = store.preferences
    seeded.seedPlaceNames(deviceLanguageCode: IOSPreferences.deviceLanguageCode)
    if seeded != store.preferences {
      // Saving the names comes back here through the store's change.
      store.updatePreferences { $0.placeNames = seeded.placeNames }
      return
    }
    let preferences = store.preferences
    guard let location = preferences.location, preferences.needsPlaceName else { return }
    let languageCode = preferences.placeLanguageCode
    // A place the geocoder has no name for is asked about once for each return to the app.
    let asked = IOSPlaceQuestion(location: location, languageCode: languageCode)
    guard asked != unanswered else { return }
    let locale = preferences.language.locale
    placeNameTask?.cancel()
    placeNameTask = Task { [weak self] in
      guard let self else { return }
      let name = await self.placeNamer.name(of: location, in: locale)
      guard !Task.isCancelled else { return }
      guard let name else {
        self.unanswered = asked
        return
      }
      self.store.updatePreferences {
        $0.setPlaceName(name, languageCode: languageCode, for: location)
      }
    }
  }

  /// iOS suspends Salah soon after it leaves the screen, which would cut a plan off halfway.
  private func refreshNotifications() async {
    await IOSBackgroundTime.extend(for: "Schedule alerts") {
      await notifications.refresh(
        schedule: store.schedule, preferences: store.preferences,
        isOpen: isStarting ? nil : foreground)
    }
  }

  private func publishSettings() {
    // Without a location there are no settings to publish. Before setup the widgets have none,
    // and when the stored settings can't be read, the published ones are still the user's.
    guard let settings = store.settings else { return }
    defer { wasOpened = false }
    do {
      try widgets.publish(settings, afterOpening: wasOpened)
      widgetError = nil
    } catch {
      widgetError = String(describing: error)
    }
  }

  /// A person who chose Silent during setup was never asked about notifications. Turning the
  /// first alert on is when the question means something.
  private func askForNotificationsIfAnAlertWasTurnedOn() {
    let enabled = store.preferences.hasEnabledAlerts
    defer { hadEnabledAlerts = enabled }
    guard
      IOSAlertPermissionPolicy.asks(
        hadEnabledAlerts: hadEnabledAlerts, hasEnabledAlerts: enabled,
        status: store.notificationPermission, isSetUp: !store.needsOnboarding)
    else { return }
    Task { await notifications.requestAuthorization() }
  }

  /// Stop on the Live Activity or in Control Center: the audio stops and the activity shows
  /// it before the intent returns.
  private func stopFromIntent() async {
    audio.stop()
    store.setPlayback(nil)
    publishPlayback()
    await activities.refresh(settings: store.settings, isForeground: foreground)
  }

  private func publishPlayback() {
    do {
      try SharedValue.playback.save(
        store.playback, reloading: [SalahWidgetConstants.prayerTimesWidgetKind])
      let session: IOSPlaybackSession?
      if let playback = store.playback, let start = audio.playbackStartedAt,
        let end = audio.expectedPlaybackEnd
      {
        session = IOSPlaybackSession(
          playback: playback, startedAt: start, duration: end.timeIntervalSince(start))
      } else {
        session = nil
      }
      try SharedValue.iosPlayback.save(
        session, reloading: [SalahWidgetConstants.prayerTimesWidgetKind])
      ControlCenter.shared.reloadControls(ofKind: IOSControlKind.stopAudio)
    } catch {
      widgetError = String(describing: error)
    }
  }

  private func play(event: PrayerEvent) {
    guard !store.preferences.muteSounds else { return }
    let sound = store.preferences.alerts(for: event.kind, observance: event.observance).sound
    let dua: Bool
    switch sound {
    case .adhan, .adhan2, .fajrAdhan, .custom:
      dua = store.preferences.duaEnabled && event.kind != .sunrise
    case .none, .system, .softTone:
      dua = false
    }
    audio.play(sound, volume: store.preferences.playbackVolume, duaAfter: dua, locale: store.locale)
    guard audio.isPlaying else { return }
    store.setPlayback(SalahPlayback(event: event, slot: .alert))
    publishPlayback()
    guard let settings = store.settings else { return }
    Task { await activities.start(settings: settings) }
  }

  func registerBackgroundWork() {
    guard !isTesting else { return }
    backgroundWork.register { [weak self] identifier in
      await self?.runBackgroundWork(identifier)
    }
  }

  /// What iOS runs Salah for when it grants one of its requests.
  func runBackgroundWork(_ identifier: String) async {
    isStarting = false
    // The next run first, so there is one even if iOS ends this one early.
    submitBackgroundWork([identifier])
    store.refresh()
    // Ends an activity whose prayer has passed; a background wake never starts one.
    // Without settings (preferences it couldn't read) it leaves the activity alone.
    if let settings = store.settings {
      await activities.refresh(settings: settings, isForeground: false)
    }
    await refreshNotifications()
    publishSettings()
    watch.send(store.preferences)
  }

  private func submitBackgroundWork(
    _ identifiers: [String] = IOSBackgroundWork.identifiers
  ) {
    guard needsBackgroundWork else { return }
    backgroundWork.submit(identifiers)
  }

  /// Unreadable preferences keep the work, so a later read can still recover them.
  private var needsBackgroundWork: Bool {
    !isTesting && (store.preferences.location != nil || store.storedPreferencesUnreadable)
  }
}
