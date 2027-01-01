import CryptoKit
import Foundation
import OSLog
import SalahAlerts
import SalahCore
@preconcurrency import UserNotifications

/// The part of iOS's notification center that installing alerts takes.
nonisolated protocol IOSAlertCenter: AlertNotificationCenter {
  func setNotificationCategories(_ categories: Set<UNNotificationCategory>)
}

extension UNUserNotificationCenter: IOSAlertCenter {}

/// What an installation put in place.
nonisolated struct IOSAlertInstallation: Sendable {
  var plan: NotificationPlan
  var report: NotificationApplyReport
}

/// Installs Salah's alerts with iOS: the nearest ones, as many as iOS holds, and behind them the
/// last call to open Salah.
///
/// The app and its widget extension both install them. The plan follows from the saved settings
/// and the time alone, so it's the same in either process, and whichever of them iOS runs next
/// adds the following days. Nobody has to open Salah for that.
nonisolated struct IOSAlertInstaller: Sendable {
  static let prefix = "com.omarkhaled.salah.ios."
  static let namespace = "prayers"
  /// iOS keeps this many pending notifications of an app and drops the others.
  static let systemLimit = 64

  /// Kept in the system log, where a check on a device can read what each process installed.
  private static let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.omarkhaled.salah", category: "alerts")

  let center: any IOSAlertCenter
  private let scheduler: NotificationScheduler
  private let now: @Sendable () -> Date
  private let deviceTimeZone: @Sendable () -> TimeZone

  init(
    center: any IOSAlertCenter, now: @escaping @Sendable () -> Date = { Date() },
    deviceTimeZone: @escaping @Sendable () -> TimeZone = { .autoupdatingCurrent }
  ) {
    self.center = center
    self.now = now
    self.deviceTimeZone = deviceTimeZone
    scheduler = NotificationScheduler(
      identifierPrefix: Self.prefix, namespace: Self.namespace, center: center, now: now)
  }

  /// Installs the alerts from `now` on, and says what iOS confirmed; `nil` when a newer
  /// installation replaced this one or there was nothing to install.
  ///
  /// - Parameters:
  ///   - isOpen: Whether the person has Salah open. Only then does it look for their location,
  ///     so nothing else prolongs the alerts of a place they've left.
  ///   - hasClip: Whether a sound's notification clip is ready.
  ///   - isCurrent: Whether this is still the newest installation.
  @concurrent
  func install(
    _ preferences: IOSPreferences, schedule: PrayerSchedule,
    content: IOSPrayerNotificationContent, from now: Date, isOpen: Bool,
    hasClip: @Sendable (String) -> Bool,
    isCurrent: @Sendable () async -> Bool = { true }
  ) async throws -> IOSAlertInstallation? {
    let started = ContinuousClock.now
    // iOS keeps the categories it was given last, which can be an older version's.
    center.setNotificationCategories(IOSPrayerNotificationContent.categories)
    let pending = try await center.pendingNotificationRequests()
    // Other notifications of the app keep their places, and the last call has its own.
    let others = pending.filter {
      !Self.owns($0.identifier) && $0.identifier != IOSLastCall.identifier
    }.count
    let places = max(0, Self.systemLimit - 1 - others)
    let window = Self.window(filling: places, for: preferences)
    let planner = AlertPlanner()
    let alerts = try planner.schedule(
      schedule, namespace: Self.namespace, from: now, to: now.addingTimeInterval(window),
      maximumReminderOffset: .seconds(120 * 60)
    ) { IOSNotificationPolicy.settings(for: $0, preferences: preferences, hasClip: hasClip) }
    // With the whole window near term, no alert is left out while a later one is installed.
    var plan = planner.notificationPlan(
      alerts, from: now,
      budget: AlertBudget(
        maxPending: places, nearTermWindow: .seconds(window), horizon: .seconds(window)))
    if !isOpen, preferences.hasEnabledAlerts,
      preferences.hasLeftPlace(at: now, deviceTimeZone: deviceTimeZone())
    {
      guard let ending = Self.ending(plan, with: pending) else { return nil }
      plan = ending
    }
    let isAllowed = Self.isAllowed(await center.authorizationStatus())
    guard await isCurrent() else { return nil }
    // iOS or the person can end this process at any point from here on, so the last call is put
    // right before the first alert changes.
    if !preferences.hasEnabledAlerts {
      await center.removePendingNotificationRequests(withIdentifiers: [IOSLastCall.identifier])
      await center.removeDeliveredNotifications(withIdentifiers: [IOSLastCall.identifier])
    } else if isAllowed {
      await prepareLastCall(
        for: plan, in: pending, all: alerts.alerts, preferences: preferences, content: content,
        now: now)
    }
    // The scheduler takes the plan that reaches it last for the newest.
    guard await isCurrent() else { return nil }

    let report = try await scheduler.apply(plan) { content.make($0) }
    guard !report.superseded, await isCurrent() else { return nil }
    // With notifications off, iOS keeps the alerts and tells Salah nothing about them.
    if isAllowed, var held = try? await center.pendingNotificationRequests() {
      while preferences.hasEnabledAlerts, await isCurrent() {
        await setLastCall(
          behind: held, plan: plan, report: report, all: alerts.alerts, preferences: preferences,
          content: content, now: now)
        // Meanwhile, an open Salah can have added alerts that this plan leaves out.
        guard let latest = try? await center.pendingNotificationRequests(),
          firstMissing(of: alerts.alerts, in: latest) != firstMissing(of: alerts.alerts, in: held)
        else { break }
        held = latest
      }
      Self.logger.notice(
        "Installed \(held.filter { Self.owns($0.identifier) }.count, privacy: .public) alerts in \(ContinuousClock.now - started, privacy: .public)"
      )
    }
    return IOSAlertInstallation(plan: plan, report: report)
  }

  /// Has the last call no longer say that another settings' alerts are all there, and moves it
  /// before the earliest alert that iOS doesn't hold yet. For one that's about to be installed,
  /// it leaves at least a day.
  private func prepareLastCall(
    for plan: NotificationPlan, in pending: [UNNotificationRequest], all alerts: [PlannedAlert],
    preferences: IOSPreferences, content: IOSPrayerNotificationContent, now: Date
  ) async {
    let last = IOSLastCall.Pending(in: pending)
    let gap = firstMissing(of: alerts, in: pending).flatMap { missing in
      let tomorrow = plan.alerts.contains(missing) ? now.addingTimeInterval(86_400) : now
      return IOSLastCall.date(
        before: max(missing.fireDate, tomorrow), now: now, in: deviceTimeZone())
    }
    let speaksForOthers = last?.installed != nil && last?.settings != preferences.fingerprint
    guard let date = [last?.date, gap].compactMap({ $0 }).min(),
      speaksForOthers || date != last?.date
    else { return }
    try? await center.add(
      IOSLastCall.request(at: date, content: content, muted: preferences.muteSounds))
  }

  /// Moves the last call behind the alerts iOS holds now, and has it say whose they are once
  /// all of the plan's are there. One that already arrived is no longer true, so it goes.
  private func setLastCall(
    behind held: [UNNotificationRequest], plan: NotificationPlan, report: NotificationApplyReport,
    all alerts: [PlannedAlert], preferences: IOSPreferences,
    content: IOSPrayerNotificationContent, now: Date
  ) async {
    let end = firstMissing(of: alerts, in: held)?.fireDate ?? plan.effectiveRange.end
    guard let date = IOSLastCall.date(before: end, now: now, in: deviceTimeZone()) else { return }
    // An alert that iOS turned away can leave an older one in its place, with other words.
    let wasTurnedAway = report.failures.values.contains {
      if case .addFailed = $0 { true } else { false }
    }
    let isComplete = !wasTurnedAway && firstMissing(of: plan.alerts, in: held) == nil
    try? await center.add(
      IOSLastCall.request(
        at: date, content: content, muted: preferences.muteSounds,
        installed: isComplete ? now : nil, settings: preferences.fingerprint))
    await center.removeDeliveredNotifications(withIdentifiers: [IOSLastCall.identifier])
  }

  /// The first alert iOS doesn't hold for its time. One whose time came before it was asked
  /// isn't missing: it has arrived.
  private func firstMissing(
    of alerts: [PlannedAlert], in pending: [UNNotificationRequest]
  ) -> PlannedAlert? {
    let now = now()
    let held = Dictionary(
      pending.map { ($0.identifier, Self.date(of: $0)) }, uniquingKeysWith: { first, _ in first })
    return alerts.first { alert in
      guard alert.fireDate > now else { return false }
      guard let date = held[alert.id.requestIdentifier(prefix: Self.prefix)] else { return true }
      // A request's time is its alert's, rounded up to a whole second.
      return date.map { abs($0.timeIntervalSince(alert.fireDate)) > 1 } ?? false
    }
  }

  private static func date(of request: UNNotificationRequest) -> Date? {
    (request.trigger as? UNCalendarNotificationTrigger)?.dateComponents.date
  }

  /// The plan without the alerts that would follow the last one iOS holds; `nil` when it holds
  /// none. Changed settings can move that one to later.
  private static func ending(
    _ plan: NotificationPlan, with pending: [UNNotificationRequest]
  ) -> NotificationPlan? {
    let held = pending.filter { owns($0.identifier) }
    let identifiers = Set(held.map(\.identifier))
    let moved = plan.alerts.filter {
      identifiers.contains($0.id.requestIdentifier(prefix: prefix))
    }
    guard let last = (held.compactMap(date(of:)) + moved.map(\.fireDate)).max() else {
      return nil
    }
    var plan = plan
    if let first = plan.alerts.first(where: { $0.fireDate > last }) {
      plan.coveredUntil = min(plan.coveredUntil, first.fireDate)
    }
    plan.alerts.removeAll { $0.fireDate > last }
    return plan
  }

  /// How far ahead to plan: far enough to fill every place iOS has. Three alerts a day last for
  /// three weeks, and Fajr's alone for two months.
  static func window(filling places: Int, for preferences: IOSPreferences) -> TimeInterval {
    let daily = PrayerKind.allCases.reduce(0) { count, kind in
      let alerts = preferences.alerts(for: kind)
      return count
        + [alerts.atTime, alerts.beforeEnabled, alerts.afterEnabled].filter { $0 }.count
    }
    return Double(places / max(1, daily) + 2) * 86_400
  }

  /// Whether iOS accepts alerts from Salah.
  static func isAllowed(_ status: UNAuthorizationStatus) -> Bool {
    switch status {
    case .authorized, .provisional, .ephemeral: true
    default: false
    }
  }

  static func owns(_ identifier: String) -> Bool {
    NotificationIdentity(requestIdentifier: identifier, prefix: prefix)?.namespace == namespace
  }
}

