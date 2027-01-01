import Foundation
import Observation
import SalahAlerts
import SalahCore
import SalahWidgets
@preconcurrency import UserNotifications

/// Authorization and native presentation stay in the app, outside the prayer planner.
nonisolated protocol IOSNotificationCenter: IOSAlertCenter {
  var delegate: (any UNUserNotificationCenterDelegate)? { get set }
  func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
}

extension UNUserNotificationCenter: IOSNotificationCenter {}

@MainActor @Observable
final class IOSNotificationService: NSObject, UNUserNotificationCenterDelegate {
  nonisolated static let prefix = IOSAlertInstaller.prefix
  nonisolated static let namespace = IOSAlertInstaller.namespace
  private(set) var status: IOSPermissionStatus = .notDetermined
  private(set) var report: NotificationApplyReport?
  private var prayerTimesCoveredUntil: Date?
  private(set) var plan: NotificationPlan?
  private(set) var errorMessage: String?
  private(set) var isRefreshing = false
  var onAuthorizationChanged: ((IOSPermissionStatus) -> Void)?
  var onOpenURL: ((URL) -> Void)?
  /// The person cleared a notification or tapped the button that renews the alerts. iOS runs
  /// Salah in the background for either.
  var onRenew: (() async -> Void)?

  @ObservationIgnored private let center: any IOSNotificationCenter
  @ObservationIgnored private let installer: IOSAlertInstaller
  @ObservationIgnored private let files: IOSAudioFiles
  @ObservationIgnored private let now: @Sendable () -> Date
  @ObservationIgnored private var generation: UInt = 0
  @ObservationIgnored private let usesSystemCenter: Bool
  @ObservationIgnored private var muteSounds = false
  /// The settings of the newest refresh.
  @ObservationIgnored private var preferences = IOSPreferences()
  // The root service and app intents share one update pump, so the most recent plan wins.
  private static let systemInstaller = IOSAlertInstaller(
    center: UNUserNotificationCenter.current())
  private static var systemGeneration: UInt = 0
  private static var systemMuteSounds = false
  /// The newest refresh, which every refresh it replaced waits for.
  @ObservationIgnored private var ownNewest: Task<Void, Never>?
  private static var systemNewest: Task<Void, Never>?

  init(
    center: any IOSNotificationCenter = UNUserNotificationCenter.current(),
    files: IOSAudioFiles = IOSAudioFiles(), installDelegate: Bool = true,
    now: @escaping @Sendable () -> Date = { Date() },
    deviceTimeZone: @escaping @Sendable () -> TimeZone = { .autoupdatingCurrent }
  ) {
    self.center = center
    self.files = files
    self.now = now
    usesSystemCenter = center is UNUserNotificationCenter
    installer =
      usesSystemCenter
      ? Self.systemInstaller
      : IOSAlertInstaller(center: center, now: now, deviceTimeZone: deviceTimeZone)
    super.init()
    if installDelegate { center.delegate = self }
    do { try files.prepareSounds() } catch {
      errorMessage = "Sound files could not be prepared. Try reopening Salah."
    }
  }

  @discardableResult
  func requestAuthorization() async -> IOSPermissionStatus {
    do {
      _ = try await center.requestAuthorization(options: [.alert, .sound, .badge])
      errorMessage = nil
    } catch {
      errorMessage = "Notification permission could not be updated. Try again in Settings."
    }
    await refreshAuthorization()
    return status
  }

  func refreshAuthorization() async {
    let value = Self.permission(await center.authorizationStatus())
    status = value
    onAuthorizationChanged?(value)
  }

  /// Replans on launch, foreground, preferences, location, time-zone and background refresh.
  /// Read-back coverage proves installation, never presentation or audible delivery.
  ///
  /// A newer refresh supersedes this one. Cancellation doesn't stop it: it has already
  /// superseded older refreshes, so stopping would leave no plan installed.
  ///
  /// It returns once the newest plan is installed, even when that's a newer refresh's: iOS can
  /// suspend Salah as soon as the background work that waits for this one ends.
  ///
  /// - Parameter isOpen: Whether the person has Salah open (`IOSAlertInstaller.install`).
  func refresh(
    schedule: PrayerSchedule?, preferences: IOSPreferences, now: Date? = nil, isOpen: Bool
  ) async {
    let now = now ?? self.now()
    generation &+= 1
    let mine = generation
    self.preferences = preferences
    muteSounds = preferences.muteSounds
    if usesSystemCenter {
      Self.systemGeneration &+= 1
      Self.systemMuteSounds = preferences.muteSounds
    }
    let systemMine = Self.systemGeneration
    isRefreshing = true
    var awaited = Task {
      await install(
        schedule: schedule, preferences: preferences, now: now, isOpen: isOpen, mine: mine,
        systemMine: systemMine)
    }
    newest = awaited
    await awaited.value
    while let newest, newest != awaited {
      awaited = newest
      await newest.value
    }
  }

  private var newest: Task<Void, Never>? {
    get { usesSystemCenter ? Self.systemNewest : ownNewest }
    set { if usesSystemCenter { Self.systemNewest = newValue } else { ownNewest = newValue } }
  }

