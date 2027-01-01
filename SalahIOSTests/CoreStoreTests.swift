import Foundation
import SalahCore
import SalahTimes
import SalahUI
import SwiftUI
import Testing

@Suite("iOS application state") @MainActor
struct CoreStoreTests {
  @Test func aFailedNotificationRequestBeforeConsentKeepsSetupRetryable() async {
    let center = ServiceNotificationCenter(failsAuthorization: true)
    center.setAuthorization(.notDetermined)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let files = IOSAudioFiles(
      audioDirectory: directory.appendingPathComponent("Audio"),
      soundsDirectory: directory.appendingPathComponent("Sounds"))
    let notifications = IOSNotificationService(center: center, files: files)
    let flow = IOSOnboardingFlow()
    flow.path = [.step(.notifications)]
    flow.requestingNotifications = true
    flow.finishNotificationRequest(await notifications.requestAuthorization())
    #expect(!flow.requestingNotifications && flow.notificationReply == .notDetermined)
    #expect(flow.path == [.step(.notifications)])
    flow.finishNotificationRequest(.denied)
    #expect(flow.notificationDenied && flow.path == [.step(.notifications)])
    flow.finishNotificationRequest(.authorized)
    #expect(!flow.notificationDenied && flow.path.last == .step(.reminders))
  }

  @Test func startClosesSetupOnceItIsFinished() {
    let store = IOSAppStore(repository: CoreMemoryPreferences())
    let flow = IOSOnboardingFlow()
    flow.path = [.step(.ready)]
    var closings = 0
    flow.finish(in: store) { closings += 1 }
    #expect(closings == 0 && flow.path == [.step(.location)], "There's no place to start with")
    store.select(location: Self.makkah)
    flow.finish(in: store) { closings += 1 }
    #expect(closings == 1 && !store.needsOnboarding)
  }

  /// `Setup` isn't observable, so SwiftUI hears of no change here. A sheet that only waits to hear
  /// of one stays, which looks like setup did in #89. This bundle has no window scene, and without
  /// one UIKit never finishes opening a sheet. So the test looks at what the sheet is told, not at
  /// the sheet closing. The journeys press Start on a real one.
  @Test func closingSetupMakesItsSheetAskAgain() async throws {
    final class Setup {
      var isNeeded = true
      var answer: Bool?
      var close: (() -> Void)?

      func ask() -> Bool {
        answer = isNeeded
        return isNeeded
      }
      func page(close: @escaping () -> Void) -> Color {
        self.close = close
        return .clear
      }
    }
    struct Root: View {
      let setup: Setup
      @State private var closings = 0
      var body: some View {
        Color.clear.setupSheet(isNeeded: setup.ask, closings: $closings, setup: setup.page)
      }
    }
    let setup = Setup()
    let host = UIHostingController(rootView: Root(setup: setup))
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
    window.rootViewController = host
    window.isHidden = false
    defer { window.isHidden = true }
    /// The limit is for a sheet that never asks: an overloaded machine has needed 28 seconds for
    /// less than this.
    func eventually(_ condition: () -> Bool) async throws -> Bool {
      let deadline = ContinuousClock.now.advanced(by: .seconds(60))
      while !condition(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(25))
      }
      return condition()
    }

