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
  private let isOnScreen: @Sendable () async -> Bool

  /// - Parameter isOnScreen: Whether iOS shows Salah by now.
  init(
    center: any IOSAlertCenter, now: @escaping @Sendable () -> Date = { Date() },
    deviceTimeZone: @escaping @Sendable () -> TimeZone = { .autoupdatingCurrent },
    isOnScreen: @escaping @Sendable () async -> Bool = { false }
  ) {
    self.center = center
    self.now = now
    self.deviceTimeZone = deviceTimeZone
    self.isOnScreen = isOnScreen
    scheduler = NotificationScheduler(
      identifierPrefix: Self.prefix, namespace: Self.namespace, center: center, now: now)
  }

  /// Installs the alerts from `now` on, and says what iOS confirmed; `nil` when a newer
  /// installation replaced this one or there was nothing to install.
  ///
  /// iOS can suspend it at any point, for days. Once an alert is due that its plan leaves out, it
  /// starts over with the alerts from then on.
  ///
  /// - Parameters:
  ///   - isOpen: Whether the person has Salah open. Only then does it look for their location,
  ///     so nothing else prolongs the alerts of a place they've left. `nil` while a start of
  ///     Salah doesn't know yet what it's for.
  ///   - hasClip: Whether a sound's notification clip is ready.
  ///   - isCurrent: Whether this is still the newest installation.
  @concurrent
  func install(
    _ preferences: IOSPreferences, schedule: PrayerSchedule,
    content: IOSPrayerNotificationContent, from now: Date, isOpen: Bool?,
    hasClip: @Sendable (String) -> Bool,
    isCurrent: @escaping @Sendable () async -> Bool = { true }
  ) async throws -> IOSAlertInstallation? {
    let started = ContinuousClock.now
    let timeZone = deviceTimeZone()
    let clock = preferences.clockAway(at: now, deviceTimeZone: timeZone)
    var content = content
    content.hasLeftPlace = clock != nil
    // iOS keeps the categories it was given last, which can be an older version's or in another
    // language.
    center.setNotificationCategories(content.categories)
    var pending = try await center.pendingNotificationRequests()
    // One that an installation added after its time, because iOS had suspended it, doesn't come
    // any more: iOS keeps it for the same day of the next month.
    let late = Set(pending.filter { Self.isLate($0, at: now) }.map(\.identifier))
    if !late.isEmpty {
      await center.removePendingNotificationRequests(withIdentifiers: Array(late))
      pending.removeAll { late.contains($0.identifier) }
    }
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
    if isOpen != true, preferences.hasEnabledAlerts, clock != nil {
      guard let ending = Self.ending(plan, with: pending) else { return nil }
      plan = ending
    }
    let planned = Self.reach(of: plan, in: enabled)
    plan.coveredUntil = min(plan.coveredUntil, planned.gap)
    let isAllowed = Self.isAllowed(await center.authorizationStatus())
    guard await isCurrent() else { return nil }
    var record = IOSAlertRecord(
      settings: preferences.fingerprint, timeZone: content.timeZone.identifier, clock: clock)
    record.goOn(from: IOSAlertRecord(in: pending), at: now)
    let notices = IOSNotices(
      center: center, content: content, now: self.now, timeZone: timeZone, gap: planned.gap,
      isCurrent: isCurrent)
    // iOS or the person can end this process at any point from here on, so the notices are put
    // right before the first alert changes.
    if !preferences.hasEnabledAlerts {
      await notices.cancel(IOSLastCall.identifiers)
      await notices.clear(Self.noticeIdentifiers)
    } else if isAllowed {
      // At the place, or once Salah has found the new one, a journey's notice is no longer true.
      if clock == nil { await notices.clear([IOSTripNotice.identifier]) }
      await prepareLastCall(
        with: notices, in: pending, all: enabled, until: plan.effectiveRange.end)
      // The last notice waits behind every alert there is or will be, so that it never says that
      // they have stopped while they still come.
      let held = pending.filter { Self.owns($0.identifier) }.compactMap(Self.date(of:))
      let end = (held + plan.alerts.map(\.fireDate)).max() ?? now
      await notices.putEnded(behind: end, record: record)
      // One that's no longer needed would take the place of an alert.
      if !planned.remindersEndFirst, plan.alerts.count == places {
        await notices.cancel([IOSLastCall.prayersIdentifier])
      }
    }
    // iOS suspends Salah only after the person has left it.
    func startOver() async throws -> IOSAlertInstallation? {
      try await install(
        preferences, schedule: schedule, content: content, from: self.now(), isOpen: false,
        hasClip: hasClip, isCurrent: isCurrent)
    }
    // The scheduler takes the plan that reaches it last for the newest.
    guard await isCurrent() else { return nil }
    guard self.now() < planned.gap else { return try await startOver() }

    let report = try await scheduler.apply(plan) { [content] in content.make($0) }
    guard !report.superseded, await isCurrent() else { return nil }
    // With notifications off, iOS keeps the alerts and tells Salah nothing about them.
    if isAllowed, var held = try? await center.pendingNotificationRequests() {
      while preferences.hasEnabledAlerts, await isCurrent() {
        let end = plan.effectiveRange.end
        let reach = IOSAlertReach(of: isThere(in: held), in: enabled, until: end)
        await setNotices(
          with: notices, behind: held, reach: reach, plan: plan, report: report, record: record,
          isOpen: isOpen)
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
    guard self.now() < planned.gap else { return try await startOver() }
    let confirmed = Set(report.confirmed)
    let prayerTimes = enabled.filter(\.isAtPrayerTime)
    return IOSAlertInstallation(
      plan: plan, report: report,
      prayerTimesCoveredUntil: prayerTimes.isEmpty
        ? nil
        // One whose time came meanwhile has arrived.
        : prayerTimes.first {
          $0.fireDate > report.verifiedAt && !confirmed.contains($0.occurrenceID)
        }?.fireDate ?? plan.effectiveRange.end)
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

  /// Moves the last call before the earliest alert that iOS doesn't hold yet. For one that's about
  /// to be installed, it leaves at least a day, but it never waits for one that the plan leaves
  /// out.
  private func prepareLastCall(
    with notices: IOSNotices, in pending: [UNNotificationRequest], all alerts: [PlannedAlert],
    until rangeEnd: Date
  ) async {
    let isThere = isThere(in: pending)
    let last = Self.date(of: IOSLastCall.identifier, in: pending)
    let gap = alerts.first { !isThere($0) }.flatMap { missing in
      let tomorrow = notices.now().addingTimeInterval(86_400)
      return notices.lastCallDate(before: min(max(missing.fireDate, tomorrow), notices.gap))
    }
    guard let date = [last, gap].compactMap({ $0 }).min(), date != last else { return }
    // It speaks of what's there. The process can end before more is.
    let reach = IOSAlertReach(of: isThere, in: alerts, until: rangeEnd)
    await notices.put(
      IOSLastCall.request(
        reach.remindersEndFirst ? .remindersEnd : .alertsEnd, at: date, content: notices.content))
  }

  /// Moves the notices to where the alerts iOS holds now end, and records whose they are once all
  /// of the plan's are there. Notices that already arrived are no longer true, so they go.
  private func setNotices(
    with notices: IOSNotices, behind held: [UNNotificationRequest], reach: IOSAlertReach,
    plan: NotificationPlan, report: NotificationApplyReport, record: IOSAlertRecord, isOpen: Bool?
  ) async {
    if reach.remindersEndFirst, let date = notices.lastCallDate(before: reach.end) {
      await notices.put(IOSLastCall.prayersRequest(at: date, content: notices.content))
    }
    // When it's too late for a better moment, one that's still to come keeps its own.
    let earlier = [IOSLastCall.identifier, IOSLastCall.prayersIdentifier]
      .compactMap { Self.date(of: $0, in: held) }
      .filter { notices.now() < $0 && $0 < reach.gap }.min()
    let lastCall = notices.lastCallDate(before: reach.gap) ?? earlier
    if let lastCall {
      let isSet = await notices.put(
        IOSLastCall.request(
          reach.remindersEndFirst ? .remindersEnd : .alertsEnd, at: lastCall,
          content: notices.content))
      // Those that have arrived go once it's there. While iOS suspends this, the new one can
      // arrive too, and stays.
      if isSet, notices.now() < lastCall { await notices.clear(IOSLastCall.identifiers) }
    } else {
      // After the end, it would say something untrue.
      await notices.cancel([IOSLastCall.identifier])
    }
    if !reach.remindersEndFirst { await notices.cancel([IOSLastCall.prayersIdentifier]) }
    var record = record
    record.lastCall = lastCall
    // An open Salah can have been used there meanwhile.
    record.goOn(from: IOSAlertRecord(in: held), at: notices.now())
    await mentionJourney(
      with: notices, until: plan.alerts.last?.fireDate, in: &record, isOpen: isOpen)
    // An alert that iOS turned away can leave an older one in its place, with other words.
    let wasTurnedAway = report.failures.values.contains {
      if case .addFailed = $0 { true } else { false }
    }
    let isComplete = !wasTurnedAway && plan.alerts.allSatisfy(isThere(in: held))
    record.installed = isComplete ? notices.now() : nil
    // Away, no alert follows the last one. So there's only something to add while one before it
    // is missing.
    let isFinal = record.clock != nil && reach.gap == reach.end
    record.alerts = isFinal ? 0 : plan.alerts.count
    await notices.putEnded(behind: reach.end, record: record)
  }

  /// Tells a person who has left the saved place whose alerts they still get, once in each time
  /// zone of a journey. An open Salah is just looking for the new place, so nothing asks them to
  /// open it then. If it found none, as without a connection, they hear it a day later. A start
  /// doesn't know yet whether it's for the screen, and leaves the notice to the next renewal.
  /// After the `last` alert, there's nothing left to mention.
  ///
  /// The record of it follows right away. Only when the process ends or a newer installation
  /// begins just between the two do they hear it twice.
  private func mentionJourney(
    with notices: IOSNotices, until last: Date?, in record: inout IOSAlertRecord, isOpen: Bool?
  ) async {
    guard let clock = record.clock, let isOpen else { return }
    // iOS can have suspended this until night, or until they were somewhere else.
    let now = notices.now()
    if isOpen {
      record.openedUntil = now.addingTimeInterval(86_400)
      return
    }
    let isStillThere = deviceTimeZone().secondsFromGMT(for: now) == clock
    guard isStillThere, let last, now < last, record.owesNotice(at: now), await !isOnScreen()
    else { return }
    let notice = IOSTripNotice.request(from: now, content: notices.content, in: notices.timeZone)
    if await notices.put(notice) { record.heard[clock] = now }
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

  /// Whether an alert is pending although its time has passed. One that's due can still be
  /// pending for a moment, and iOS is about to deliver it.
  private static func isLate(_ request: UNNotificationRequest, at now: Date) -> Bool {
    owns(request.identifier) && date(of: request).map { $0 < now.addingTimeInterval(-60) } ?? false
  }

  /// When iOS delivers a notification that's pending.
  static func date(of identifier: String, in pending: [UNNotificationRequest]) -> Date? {
    pending.first { $0.identifier == identifier }.flatMap(date(of:))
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

/// What an installation leaves for the next one, in the app or its widget extension. iOS keeps it
/// with the notice that waits longest (`IOSLastCall`).
nonisolated struct IOSAlertRecord: Codable {
  private static let key = "record"

  /// When the alerts were installed; `nil` for an installation that didn't finish.
  var installed: Date?
  /// With fewer alerts than this, there are others to add.
  var alerts = 0
  /// When the last call comes, if there's one.
  var lastCall: Date?
  /// The settings they were installed for (`IOSPreferences.fingerprint`).
  var settings: String
  /// The time zone of the place they're for.
  var timeZone: String
  /// The device's time in seconds from GMT, for a person who has left that place.
  var clock: Int?
  /// The times of this journey at which they've heard whose alerts they get (`IOSTripNotice`),
  /// and when that was.
  var heard: [Int: Date] = [:]
  /// Until when they needn't hear it, because they've had Salah open there.
  var openedUntil: Date?
  /// Since when they've been back at the place.
  var homeSince: Date?

  init(settings: String, timeZone: String, clock: Int?) {
    self.settings = settings
    self.timeZone = timeZone
    self.clock = clock
  }

  init?(in pending: [UNNotificationRequest]) {
    let notice = pending.first { $0.identifier == IOSLastCall.endedIdentifier }
    guard let data = notice?.content.userInfo[Self.key] as? Data,
      let record = try? JSONDecoder().decode(Self.self, from: data)
    else { return nil }
    self = record
  }

  var userInfo: [String: Any] {
    (try? JSONEncoder().encode(self)).map { [Self.key: $0] } ?? [:]
  }

  /// Takes over the journey from the `last` installation, unless that was for another place.
  ///
  /// Near a border, a phone can take its time from the other side's network several times a day.
  /// So a new journey begins only after a week at home.
  mutating func goOn(from last: IOSAlertRecord?, at now: Date) {
    guard let last, last.timeZone == timeZone else { return }
    homeSince = clock != nil ? nil : last.clock != nil ? now : last.homeSince
    let week: TimeInterval = 7 * 86_400
    let isNewJourney = clock != nil && last.homeSince.map { now >= $0 + week } ?? false
    heard = isNewJourney ? [:] : last.heard
    // With another time, they're somewhere else since.
    openedUntil = last.clock == clock ? last.openedUntil : nil
  }

  /// Whether a person who has left the place still has to hear whose alerts they get.
  func owesNotice(at now: Date) -> Bool {
    guard let clock, heard[clock] == nil else { return false }
    return openedUntil.map { $0 <= now } ?? true
  }
}

/// Puts the notices of one installation with iOS. Once a newer installation has replaced that one,
/// it changes nothing more. Nor does it once iOS has suspended the installation until an alert was
/// due that its plan leaves out: the plan can't tell then which one is missing next, and the
/// notices from before are still true.
nonisolated private struct IOSNotices: Sendable {
  let center: any IOSAlertCenter
  let content: IOSPrayerNotificationContent
  /// The time by now: iOS can suspend an installation between any two of them.
  let now: @Sendable () -> Date
  let timeZone: TimeZone
  /// When the first alert is due that the plan leaves out.
  let gap: Date
  let isCurrent: @Sendable () async -> Bool

  /// When to ask for a renewal before `end`; `nil` when it's too late for that.
  func lastCallDate(before end: Date) -> Date? {
    IOSLastCall.date(before: end, now: now(), in: timeZone)
  }

  private func mayChange() async -> Bool { await isCurrent() && now() < gap }

  /// Returns whether iOS took it.
  @discardableResult
  func put(_ notice: UNNotificationRequest) async -> Bool {
    guard await mayChange() else { return false }
    do { try await center.add(notice) } catch { return false }
    return true
  }

  /// Puts the notice that comes after the last alert, with what the next installation has to know.
  func putEnded(behind end: Date, record: IOSAlertRecord) async {
    await put(
      IOSLastCall.endedRequest(
        at: IOSLastCall.date(after: end, in: timeZone), content: content, record: record))
  }

  /// Takes back those that haven't arrived.
  func cancel(_ identifiers: [String]) async {
    guard await mayChange() else { return }
    await center.removePendingNotificationRequests(withIdentifiers: identifiers)
  }

  /// Takes those that have arrived off the Lock Screen.
  func clear(_ identifiers: [String]) async {
    guard await mayChange() else { return }
    await center.removeDeliveredNotifications(withIdentifiers: identifiers)
  }
}

/// The last resort: notices that ask the person to renew the alerts, one shortly before the first
/// is missing and one a day after the last, for somebody who missed the other. Where reminders
/// end a day or more before the prayer times' own alerts, another one comes before those end.
///
/// Every installation moves them behind the alerts it installed. So at the saved place they arrive
/// only when nothing renewed the alerts all that time: iOS ran neither Salah nor its widget, and
/// the person cleared none of the alerts. Even then, nobody has to open Salah: their button renews
/// the alerts in the background. Away from that place, only an open Salah does.
nonisolated enum IOSLastCall {
  static let identifier = IOSAlertInstaller.prefix + "last-call"
  static let prayersIdentifier = IOSAlertInstaller.prefix + "last-prayers"
  static let endedIdentifier = IOSAlertInstaller.prefix + "ended"
  static let identifiers = [identifier, prayersIdentifier, endedIdentifier]

  /// What a notice says.
  enum Message {
    case remindersEnd, alertsEnd, alertsEnded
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
  static func request(
    _ message: Message, at date: Date, content: IOSPrayerNotificationContent
  ) -> UNNotificationRequest {
    UNNotificationRequest(
      identifier: identifier, content: content.notice(message), trigger: trigger(at: date))
  }

  /// Comes before the prayer times' own alerts end, where the reminders have ended before.
  static func prayersRequest(
    at date: Date, content: IOSPrayerNotificationContent
  ) -> UNNotificationRequest {
    UNNotificationRequest(
      identifier: prayersIdentifier, content: content.notice(.alertsEnd),
      trigger: trigger(at: date))
  }

  /// Comes a day after the alerts have ended. Nothing waits longer, so it keeps the record.
  static func endedRequest(
    at date: Date, content: IOSPrayerNotificationContent, record: IOSAlertRecord
  ) -> UNNotificationRequest {
    let body = content.notice(.alertsEnded)
    body.userInfo = record.userInfo
    return UNNotificationRequest(
      identifier: endedIdentifier, content: body, trigger: trigger(at: date))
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