  private func install(
    schedule: PrayerSchedule?, preferences: IOSPreferences, now: Date, isOpen: Bool, mine: UInt,
    systemMine: UInt
  ) async {
    defer { if generation == mine { isRefreshing = false } }
    await refreshAuthorization()
    guard isCurrent(mine, system: systemMine) else { return }
    // Without a location there's nothing to plan. Before setup nothing is installed, and when the
    // stored settings can't be read, the installed alerts are still the user's, so they stay.
    guard let schedule else { return }
    if usesSystemCenter { _ = try? SharedValue.notificationClips.save(files.clipNames()) }
    do {
      let installation = try await installer.install(
        preferences, schedule: schedule,
        content: IOSPrayerNotificationContent(preferences: preferences), from: now,
        isOpen: isOpen, hasClip: files.hasClip(named:),
        isCurrent: { await self.isCurrent(mine, system: systemMine) })
      guard let installation, isCurrent(mine, system: systemMine) else { return }
      plan = installation.plan
      report = installation.report
      prayerTimesCoveredUntil = installation.prayerTimesCoveredUntil
      if !installation.report.failures.isEmpty && status == .authorized {
        errorMessage = "Some alerts could not be scheduled. Open Salah again to retry."
      } else {
        errorMessage = nil
      }
    } catch {
      guard isCurrent(mine, system: systemMine) else { return }
      errorMessage = "Alerts could not be scheduled. Open Salah again to retry."
    }
  }

  /// Used by the app-process Control Center intent, including when no scene is active.
  static func refreshFromPreferences(_ preferences: IOSPreferences) async {
    let service = IOSNotificationService(installDelegate: false)
    await service.refresh(
      schedule: preferences.mirror?.schedule, preferences: preferences, isOpen: false)
  }

  /// The last day the current report fully covers. Without notification access nothing is
  /// scheduled, whatever coverage the report computed.
  func lastFullyScheduledDay(in timeZone: TimeZone) -> CivilDay? {
    guard status == .authorized, let report else { return nil }
    return Self.lastFullyScheduledDay(report, in: timeZone)
  }

  /// The same for the alerts at the prayer times themselves, which can last longer than
  /// reminders. `nil` too if none is enabled.
  func lastDayOfPrayerTimes(in timeZone: TimeZone) -> CivilDay? {
    guard status == .authorized, let report, report.confirmedCoveredUntil != nil else { return nil }
    return Self.lastDay(
      before: prayerTimesCoveredUntil, verifiedAt: report.verifiedAt, in: timeZone)
  }

  /// The last day in `timeZone` whose every alert the read-back confirmed, from the day of the
  /// read-back on. Coverage ends at the first missing alert, so that alert's own day isn't
  /// complete.
  nonisolated static func lastFullyScheduledDay(
    _ report: NotificationApplyReport, in timeZone: TimeZone
  ) -> CivilDay? {
    lastDay(before: report.confirmedCoveredUntil, verifiedAt: report.verifiedAt, in: timeZone)
  }

  private nonisolated static func lastDay(
    before coverage: Date?, verifiedAt: Date, in timeZone: TimeZone
  ) -> CivilDay? {
    guard let coverage else { return nil }
    let day = CivilDay(containing: coverage, in: timeZone).adding(days: -1)
    return day < CivilDay(containing: verifiedAt, in: timeZone) ? nil : day
  }

  private func isCurrent(_ mine: UInt, system: UInt) -> Bool {
    generation == mine && (!usesSystemCenter || Self.systemGeneration == system)
  }

  nonisolated static func owns(_ identifier: String) -> Bool {
    IOSAlertInstaller.owns(identifier)
  }

  nonisolated static func permission(_ status: UNAuthorizationStatus) -> IOSPermissionStatus {
    switch status {
    case .authorized, .provisional, .ephemeral: .authorized
    case .denied: .denied
    case .notDetermined: .notDetermined
    @unknown default: .restricted
    }
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    // iOS plays the prepared short notification clip. This never starts full adhan playback.
    await foregroundPresentationOptions(for: notification.request.identifier)
  }

  func foregroundPresentationOptions(
    for identifier: String
  ) -> UNNotificationPresentationOptions {
    // An open Salah is looking for the new place already.
    if identifier == IOSTripNotice.identifier { return [] }
    // Mute also applies if an audible request reaches the foreground during a replan.
    return (usesSystemCenter ? Self.systemMuteSounds : muteSounds)
      ? [.banner, .list] : [.banner, .list, .sound]
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let identifier = response.notification.request.identifier
    let action = response.actionIdentifier
    let completion = UncheckedCompletion(handler: completionHandler)
    Task { @MainActor [weak self] in
      await self?.respond(to: action, on: identifier)
      completion.handler()
    }
  }

  /// A tap opens Today. Clearing a notification and the notices' button open nothing, but iOS
  /// runs Salah for them, even one that was swiped away in the app switcher, and may suspend it
  /// as soon as this returns.
  func respond(to action: String, on identifier: String) async {
    guard Self.owns(identifier) || IOSAlertInstaller.noticeIdentifiers.contains(identifier) else {
      return
    }
    switch action {
    case UNNotificationDefaultActionIdentifier:
      if let url = URL(string: "salah://today") { onOpenURL?(url) }
    case UNNotificationDismissActionIdentifier:
      await onRenew?()
    case IOSPrayerNotificationContent.renewAction:
      await onRenew?()
      await askToOpenSalah(insteadOf: identifier)
    default: break
    }
  }

  /// The button can't renew the alerts of a place the person has left since. Its notice is gone
  /// once it's tapped, so it comes back at once and asks for Salah to be opened instead.
  private func askToOpenSalah(insteadOf identifier: String) async {
    guard preferences.hasEnabledAlerts,
      let pending = try? await center.pendingNotificationRequests(),
      IOSLastCall.Pending(in: pending) == nil
    else { return }
    var content = IOSPrayerNotificationContent(preferences: preferences)
    content.hasLeftPlace = true
    try? await center.add(
      UNNotificationRequest(
        identifier: identifier,
        content: content.notice(
          identifier == IOSLastCall.endedIdentifier ? .alertsEnded : .alertsEnd),
        trigger: nil))
  }
}

/// UserNotifications' completion handler, carried to the main actor, where iOS expects it.
nonisolated private struct UncheckedCompletion: @unchecked Sendable {
  let handler: () -> Void
}
