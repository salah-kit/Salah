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

/// Installs Salah's alerts with iOS: the nearest ones, as many as iOS holds, and the two notices
/// that ask the person to renew them should nothing else do it.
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
    isCurrent: @escaping @Sendable () async -> Bool = { true }
  ) async throws -> IOSAlertInstallation? {
    let started = ContinuousClock.now
    let timeZone = deviceTimeZone()
    let hasLeftPlace = preferences.hasLeftPlace(at: now, deviceTimeZone: timeZone)
    var content = content
    content.hasLeftPlace = hasLeftPlace
    // iOS keeps the categories it was given last, which can be an older version's or in another
    // language.
    center.setNotificationCategories(content.categories)
    let pending = try await center.pendingNotificationRequests()
    // Other notifications of the app keep their places, and the notices have their own.
    let others = pending.filter {
      !Self.owns($0.identifier) && !IOSLastCall.identifiers.contains($0.identifier)
    }.count
    let places = max(0, Self.systemLimit - IOSLastCall.identifiers.count - others)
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
    if !isOpen, preferences.hasEnabledAlerts, hasLeftPlace {
      guard let ending = Self.ending(plan, with: pending) else { return nil }
      plan = ending
    }
    let isAllowed = Self.isAllowed(await center.authorizationStatus())
    guard await isCurrent() else { return nil }
    let notices = IOSNotices(
      center: center, content: content, now: now, timeZone: timeZone, isCurrent: isCurrent)
    // iOS or the person can end this process at any point from here on, so the notices are put
    // right before the first alert changes.
    if !preferences.hasEnabledAlerts {
      await notices.cancel(IOSLastCall.identifiers)
      await notices.clear(IOSLastCall.identifiers)
    } else if isAllowed {
      await prepareLastCall(
        with: notices, for: plan, in: pending, all: alerts.alerts, preferences: preferences)
      // The second notice waits behind every alert there is or will be, so that it never says
      // that they have stopped while they still come.
      let last = pending.filter { Self.owns($0.identifier) }.compactMap(Self.date(of:))
      await setSecondNotice(
        with: notices, behind: (last + plan.alerts.map(\.fireDate)).max() ?? now)
    }
    // The scheduler takes the plan that reaches it last for the newest.
    guard await isCurrent() else { return nil }

    let report = try await scheduler.apply(plan) { [content] in content.make($0) }
    guard !report.superseded, await isCurrent() else { return nil }
    // With notifications off, iOS keeps the alerts and tells Salah nothing about them.
    if isAllowed, var held = try? await center.pendingNotificationRequests() {
      while preferences.hasEnabledAlerts, await isCurrent() {
        await setLastCall(
          with: notices, behind: held, plan: plan, report: report, all: alerts.alerts,
          preferences: preferences)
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
    with notices: IOSNotices, for plan: NotificationPlan, in pending: [UNNotificationRequest],
    all alerts: [PlannedAlert], preferences: IOSPreferences
  ) async {
    let last = IOSLastCall.Pending(in: pending)
    let gap = firstMissing(of: alerts, in: pending).flatMap { missing in
      let tomorrow = notices.now.addingTimeInterval(86_400)
      let isPlanned = plan.alerts.contains(missing)
      return notices.lastCallDate(
        before: isPlanned ? max(missing.fireDate, tomorrow) : missing.fireDate)
    }
    let speaksForOthers = last?.installed != nil && last?.settings != preferences.fingerprint
    guard let date = [last?.date, gap].compactMap({ $0 }).min(),
      speaksForOthers || date != last?.date
    else { return }
    await notices.put(IOSLastCall.request(at: date, content: notices.content))
  }

  /// Moves both notices behind the alerts iOS holds now, and has the last call say whose they
  /// are once all of the plan's are there. Notices that already arrived are no longer true, so
  /// they go.
  private func setLastCall(
    with notices: IOSNotices, behind held: [UNNotificationRequest], plan: NotificationPlan,
    report: NotificationApplyReport, all alerts: [PlannedAlert], preferences: IOSPreferences
  ) async {
    let end = firstMissing(of: alerts, in: held)?.fireDate ?? plan.effectiveRange.end
    await setSecondNotice(with: notices, behind: end)
    guard let date = notices.lastCallDate(before: end) else {
      // It's too late to ask before the end. One that would come after it says something untrue.
      if let last = IOSLastCall.Pending(in: held), last.date >= end {
        await notices.cancel([IOSLastCall.identifier])
      }
      return
    }
    // An alert that iOS turned away can leave an older one in its place, with other words.
    let wasTurnedAway = report.failures.values.contains {
      if case .addFailed = $0 { true } else { false }
    }
    let isComplete = !wasTurnedAway && firstMissing(of: plan.alerts, in: held) == nil
    await notices.put(
      IOSLastCall.request(
        at: date, content: notices.content, installed: isComplete ? notices.now : nil,
        alerts: plan.alerts.count, settings: preferences.fingerprint))
    await notices.clear(IOSLastCall.identifiers)
  }

  private func setSecondNotice(with notices: IOSNotices, behind end: Date) async {
    await notices.put(
      IOSLastCall.secondRequest(
        at: IOSLastCall.date(after: end, in: notices.timeZone), content: notices.content))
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

/// Puts the notices of one installation with iOS. Once a newer installation has replaced that one,
/// it changes nothing more.
nonisolated private struct IOSNotices: Sendable {
  let center: any IOSAlertCenter
  let content: IOSPrayerNotificationContent
  let now: Date
  let timeZone: TimeZone
  let isCurrent: @Sendable () async -> Bool

  /// When to ask for a renewal before `end`; `nil` when it's too late for that.
  func lastCallDate(before end: Date) -> Date? {
    IOSLastCall.date(before: end, now: now, in: timeZone)
  }

  func put(_ notice: UNNotificationRequest) async {
    if await isCurrent() { try? await center.add(notice) }
  }

  /// Takes back those that haven't arrived.
  func cancel(_ identifiers: [String]) async {
    guard await isCurrent() else { return }
    await center.removePendingNotificationRequests(withIdentifiers: identifiers)
  }

  /// Takes those that have arrived off the Lock Screen.
  func clear(_ identifiers: [String]) async {
    guard await isCurrent() else { return }
    await center.removeDeliveredNotifications(withIdentifiers: identifiers)
  }
}

/// The last resort: two notices that ask the person to renew the alerts, one shortly before they
/// run out and one a day after that, for somebody who missed the first.
///
/// Every installation moves them behind the alerts it installed. So they arrive only when nothing
/// renewed the alerts all that time: iOS ran neither Salah nor its widget, and the person
/// cleared none of the alerts. Even then, nobody has to open Salah: their button renews the
/// alerts in the background.
nonisolated enum IOSLastCall {
  static let identifier = IOSAlertInstaller.prefix + "last-call"
  static let endedIdentifier = IOSAlertInstaller.prefix + "ended"
  static let identifiers = [identifier, endedIdentifier]

  /// What the pending last call says about the alerts before it.
  struct Pending {
    private static let dateKey = "date"
    private static let installedKey = "installed"
    private static let alertsKey = "alerts"
    private static let settingsKey = "settings"

    /// When it arrives.
    var date: Date
    /// When the alerts were installed; `nil` for an installation that didn't finish.
    var installed: Date?
    /// How many there were.
    var alerts: Int?
    /// The settings they were installed for (`IOSPreferences.fingerprint`).
    var settings: String?

    init(date: Date, installed: Date?, alerts: Int?, settings: String?) {
      self.date = date
      self.installed = installed
      self.alerts = alerts
      self.settings = settings
    }

    init?(in pending: [UNNotificationRequest]) {
      guard let info = pending.first(where: { $0.identifier == identifier })?.content.userInfo,
        let date = info[Self.dateKey] as? Double
      else { return nil }
      self.date = Date(timeIntervalSince1970: date)
      installed = (info[Self.installedKey] as? Double).map(Date.init(timeIntervalSince1970:))
      alerts = info[Self.alertsKey] as? Int
      settings = info[Self.settingsKey] as? String
    }

    var userInfo: [String: Any] {
      var info: [String: Any] = [Self.dateKey: date.timeIntervalSince1970]
      info[Self.installedKey] = installed?.timeIntervalSince1970
      info[Self.alertsKey] = alerts
      info[Self.settingsKey] = settings
      return info
    }
  }

  /// Three hours before the first missing alert, and never at night: before an alert early in
  /// the day, it's nine the evening before. `nil` when that moment has passed.
  static func date(before end: Date, now: Date, in timeZone: TimeZone) -> Date? {
    let calendar = calendar(in: timeZone)
    let latest = end.addingTimeInterval(-3 * 3_600)
    guard let day = daytime(of: latest, in: calendar),
      let eveningBefore = calendar.date(byAdding: .day, value: -1, to: day.upperBound)
    else { return nil }
    let date = latest < day.lowerBound ? eveningBefore : min(latest, day.upperBound)
    return date > now ? date : nil
  }

  /// A day after the first missing alert, and never at night either.
  static func date(after end: Date, in timeZone: TimeZone) -> Date {
    let date = end.addingTimeInterval(86_400)
    guard let day = daytime(of: date, in: calendar(in: timeZone)) else { return date }
    return min(max(date, day.lowerBound), day.upperBound)
  }

  /// From nine in the morning to nine in the evening.
  private static func daytime(of date: Date, in calendar: Calendar) -> ClosedRange<Date>? {
    guard let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: date),
      let evening = calendar.date(bySettingHour: 21, minute: 0, second: 0, of: date)
    else { return nil }
    return morning...evening
  }

  private static func calendar(in timeZone: TimeZone) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return calendar
  }

  /// - Parameters:
  ///   - installed: When the alerts before it were installed, once that's done.
  ///   - alerts: How many there were.
  ///   - settings: The settings they were installed for.
  static func request(
    at date: Date, content: IOSPrayerNotificationContent, installed: Date? = nil,
    alerts: Int? = nil, settings: String? = nil
  ) -> UNNotificationRequest {
    let body = content.lastCall(hasEnded: false)
    body.userInfo =
      Pending(date: date, installed: installed, alerts: alerts, settings: settings).userInfo
    return UNNotificationRequest(identifier: identifier, content: body, trigger: trigger(at: date))
  }

  static func secondRequest(
    at date: Date, content: IOSPrayerNotificationContent
  ) -> UNNotificationRequest {
    UNNotificationRequest(
      identifier: endedIdentifier, content: content.lastCall(hasEnded: true),
      trigger: trigger(at: date))
  }

  private static func trigger(at date: Date) -> UNNotificationTrigger {
    let calendar = calendar(in: .gmt)
    var components = calendar.dateComponents(
      [.year, .month, .day, .hour, .minute, .second], from: date)
    components.calendar = calendar
    components.timeZone = .gmt
    return UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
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