    #expect(try await eventually { host.presentedViewController != nil && setup.close != nil })
    setup.isNeeded = false
    setup.close?()
    #expect(
      try await eventually { setup.answer == false }, "The sheet has to hear that setup is done")
  }

  @Test func newSetupPresentationPicksUpNotificationPermissionGrantedBetweenDisplays() async throws
  {
    let store = IOSAppStore(repository: CoreMemoryPreferences())
    store.select(location: Self.makkah)
    let flow = IOSOnboardingFlow()
    flow.path = [.step(.location), .step(.notifications)]
    flow.notificationReply = .denied
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let files = IOSAudioFiles(
      audioDirectory: directory.appendingPathComponent("Audio"),
      soundsDirectory: directory.appendingPathComponent("Sounds"))
    let notifications = IOSNotificationService(center: ServiceNotificationCenter(), files: files)
    await notifications.refreshAuthorization()
    #expect(notifications.status == .authorized)

    var appeared = false
    let host = UIHostingController(
      rootView: IOSOnboardingView(presentation: .formSheet, flow: flow, close: {})
        .environment(store).environment(IOSLocationService()).environment(notifications)
        .onAppear { appeared = true })
    // The standalone simulator test bundle has no UIWindowScene. Mounting in a window
    // runs SwiftUI's initial observers for the replacement presentation.
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 540, height: 760))
    window.rootViewController = host
    window.isHidden = false
    defer { window.isHidden = true }
    window.layoutIfNeeded()
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while flow.notificationDenied && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(host.view.window === window)
    #expect(appeared)
    #expect(!flow.notificationDenied)
    #expect(flow.path == [.step(.location), .step(.notifications), .step(.reminders)])
  }

  @Test func freshInstallDoesNotCalculateForAnInventedPlace() {
    let repository = CoreMemoryPreferences()
    let store = IOSAppStore(repository: repository)
    #expect(store.needsOnboarding)
    #expect(store.preferences.location == nil)
    #expect(store.display == nil)
    #expect(store.schedule == nil)
    store.completeOnboarding()
    #expect(store.onboardingStep == .location)
    #expect(!store.preferences.onboardingCompleted)
  }

  @Test func selectedLocationAndChoicesPersistAcrossConstruction() throws {
    let repository = CoreMemoryPreferences()
    let store = IOSAppStore(repository: repository)
    store.select(location: Self.makkah)
    store.updatePreferences {
      $0.language = .arabic
      $0.appearance = .dark
      $0.method = .preset(.ummAlQura)
      $0.notifications[.fajr]?.beforeEnabled = true
      $0.notifications[.fajr]?.beforeMinutes = 25
    }
    store.completeOnboarding()
    let restored = IOSAppStore(repository: repository)
    #expect(!restored.needsOnboarding)
    #expect(restored.isArabic)
    #expect(restored.preferences.location == Self.makkah)
    #expect(restored.settings?.alerts[.fajr]?.beforeMinutes == 25)
    #expect(restored.settings?.appearance == .dark)
    #expect(restored.schedule != nil)
  }

  /// The store settles a place's names with every edit: a new place files the geocoder's
  /// answer, and whole preferences arriving from the iPhone keep the names they carry.
  @Test func theStoreKeepsThePlacesNamesWithItsLocation() throws {
    let store = IOSAppStore(repository: CoreMemoryPreferences())
    store.select(location: Self.makkah)
    let makkah = try #require(Self.makkah.name)
    #expect(store.preferences.placeNames?.names.values.contains(makkah) == true)
    #expect(store.preferences.placeNames?.belongs(to: Self.makkah) == true)

    var sent = store.preferences
    sent.language = .arabic
    sent.location?.latitude += 0.25
    let moved = try #require(sent.location)
    sent.placeNames = IOSPlaceNames(
      latitude: moved.latitude, longitude: moved.longitude, names: ["ar": "مكة المكرمة"])
    let watch = IOSAppStore(repository: CoreMemoryPreferences())
    watch.select(location: Self.makkah)
    watch.updatePreferences { $0 = sent }
    #expect(watch.preferences.placeNames == sent.placeNames)
    #expect(watch.settings?.location.name == "مكة المكرمة")
  }

  @Test func fridayToggleEditsTheSameSettingsTheNamedEventUses() throws {
    let repository = CoreMemoryPreferences()
    let store = IOSAppStore(repository: repository)
    store.select(location: Self.makkah)
    store.updatePreferences {
      $0.jumuahOverrideEnabled = true
      $0.jumuahAlerts.atTime = false
      $0.notifications[.dhuhr]?.atTime = true
    }
    let day = CivilDay(year: 2026, month: 6, day: 5)
    let event = try #require(store.schedule?.day(day).day?[.dhuhr])
    #expect(event.observance == .jumuah)
    #expect(store.settings?.alerts(for: event).alert == false)
    store.toggleAlert(for: event)
    #expect(store.preferences.jumuahAlerts.atTime)
    #expect(store.preferences.notifications[.dhuhr]?.atTime == true)
    store.updatePreferences { $0.jumuahOverrideEnabled = false }
    #expect(store.settings?.alerts(for: event).alert == true)
  }

  @Test func sunriseDoesNotAcquireAPrayerApproachAndAfterIshaShowsTomorrow() throws {
    let repository = CoreMemoryPreferences()
    let store = IOSAppStore(repository: repository)
    store.select(location: Self.makkah)
    let day = CivilDay(year: 2026, month: 6, day: 2)
    let listed = try #require(store.schedule?.day(day).day)
    let sunrise = try #require(listed[.sunrise])
    store.tick(at: sunrise.time.addingTimeInterval(-120))
    #expect(store.display?.focus?.event.kind == .sunrise)
    #expect(store.display?.prayerState?.isApproaching == false)
    let isha = try #require(listed[.isha])
    store.tick(at: isha.time.addingTimeInterval(16 * 60))
    #expect(store.display?.focus?.event.kind == .fajr)
    #expect(store.display?.focusIsTomorrow == true)
  }

  @Test func fridayOverrideSeedsDhuhrOnceAndPreservesItsOwnEdits() {
    let store = IOSAppStore(repository: CoreMemoryPreferences())
    store.updatePreferences {
      $0.notifications[.dhuhr]?.beforeEnabled = true
      $0.notifications[.dhuhr]?.beforeMinutes = 20
    }
    store.setJumuahOverrideEnabled(true)
    #expect(store.preferences.jumuahAlerts.beforeMinutes == 20)
    store.updatePreferences { $0.jumuahAlerts.beforeMinutes = 30 }
    store.setJumuahOverrideEnabled(false)
    store.updatePreferences { $0.notifications[.dhuhr]?.beforeMinutes = 15 }
    store.setJumuahOverrideEnabled(true)
    #expect(store.preferences.jumuahAlerts.beforeMinutes == 30)
    #expect(store.preferences.alerts(for: .dhuhr).beforeMinutes == 15)
  }

  @Test func midnightAdvancesTodayButPreservesAnExplicitlySelectedHistoricalDay() {
    let repository = CoreMemoryPreferences()
    let store = IOSAppStore(repository: repository)
    store.select(location: Self.makkah)
    let first = CivilDay(year: 2026, month: 6, day: 2)
    let second = first.adding(days: 1)
    store.tick(at: first.start(in: Self.makkah.timeZone))
    store.selectedDay = first
    store.tick(at: second.start(in: Self.makkah.timeZone))
    #expect(store.selectedDay == second)
    store.selectedDay = first.adding(days: -2)
    store.tick(at: second.adding(days: 1).start(in: Self.makkah.timeZone))
    #expect(store.selectedDay == first.adding(days: -2))
  }

  @Test func deepLinksReachTheRequestedSettingsDestinationAndValidateCalendarDates() {
    let store = IOSAppStore(repository: CoreMemoryPreferences())
    store.handle(url: URL(string: "salah://settings/notifications")!)
    #expect(store.selectedTab == .settings)
    #expect(store.settingsPath == [.alerts])
    store.handle(url: URL(string: "salah://location")!)
    #expect(store.settingsPath == [.location])
    store.handle(url: URL(string: "salah://times?date=2026-06-02")!)
    #expect(store.selectedTab == .times)
    #expect(store.selectedDay == CivilDay(year: 2026, month: 6, day: 2))
    store.handle(url: URL(string: "salah://times?date=2026-02-30")!)
    #expect(store.selectedDay == CivilDay(year: 2026, month: 6, day: 2))
    store.handle(url: URL(string: "https://settings/sound")!)
    #expect(store.selectedTab == .times)
  }

  @Test func regularWidthSettingsSelectCalculationOnlyWhenNoCategoryIsSelected() {
    let store = IOSAppStore(repository: CoreMemoryPreferences())
    #expect(store.selectedSettingsDestination == nil)
    store.prepareSettingsForRegularWidth()
    #expect(store.settingsPath == [.calculation])
    store.handle(url: URL(string: "salah://settings/sound")!)
    store.prepareSettingsForRegularWidth()
    #expect(store.selectedSettingsDestination == .sound)
    store.handle(url: URL(string: "salah://location")!)
    store.prepareSettingsForRegularWidth()
    #expect(store.settingsPath == [.location])
  }

  @Test func settingsSidebarSelectionReplacesAndClearsTheCompactNavigationPath() {
    let store = IOSAppStore(repository: CoreMemoryPreferences())
    store.settingsPath = [.location, .sound]
    #expect(store.selectedSettingsDestination == .location)
    store.selectedSettingsDestination = .language
    #expect(store.settingsPath == [.language])
    store.selectedSettingsDestination = nil
    #expect(store.settingsPath.isEmpty)
  }

  @Test func eachSettingsCategoryResolvesThroughItsTypedDeepLink() throws {
    let store = IOSAppStore(repository: CoreMemoryPreferences())
    for destination in IOSSettingsDestination.allCases {
      let url = try #require(URL(string: "salah://settings/\(destination.rawValue)"))
      store.handle(url: url)
      #expect(store.selectedTab == .settings)
      #expect(store.selectedSettingsDestination == destination)
    }
  }

  @Test func selectingCitiesKeepsFiveDistinctRecentPlaces() {
    let store = IOSAppStore(repository: CoreMemoryPreferences())
    for index in 0..<7 {
      var place = Self.makkah
      place.latitude += Double(index)
      place.name = "City \(index)"
      store.select(location: place)
    }
    #expect(store.preferences.recentLocations.count == 5)
    #expect(store.preferences.recentLocations.first?.name == "City 6")
    if let place = store.preferences.location { store.select(location: place) }
    #expect(store.preferences.recentLocations.count == 5)
  }

  @Test func weekNavigationUsesTheDesignedMondayToSundayCivilDays() {
    let store = IOSAppStore(repository: CoreMemoryPreferences())
    store.selectedDay = CivilDay(year: 2026, month: 10, day: 16)
    #expect(store.weekDays.first == CivilDay(year: 2026, month: 10, day: 12))
    #expect(store.weekDays.last == CivilDay(year: 2026, month: 10, day: 18))
    store.selectedDay = CivilDay(year: 2026, month: 10, day: 18)
    #expect(store.weekDays.first == CivilDay(year: 2026, month: 10, day: 12))
  }

  @Test func staleUIChangesDoNotUndoAControlCenterMute() {
    let repository = CoreMemoryPreferences()
    let store = IOSAppStore(repository: repository)
    repository.value = IOSPreferences()
    repository.value?.muteSounds = true
    store.updatePreferences { $0.appearance = .dark }
    #expect(store.preferences.muteSounds)
    #expect(store.preferences.appearance == .dark)
    #expect(repository.value?.muteSounds == true)
  }

  @Test func automaticMethodFollowsKnownRegionsAndKeepsTheLastManualChoiceElsewhere() {
    let store = IOSAppStore(repository: CoreMemoryPreferences())
    store.select(location: Self.makkah)
    store.updatePreferences { $0.method = .preset(.egyptian) }
    store.updatePreferences { $0.method = .automatic }
    #expect(store.preferences.resolvedMethod == .ummAlQura)
    var unsupported = Self.makkah
    unsupported.countryCode = nil
    store.select(location: unsupported)
    #expect(store.preferences.resolvedMethod == .egyptian)
    #expect(store.preferences.automaticFallbackMethod == .egyptian)
    store.select(location: Self.makkah)
    #expect(store.preferences.resolvedMethod == .ummAlQura)
    #expect(store.preferences.automaticFallbackMethod == .egyptian)
  }

  @Test func unsavedEditsAreRetriedWithoutLosingInterveningControlChanges() {
    let repository = CoreMemoryPreferences()
    let store = IOSAppStore(repository: repository)
    repository.failWrites = true
    store.updatePreferences { $0.appearance = .dark }
    #expect(store.persistenceFailed)
    #expect(store.preferences.appearance == .dark)
    repository.value = IOSPreferences()
    repository.value?.muteSounds = true
    repository.failWrites = false
    store.refresh()
    #expect(!store.persistenceFailed)
    #expect(store.preferences.appearance == .dark)
    #expect(store.preferences.muteSounds)
    #expect(repository.value?.appearance == .dark)
  }

  @Test func unreadableStoredPreferencesStayMarkedUntilTheyAreReadOrReplaced() throws {
    let repository = CoreMemoryPreferences()
    repository.value = IOSPreferences()
    repository.value?.location = Self.makkah
    repository.failReads = true
    let store = IOSAppStore(repository: repository)
    var changedCallbacks = 0
    store.onPreferencesChanged = { _ in changedCallbacks += 1 }
    #expect(store.storedPreferencesUnreadable)
    #expect(!store.persistenceFailed)
    #expect(store.settings == nil)
    // Retrying while still unreadable does not claim a save error or fire change callbacks.
    store.retryLoadingPreferences()
    #expect(store.storedPreferencesUnreadable)
    #expect(!store.persistenceFailed)
    #expect(changedCallbacks == 0)
    // Recovering via retryLoadingPreferences() fires onPreferencesChanged so runtime syncs (#72).
    repository.failReads = false
    store.retryLoadingPreferences()
    #expect(!store.storedPreferencesUnreadable)
    #expect(store.preferences.location == Self.makkah)
    #expect(store.settings != nil)
    #expect(changedCallbacks == 1)

    // Starting over when writes fail surfaces persistenceFailed and does not fire change callbacks.
    repository.failReads = true
    repository.failWrites = true
    let failingReset = IOSAppStore(repository: repository)
    var failingResetCallbacks = 0
    failingReset.onPreferencesChanged = { _ in failingResetCallbacks += 1 }
    failingReset.startOverFromUnreadablePreferences()
    #expect(failingReset.storedPreferencesUnreadable)
    #expect(failingReset.persistenceFailed)
    #expect(failingResetCallbacks == 0)

    // Starting over against a real corrupt shared file backs up the corrupt bytes and resets cleanly.
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let sharedStore = IOSSharedPreferencesStore(directory: tempDir)
    let folder = tempDir.appendingPathComponent("Library/Application Support/Salah")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let corruptBytes = Data("{corrupt".utf8)
    try corruptBytes.write(to: folder.appendingPathComponent("preferences-v1.json"))

    let fileBacked = IOSAppStore(repository: IOSAppGroupPreferencesRepository(shared: sharedStore))
    var resetCallbacks = 0
    fileBacked.onPreferencesChanged = { _ in resetCallbacks += 1 }
    #expect(fileBacked.storedPreferencesUnreadable)
    #expect(!fileBacked.persistenceFailed)
    fileBacked.startOverFromUnreadablePreferences()
    #expect(!fileBacked.storedPreferencesUnreadable)
    #expect(!fileBacked.persistenceFailed)
    #expect(resetCallbacks == 1)
    #expect(try sharedStore.load() == IOSPreferences())
    let files = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil)
    let backup = try #require(
      files.first { $0.lastPathComponent.hasPrefix("preferences-unreadable-") })
    #expect(try Data(contentsOf: backup) == corruptBytes)
  }

  @Test func qiblaUsesTheConfiguredPlaceAndHasNoDirectionAtTheKaaba() throws {
    let store = IOSAppStore(repository: CoreMemoryPreferences())
    #expect(store.qiblaBearing == nil)
    store.select(location: Self.makkah)
    #expect(store.qiblaBearing == nil)
    #expect(store.qiblaDistanceKilometers == 0)
    let zone = try #require(TimeZone(identifier: "Europe/London"))
    store.select(location: PrayerLocation(latitude: 51.5072, longitude: -0.1276, timeZone: zone))
    let bearing = try #require(store.qiblaBearing)
    #expect((118...120).contains(bearing))
    let distance = try #require(store.qiblaDistanceKilometers)
    #expect((4_700...4_900).contains(distance))
  }

  /// Setup has six steps in this order; Reminders follows the alert choice it explains.
  @Test func setupHasSixStepsWithRemindersAfterTheAlertChoice() {
    #expect(
      IOSOnboardingStep.allCases == [
        .welcome, .location, .notifications, .reminders, .calculation, .ready,
      ])
    #expect(IOSOnboardingStep.reminders.rawValue == IOSOnboardingStep.notifications.rawValue + 1)
  }

  /// The location chip opens Location where the person is; only a link from outside the app
  /// goes to Settings.
  @Test func showingLocationKeepsTheSelectedTab() throws {
    let store = IOSAppStore(repository: CoreMemoryPreferences())
    store.select(location: Self.makkah)
    store.selectedTab = .times
    store.showLocation()
    #expect(store.showsLocation)
    #expect(store.selectedTab == .times)
    #expect(store.settingsPath.isEmpty)
    // A link closes the sheet, so its destination isn't left underneath.
    store.handle(url: try #require(URL(string: "salah://location")))
    #expect(!store.showsLocation)
    #expect(store.selectedTab == .settings)
    #expect(store.settingsPath == [.location])
  }

  /// Today's button shows only when today is off screen: another day, or a week without it.
  @Test func timesOffersTodayOnlyAwayFromToday() {
    let today = CivilDay(year: 2026, month: 6, day: 2)
    let week = (0..<7).map { today.adding(days: $0 - 2) }
    #expect(!IOSTimesView.isAway(selected: today, today: today, week: []))
    #expect(IOSTimesView.isAway(selected: today.adding(days: 1), today: today, week: []))
    #expect(IOSTimesView.isAway(selected: today.adding(days: -1), today: today, week: []))
    // In the week view any day of today's week counts as today's.
    #expect(!IOSTimesView.isAway(selected: today.adding(days: 3), today: today, week: week))
    #expect(
      IOSTimesView.isAway(
        selected: today.adding(days: 7), today: today, week: week.map { $0.adding(days: 7) }))
  }

  /// Location's detail line reads in the selected language: directions as words of that
  /// language and the zone by its name, never "N", "E" and a database identifier in Arabic.
  @Test func locationDetailIsWrittenInTheSelectedLanguage() {
    let bundle = Bundle(for: CoreStoreResources.self)
    let english = IOSLocationCopy(locale: Locale(identifier: "en_US"), bundle: bundle)
    #expect(english.detail(of: Self.makkah) == "21.4225° N, 39.8262° E · Arabian Standard Time")
    let arabic = IOSLocationCopy(locale: AppLanguage.arabic.locale, bundle: bundle)
    let detail = arabic.detail(of: Self.makkah)
    #expect(detail.contains("شمالًا") && detail.contains("شرقًا"))
    #expect(!detail.contains("Asia/Riyadh") && !detail.contains(" N") && !detail.contains(" E"))
    #expect(detail.hasSuffix(arabic.timeZoneName(Self.makkah.timeZone)))
    let south = PrayerLocation(
      latitude: -33.8688, longitude: -70.6693, timeZone: TimeZone(identifier: "America/Santiago")!)
    #expect(english.detail(of: south).hasPrefix("33.8688° S, 70.6693° W · "))
    let urdu = IOSLocationCopy(locale: AppLanguage.urdu.locale, bundle: bundle)
    #expect(urdu.detail(of: Self.makkah).contains("، "))
    let turkish = IOSLocationCopy(locale: AppLanguage.turkish.locale, bundle: bundle)
    #expect(turkish.detail(of: Self.makkah).hasPrefix("21,4225° K, 39,8262° D · "))
  }

  static var makkah: PrayerLocation {
    PrayerLocation(
      latitude: Qibla.kaaba.latitude, longitude: Qibla.kaaba.longitude,
      timeZone: TimeZone(identifier: "Asia/Riyadh")!, countryCode: "SA", name: "Makkah")
  }
}

@MainActor
private final class CoreMemoryPreferences: IOSPreferencesRepository {
  var value: IOSPreferences?
  var failReads = false
  var failWrites = false
  func load() throws -> IOSPreferences? {
    if failReads { throw CocoaError(.fileReadCorruptFile) }
    return value
  }
  func save(_ preferences: IOSPreferences) throws {
    if failWrites { throw CocoaError(.fileWriteOutOfSpace) }
    value = preferences
  }
}

private final class CoreStoreResources: NSObject {}