/// The last resort: asks the person to open Salah shortly before its alerts run out.
///
/// Every installation moves it behind the alerts it installed. So it arrives only when nothing
/// renewed them all that time: iOS ran neither Salah nor its widget, and the person cleared
/// none of the alerts.
nonisolated enum IOSLastCall {
  static let identifier = IOSAlertInstaller.prefix + "last-call"

  /// What the pending last call says about the alerts before it.
  struct Pending {
    private static let dateKey = "date"
    private static let installedKey = "installed"
    private static let settingsKey = "settings"

    /// When it arrives.
    var date: Date
    /// When the alerts were installed; `nil` for an installation that didn't finish.
    var installed: Date?
    /// The settings they were installed for (`IOSPreferences.fingerprint`).
    var settings: String?

    init(date: Date, installed: Date?, settings: String?) {
      self.date = date
      self.installed = installed
      self.settings = settings
    }

    init?(in pending: [UNNotificationRequest]) {
      guard let info = pending.first(where: { $0.identifier == identifier })?.content.userInfo,
        let date = info[Self.dateKey] as? Double
      else { return nil }
      self.date = Date(timeIntervalSince1970: date)
      installed = (info[Self.installedKey] as? Double).map(Date.init(timeIntervalSince1970:))
      settings = info[Self.settingsKey] as? String
    }

    var userInfo: [String: Any] {
      var info: [String: Any] = [Self.dateKey: date.timeIntervalSince1970]
      info[Self.installedKey] = installed?.timeIntervalSince1970
      info[Self.settingsKey] = settings
      return info
    }
  }

  /// Three hours before the first missing alert, and never at night: before an alert early in
  /// the day, it's nine the evening before. `nil` when that moment has passed.
  static func date(before end: Date, now: Date, in timeZone: TimeZone) -> Date? {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let latest = end.addingTimeInterval(-3 * 3_600)
    guard let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: latest),
      let evening = calendar.date(bySettingHour: 21, minute: 0, second: 0, of: latest),
      let eveningBefore = calendar.date(byAdding: .day, value: -1, to: evening)
    else { return nil }
    let date = latest < morning ? eveningBefore : min(latest, evening)
    return date > now ? date : nil
  }

  /// - Parameters:
  ///   - installed: When the alerts before it were installed, once that's done.
  ///   - settings: The settings they were installed for.
  static func request(
    at date: Date, content: IOSPrayerNotificationContent, muted: Bool, installed: Date? = nil,
    settings: String? = nil
  ) -> UNNotificationRequest {
    let body = content.lastCall(muted: muted)
    body.userInfo = Pending(date: date, installed: installed, settings: settings).userInfo
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    var components = calendar.dateComponents(
      [.year, .month, .day, .hour, .minute, .second], from: date)
    components.calendar = calendar
    components.timeZone = .gmt
    return UNNotificationRequest(
      identifier: identifier, content: body,
      trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
  }
}

nonisolated extension IOSPreferences {
  /// A short name for exactly these settings, the same in every process.
  var fingerprint: String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let data = (try? encoder.encode(normalized())) ?? Data()
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}
