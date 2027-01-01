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
  /// Until when iOS confirmed every alert at a prayer time itself; `nil` if none is enabled.
  /// Reminders can end sooner.
  var prayerTimesCoveredUntil: Date?
}

nonisolated extension PlannedAlert {
  /// Whether it comes when a prayer begins. Reminders don't, and sunrise is no prayer.
  var isAtPrayerTime: Bool { kind == .atTime && event.kind != .sunrise }
}

/// How far some of the enabled alerts reach.
nonisolated struct IOSAlertReach: Equatable {
  /// When the first alert is due that isn't among them.
  var gap: Date
  /// When the first one is due after the last of them.
  var end: Date
  /// Whether reminders are missing a day or more before that.
  var remindersEndFirst: Bool

  init(
    of isThere: (PlannedAlert) -> Bool, in enabled: [PlannedAlert], until rangeEnd: Date
  ) {
    let missing = enabled.first { !isThere($0) }
    let next = (enabled.lastIndex(where: isThere) ?? -1) + 1
    gap = missing?.fireDate ?? rangeEnd
    end = next < enabled.count ? enabled[next].fireDate : rangeEnd
    remindersEndFirst =
      end.timeIntervalSince(gap) >= 86_400 && missing?.isAtPrayerTime == false
  }
}

/// Installs Salah's alerts with iOS, as many as iOS holds: a week of those at the prayer times
/// themselves, then the nearest others. Behind them come the notices that ask the person to
/// renew them should nothing else do it.
///
/// The app and its widget extension both install them. The plan follows from the saved settings
/// and the time alone, so it's the same in either process, and whichever of them iOS runs next
/// adds the following days. Nobody has to open Salah for that.
nonisolated struct IOSAlertInstaller: Sendable {
  static let prefix = "com.omarkhaled.salah.ios."
  static let namespace = "prayers"
  /// iOS keeps this many pending notifications of an app and drops the others.
  static let systemLimit = 64
  /// How long the alerts at the prayer times themselves come before any reminder gets a place.
  static let protectedTime: TimeInterval = 7 * 86_400
  /// Everything Salah sends besides the alerts themselves.
  static let noticeIdentifiers = IOSLastCall.identifiers + [IOSTripNotice.identifier]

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
    let places = max(0, Self.systemLimit - 2 - others)
    let window = Self.window(filling: places, for: preferences)
    let planner = AlertPlanner()
    let alerts = try planner.schedule(
      schedule, namespace: Self.namespace, from: now, to: now.addingTimeInterval(window),
      maximumReminderOffset: .seconds(120 * 60)
    ) { IOSNotificationPolicy.settings(for: $0, preferences: preferences, hasClip: hasClip) }
    var plan = planner.notificationPlan(
      alerts, from: now,
      budget: AlertBudget(
        maxPending: .max, nearTermWindow: .seconds(window), horizon: .seconds(window)))
    let enabled = plan.alerts
    plan.alerts = Self.selection(of: enabled, places: places, from: now)
    // Where the reminders end first, they get a notice of their own, which takes a place.
    if Self.reach(of: plan, in: enabled).remindersEndFirst {
      plan.alerts = Self.selection(of: enabled, places: places - 1, from: now)
    }
    if !isOpen, preferences.hasEnabledAlerts, hasLeftPlace {
      guard let ending = Self.ending(plan, with: pending) else { return nil }
      plan = ending
    }
    let planned = Self.reach(of: plan, in: enabled)
    plan.coveredUntil = min(plan.coveredUntil, planned.gap)
    let isAllowed = Self.isAllowed(await center.authorizationStatus())
    guard await isCurrent() else { return nil }
    let last = IOSLastCall.Pending(in: pending)
    let speaksForOthers = last?.settings != nil && last?.settings != preferences.fingerprint
    var notices = IOSNotices(
      center: center, content: content, now: now, timeZone: timeZone, isCurrent: isCurrent,
      // What the person heard about the alerts of another place no longer counts.
      quietUntil: last?.timeZone == content.timeZone.identifier ? last?.quietUntil : nil)
    // iOS or the person can end this process at any point from here on, so the notices are put
    // right before the first alert changes.
    if !preferences.hasEnabledAlerts {
      await notices.cancel(IOSLastCall.identifiers)
      await notices.clear(Self.noticeIdentifiers)
    } else if isAllowed {
      await prepareLastCall(
        with: notices, for: plan, reach: planned, in: pending, all: enabled,
        speaksForOthers: speaksForOthers)
      // Shortly before the alerts end, it's too late for a last call. The notices say it then.
      let canRemember = last != nil || notices.lastCallDate(before: planned.gap) != nil
      notices.quietUntil = await updateTripNotice(
        with: notices, canRemember: canRemember, isAway: hasLeftPlace, isOpen: isOpen)
      // One that's no longer needed would take the place of an alert.
      if !planned.remindersEndFirst { await notices.cancel([IOSLastCall.prayersIdentifier]) }
      // The last notice waits behind every alert there is or will be, so that it never says that
      // they have stopped while they still come.
      let held = pending.filter { Self.owns($0.identifier) }.compactMap(Self.date(of:))
      await setEnded(with: notices, behind: (held + plan.alerts.map(\.fireDate)).max() ?? now)
    }
    // The scheduler takes the plan that reaches it last for the newest.
    guard await isCurrent() else { return nil }

    let report = try await scheduler.apply(plan) { [content] in content.make($0) }
    guard !report.superseded, await isCurrent() else { return nil }
    // With notifications off, iOS keeps the alerts and tells Salah nothing about them.
    if isAllowed, var held = try? await center.pendingNotificationRequests() {
      while preferences.hasEnabledAlerts, await isCurrent() {
        let end = plan.effectiveRange.end
        let reach = IOSAlertReach(of: isThere(in: held), in: enabled, until: end)
        await setNotices(
          with: notices, behind: held, reach: reach, plan: plan, report: report,
          preferences: preferences)
        // Meanwhile, an open Salah can have added alerts that this plan leaves out.
        guard let latest = try? await center.pendingNotificationRequests(),
          IOSAlertReach(of: isThere(in: latest), in: enabled, until: end) != reach
        else { break }
        held = latest
      }
      Self.logger.notice(
        "Installed \(held.filter { Self.owns($0.identifier) }.count, privacy: .public) alerts in \(ContinuousClock.now - started, privacy: .public)"
      )
    }
    let confirmed = Set(report.confirmed)
    let prayerTimes = enabled.filter(\.isAtPrayerTime)
    return IOSAlertInstallation(
      plan: plan, report: report,
      prayerTimesCoveredUntil: prayerTimes.isEmpty
        ? nil
        : prayerTimes.first { !confirmed.contains($0.occurrenceID) }?.fireDate
          ?? plan.effectiveRange.end)
  }

  /// The alerts that get one of the places, in order: those at the prayer times themselves for a
  /// week, and then the nearest of the others. Up to eight alerts a day, none is left out while
  /// a later one gets a place.
  static func selection(
    of enabled: [PlannedAlert], places: Int, from now: Date
  ) -> [PlannedAlert] {
    let week = now.addingTimeInterval(protectedTime)
    func comesFirst(_ alert: PlannedAlert) -> Bool { alert.isAtPrayerTime && alert.fireDate < week }
    var left = places - enabled.filter(comesFirst).count
    let selected = enabled.filter { alert in
      if comesFirst(alert) { return true }
      left -= 1
      return left >= 0
    }
    return Array(selected.prefix(max(0, places)))
  }

  private static func reach(
    of plan: NotificationPlan, in enabled: [PlannedAlert]
  ) -> IOSAlertReach {
    let planned = Set(plan.alerts.map(\.id))
    return IOSAlertReach(
      of: { planned.contains($0.id) }, in: enabled, until: plan.effectiveRange.end)
  }

  /// Tells a person who has left the saved place whose alerts they still get, once for a journey.
  /// Near a border, a phone can take its time from the other side's network several times a day,
  /// so a new journey begins only after a week without one. And an open Salah is just looking for
  /// the new place, so nothing asks them to open it then. If it found none, as without a
  /// connection, they hear it a day later.
  ///
  /// - Parameter canRemember: Whether there's a last call to keep what this returns.
  /// - Returns: Until when they needn't hear it again.
  private func updateTripNotice(
    with notices: IOSNotices, canRemember: Bool, isAway: Bool, isOpen: Bool
  ) async -> Date? {
    let quietUntil = notices.quietUntil
    let tomorrow = notices.now.addingTimeInterval(86_400)
    let nextWeek = notices.now.addingTimeInterval(7 * 86_400)
    guard isAway, !isOpen else {
      await notices.clear([IOSTripNotice.identifier])
      return isAway ? max(quietUntil ?? tomorrow, tomorrow) : quietUntil
    }
    guard canRemember else { return nil }
    if let quietUntil, quietUntil > notices.now {
      // After an opening it's a day at most, so anyone with more has heard it.
      return quietUntil > tomorrow ? nextWeek : quietUntil
    }
    await notices.put(
      IOSTripNotice.request(from: notices.now, content: notices.content, in: notices.timeZone))
    return nextWeek
  }

  /// Has the last call no longer say that another settings' alerts are all there, and moves it
  /// before the earliest alert that iOS doesn't hold yet. For one that's about to be installed,
  /// it leaves at least a day.
  private func prepareLastCall(
    with notices: IOSNotices, for plan: NotificationPlan, reach planned: IOSAlertReach,
    in pending: [UNNotificationRequest], all alerts: [PlannedAlert], speaksForOthers: Bool
  ) async {
    let last = IOSLastCall.Pending(in: pending)
    let isThere = isThere(in: pending)
    let gap = alerts.first { !isThere($0) }.flatMap { missing in
      let tomorrow = notices.now.addingTimeInterval(86_400)
      let isPlanned = plan.alerts.contains(missing)
      return notices.lastCallDate(
        before: isPlanned ? max(missing.fireDate, tomorrow) : missing.fireDate)
    }
    guard let date = [last?.date, gap].compactMap({ $0 }).min(),
      speaksForOthers || date != last?.date
    else { return }
    await notices.put(
      IOSLastCall.request(
        planned.remindersEndFirst ? .remindersEnd : .alertsEnd, at: date, content: notices.content,
        quietUntil: notices.quietUntil))
  }

  /// Moves the notices to where the alerts iOS holds now end, and has the last call say whose
  /// they are once all of the plan's are there. Notices that already arrived are no longer true,
  /// so they go.
  private func setNotices(
    with notices: IOSNotices, behind held: [UNNotificationRequest], reach: IOSAlertReach,
    plan: NotificationPlan, report: NotificationApplyReport, preferences: IOSPreferences
  ) async {
    await setEnded(with: notices, behind: reach.end)
    if reach.remindersEndFirst, let date = notices.lastCallDate(before: reach.end) {
      await notices.put(IOSLastCall.prayersRequest(at: date, content: notices.content))
    } else {
      await notices.cancel([IOSLastCall.prayersIdentifier])
    }
    // When it's too late for a better moment, one that's already set keeps its own.
    let earlier = IOSLastCall.Pending(in: held)?.date
    guard
      let date = notices.lastCallDate(before: reach.gap)
        ?? earlier.flatMap({ $0 < reach.gap ? $0 : nil })
    else {
      // After the end, it would say something untrue.
      await notices.cancel([IOSLastCall.identifier])
      return
    }
    // An alert that iOS turned away can leave an older one in its place, with other words.
    let wasTurnedAway = report.failures.values.contains {
      if case .addFailed = $0 { true } else { false }
    }
    let isComplete = !wasTurnedAway && plan.alerts.allSatisfy(isThere(in: held))
    await notices.put(
      IOSLastCall.request(
        reach.remindersEndFirst ? .remindersEnd : .alertsEnd, at: date, content: notices.content,
        installed: isComplete ? notices.now : nil, alerts: plan.alerts.count,
        settings: preferences.fingerprint, quietUntil: notices.quietUntil))
    await notices.clear(IOSLastCall.identifiers)
  }

  private func setEnded(with notices: IOSNotices, behind end: Date) async {
    await notices.put(
      IOSLastCall.endedRequest(
        at: IOSLastCall.date(after: end, in: notices.timeZone), content: notices.content))
  }

  /// Tells whether iOS holds an alert for its time. One whose time came before it was asked has
  /// arrived, so it isn't missing either.
  private func isThere(in pending: [UNNotificationRequest]) -> (PlannedAlert) -> Bool {
    let now = now()
    let held = Dictionary(
      pending.map { ($0.identifier, Self.date(of: $0)) }, uniquingKeysWith: { first, _ in first })
    return { alert in
      guard alert.fireDate > now else { return true }
      guard let date = held[alert.id.requestIdentifier(prefix: Self.prefix)] else { return false }
      // A request's time is its alert's, rounded up to a whole second.
      return date.map { abs($0.timeIntervalSince(alert.fireDate)) <= 1 } ?? true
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
    plan.alerts.removeAll { $0.fireDate > last }
    return plan
  }

  /// How far ahead to plan: far enough to fill every place iOS has, and past the week of the
  /// prayer times' own alerts. Three alerts a day last for three weeks, and Fajr's alone for two
  /// months.
  static func window(filling places: Int, for preferences: IOSPreferences) -> TimeInterval {
    let daily = PrayerKind.allCases.reduce(0) { count, kind in
      let alerts = preferences.alerts(for: kind)
      return count
        + [alerts.atTime, alerts.beforeEnabled, alerts.afterEnabled].filter { $0 }.count
    }
    return max(Double(places / max(1, daily) + 2) * 86_400, protectedTime + 2 * 86_400)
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
  /// Until when nothing tells the person again that they've left the place the alerts are for
  /// (`IOSTripNotice`). The last call keeps it for the next installation.
  var quietUntil: Date?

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

/// The last resort: notices that ask the person to renew the alerts, one shortly before the first
/// is missing and one a day after the last, for somebody who missed the other. Where reminders
/// end a day or more before the prayer times' own alerts, another one comes before those end.
///
/// Every installation moves them behind the alerts it installed. So they arrive only when nothing
/// renewed the alerts all that time: iOS ran neither Salah nor its widget, and the person
/// cleared none of the alerts. Even then, nobody has to open Salah: their button renews the
/// alerts in the background.
nonisolated enum IOSLastCall {
  static let identifier = IOSAlertInstaller.prefix + "last-call"
  static let prayersIdentifier = IOSAlertInstaller.prefix + "last-prayers"
  static let endedIdentifier = IOSAlertInstaller.prefix + "ended"
  static let identifiers = [identifier, prayersIdentifier, endedIdentifier]

  /// What a notice says.
  enum Message {
    case remindersEnd, alertsEnd, alertsEnded
  }

  /// What the pending last call says about the alerts before it.
  struct Pending {
    private static let dateKey = "date"
    private static let installedKey = "installed"
    private static let alertsKey = "alerts"
    private static let settingsKey = "settings"
    private static let timeZoneKey = "timeZone"
    private static let quietKey = "quiet"

    /// When it arrives.
    var date: Date
    /// When the alerts were installed; `nil` for an installation that didn't finish.
    var installed: Date?
    /// How many there were.
    var alerts: Int?
    /// The settings they were installed for (`IOSPreferences.fingerprint`).
    var settings: String?
    /// The time zone of the place they're for.
    var timeZone: String?
    /// Until when nothing tells the person again that they've left that place (`IOSTripNotice`).
    var quietUntil: Date?
    /// Whether it has the button that renews the alerts, which can't help away from that place.
    var hasButton = true

    init(
      date: Date, installed: Date?, alerts: Int?, settings: String?, timeZone: String,
      quietUntil: Date?
    ) {
      self.date = date
      self.installed = installed
      self.alerts = alerts
      self.settings = settings
      self.timeZone = timeZone
      self.quietUntil = quietUntil
    }

    init?(in pending: [UNNotificationRequest]) {
      guard let content = pending.first(where: { $0.identifier == identifier })?.content,
        let date = content.userInfo[Self.dateKey] as? Double
      else { return nil }
      let info = content.userInfo
      self.date = Date(timeIntervalSince1970: date)
      installed = (info[Self.installedKey] as? Double).map(Date.init(timeIntervalSince1970:))
      alerts = info[Self.alertsKey] as? Int
      settings = info[Self.settingsKey] as? String
      timeZone = info[Self.timeZoneKey] as? String
      quietUntil = (info[Self.quietKey] as? Double).map(Date.init(timeIntervalSince1970:))
      hasButton = content.categoryIdentifier == IOSPrayerNotificationContent.renewalCategory
    }

    var userInfo: [String: Any] {
      var info: [String: Any] = [Self.dateKey: date.timeIntervalSince1970]
      info[Self.installedKey] = installed?.timeIntervalSince1970
      info[Self.alertsKey] = alerts
      info[Self.settingsKey] = settings
      info[Self.timeZoneKey] = timeZone
      info[Self.quietKey] = quietUntil?.timeIntervalSince1970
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

  /// Whether a sound disturbs nobody's sleep.
  static func isByDay(_ date: Date, in timeZone: TimeZone) -> Bool {
    daytime(of: date, in: calendar(in: timeZone))?.contains(date) ?? true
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

  /// The last call itself.
  ///
  /// - Parameters:
  ///   - installed: When the alerts before it were installed, once that's done.
  ///   - alerts: How many there were.
  ///   - settings: The settings they were installed for.
  ///   - quietUntil: Until when nothing tells the person again that they've left the place.
  static func request(
    _ message: Message, at date: Date, content: IOSPrayerNotificationContent,
    installed: Date? = nil, alerts: Int? = nil, settings: String? = nil, quietUntil: Date?
  ) -> UNNotificationRequest {
    let body = content.notice(message)
    body.userInfo =
      Pending(
        date: date, installed: installed, alerts: alerts, settings: settings,
        timeZone: content.timeZone.identifier, quietUntil: quietUntil
      ).userInfo
    return UNNotificationRequest(identifier: identifier, content: body, trigger: trigger(at: date))
  }

  /// Comes before the prayer times' own alerts end, where the reminders have ended before.
  static func prayersRequest(
    at date: Date, content: IOSPrayerNotificationContent
  ) -> UNNotificationRequest {
    UNNotificationRequest(
      identifier: prayersIdentifier, content: content.notice(.alertsEnd),
      trigger: trigger(at: date))
  }

  /// Comes a day after the last alert.
  static func endedRequest(
    at date: Date, content: IOSPrayerNotificationContent
  ) -> UNNotificationRequest {
    UNNotificationRequest(
      identifier: endedIdentifier, content: content.notice(.alertsEnded),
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

/// Tells a person whose location Salah follows that they've left the place the alerts are for,
/// and that only an open Salah finds the new one.
///
/// The first renewal that finds the device at another time than the place sends it. Nothing
/// watches where the person is, so a journey to a place with the same time goes unnoticed.
nonisolated enum IOSTripNotice {
  static let identifier = IOSAlertInstaller.prefix + "trip"

  /// It arrives at once, at night without a sound: the next alert can already come at a time
  /// that's wrong there.
  static func request(
    from now: Date, content: IOSPrayerNotificationContent, in timeZone: TimeZone
  ) -> UNNotificationRequest {
    let notice = content.leftPlace()
    if !IOSLastCall.isByDay(now, in: timeZone) {
      notice.sound = nil
      notice.interruptionLevel = .passive
    }
    return UNNotificationRequest(identifier: identifier, content: notice, trigger: nil)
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
