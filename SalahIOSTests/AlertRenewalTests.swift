import BackgroundTasks
import Foundation
import SalahAlerts
import SalahCore
import SalahTimes
import SalahWidgets
import Testing
@preconcurrency import UserNotifications
import WidgetKit

/// How long alerts last when nobody opens Salah, and what keeps them coming.
@Suite("iOS alerts without opening Salah")
@MainActor struct AlertRenewalTests {
  nonisolated struct Setting: Sendable, CustomTestStringConvertible {
    var testDescription: String
    var atTime: Set<PrayerKind> = five
    var before: Set<PrayerKind> = []
    var after: Set<PrayerKind> = []
    /// Whole days every alert lasts after one installation.
    var days: Int
    /// Whole days the alerts at the prayer times themselves last, where reminders end sooner.
    var prayerDays: Int?
  }

  nonisolated static let five: Set<PrayerKind> = [.fajr, .dhuhr, .asr, .maghrib, .isha]
  nonisolated static let all = five.union([.sunrise])
  nonisolated static let settings: [Setting] = [
    Setting(testDescription: "prayer times", days: 12),
    Setting(testDescription: "one reminder, before Asr", before: [.asr], days: 10),
    Setting(testDescription: "a reminder before each prayer", before: five, days: 5, prayerDays: 7),
    Setting(
      testDescription: "reminders before and after", before: five, after: five, days: 2,
      prayerDays: 7),
    Setting(
      testDescription: "every alert, sunrise too", atTime: all, before: all, after: all, days: 2,
      prayerDays: 7),
    Setting(testDescription: "reminders only", atTime: [], before: five, days: 12),
    Setting(testDescription: "two prayers", atTime: [.fajr, .maghrib], days: 31),
    Setting(testDescription: "Fajr alone", atTime: [.fajr], days: 62),
    Setting(testDescription: "eight a day", before: [.fajr, .asr, .isha], days: 7),
    Setting(
      testDescription: "nine a day", before: [.fajr, .asr, .isha], after: [.isha], days: 6,
      prayerDays: 7),
    Setting(
      testDescription: "many reminders only", atTime: [], before: five, after: five, days: 6),
    Setting(
      testDescription: "sunrise counts with the reminders", atTime: all, before: [.fajr, .asr],
      after: [.isha], days: 6, prayerDays: 7),
  ]
  /// As many alerts a day as last for a week together, so that none is left out before the end.
  nonisolated static let even = settings[8]
  /// The fullest and the emptiest of them, for the tests that live through two months.
  nonisolated static let extremes = [settings[0], settings[3], settings[4], settings[7]]

  /// What a person changes in Salah.
  nonisolated enum Change: Sendable {
    case city, times, sound, noAlerts

    @MainActor func apply(to preferences: inout IOSPreferences) {
      switch self {
      case .city: preferences = Phone.moved(preferences)
      case .times:
        preferences.adjustments = PrayerAdjustments(
          fajr: 7, sunrise: 7, dhuhr: 7, asr: 7, maghrib: 7, isha: 7)
      case .sound: preferences.muteSounds = true
      case .noAlerts: preferences.apply(.silent)
      }
    }
  }

  /// Makkah, where the days after the opening cross into a new year.
  nonisolated static let openings = ["2026-12-29T01:00:00+03:00", "2026-12-29T14:00:00+03:00"]

  // MARK: One installation

  /// Salah fills every place iOS has. A week of the prayer times' own alerts comes first, which
  /// costs reminders only where there are more than eight alerts a day.
  @Test(arguments: settings, openings)
  func everyAlertLastsAsLongAsIOSHasRoom(_ setting: Setting, opened: String) async throws {
    let phone = try Phone(setting, opened: opened)
    await phone.openSalah()
    let pending = phone.center.pendingIdentifiers
    #expect(pending.count == 64)
    let enabled = try phone.enabledAlerts(days: 70)
    let isHeld = enabled.map { pending.contains(phone.identifier($0)) }
    func days(until missing: PlannedAlert) -> Double {
      missing.fireDate.timeIntervalSince(phone.opened) / 86_400
    }
    let missing = try #require(isHeld.firstIndex(of: false))
    print(
      "RENEWAL | \(setting.testDescription) | opened \(opened)"
        + String(format: " | every alert for %.1f days", days(until: enabled[missing])))
    #expect(Int(days(until: enabled[missing])) == setting.days)
    // No alert is left out while a later one is installed, except reminders in that week.
    let later = enabled.indices.filter { $0 > missing && isHeld[$0] }.map { enabled[$0] }
    #expect(later.allSatisfy { $0.isAtPrayerTime })
    #expect(later.isEmpty || setting.prayerDays != nil)
    if let prayerDays = setting.prayerDays {
      #expect(!enabled[missing].isAtPrayerTime)
      let prayer = try #require(
        enabled.indices.first { !isHeld[$0] && enabled[$0].isAtPrayerTime })
      #expect(Int(days(until: enabled[prayer])) == prayerDays)
    }
  }

  // MARK: Nobody opens Salah

  /// One timeline a day for a widget brings every alert for two months.
  @Test(arguments: extremes)
  func aWidgetKeepsEveryAlertComing(_ setting: Setting) async throws {
    let phone = try Phone(setting, opened: Self.openings[1])
    await phone.openSalah()
    for _ in 0..<60 {
      phone.pass(hours: 24)
      await phone.renewal.renewIfDue()
    }
    #expect(phone.center.delivered == (try phone.enabledAlerts(days: 60).map(phone.identifier)))
  }

  /// Clearing one alert a day does too, with no widget and no background work.
  @Test(arguments: extremes)
  func clearingAnAlertNowAndThenKeepsThemComing(_ setting: Setting) async throws {
    let phone = try Phone(setting, opened: Self.openings[0])
    await phone.openSalah()
    phone.service.onRenew = { await phone.openSalah() }
    for _ in 0..<60 {
      phone.pass(hours: 24)
      let alert = try #require(phone.center.delivered.last)
      await phone.service.respond(to: UNNotificationDismissActionIdentifier, on: alert)
    }
    #expect(phone.center.delivered == (try phone.enabledAlerts(days: 60).map(phone.identifier)))
  }

  /// When nothing at all renews them, the person hears so just before the end, and once more a
  /// day after it, by day. Where the reminders end a day or more before the prayer times' own
  /// alerts, they hear about each.
  @Test(arguments: settings, openings)
  func thePersonHearsBeforeTheAlertsEndAndADayAfter(_ setting: Setting, opened: String)
    async throws
  {
    let phone = try Phone(setting, opened: opened)
    await phone.openSalah()
    phone.pass(hours: 75 * 24)
    let delivered = phone.center.delivered
    let (missing, end) = try phone.firstMissingAndEnd()
    #expect(missing == end || setting.prayerDays != nil)
    let remindersEndFirst = end.fireDate.timeIntervalSince(missing.fireDate) >= 86_400
    #expect(remindersEndFirst == ((setting.prayerDays ?? 0) - setting.days > 1))
    let notices = delivered.filter { !IOSNotificationService.owns($0) }
    #expect(
      notices
        == (remindersEndFirst
          ? [IOSLastCall.identifier, IOSLastCall.prayersIdentifier, IOSLastCall.endedIdentifier]
          : [IOSLastCall.identifier, IOSLastCall.endedIdentifier]))
    #expect(delivered.last == IOSLastCall.endedIdentifier)
    func hours(from notice: String, to alert: PlannedAlert) throws -> Double {
      let date = try #require(phone.center.deliveryDate(of: notice))
      #expect((9...21).contains(Phone.hour(of: date, in: phone.deviceTimeZone.now)))
      return alert.fireDate.timeIntervalSince(date) / 3_600
    }
    #expect((3..<16).contains(try hours(from: IOSLastCall.identifier, to: missing)))
    if remindersEndFirst {
      #expect((3..<16).contains(try hours(from: IOSLastCall.prayersIdentifier, to: end)))
    }
    #expect((-33 ... -21).contains(try hours(from: IOSLastCall.endedIdentifier, to: end)))

    let titles = notices.compactMap { phone.center.shown($0)?.title }
    #expect(
      titles
        == (remindersEndFirst ? ["Your prayer reminders are about to stop"] : []) + [
          "Your prayer alerts are about to stop", "Your prayer alerts have stopped",
        ])
    // None breaks through a Focus: the first comes hours ahead.
    for notice in notices { #expect(phone.center.shown(notice)?.interruptionLevel == .active) }
  }

  /// With fewer reminders, the prayer times' own alerts no longer outlast them. Nobody hears
  /// then that they're about to end.
  @Test func fewerRemindersNeedNoThirdNotice() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    await phone.openSalah()
    #expect(phone.center.pending[IOSLastCall.prayersIdentifier] != nil)
    phone.saved.update {
      for kind in Self.five { $0.preferences.notifications[kind]?.afterEnabled = false }
      for kind in Self.five { $0.preferences.notifications[kind]?.beforeEnabled = false }
    }
    await phone.openSalah()
    #expect(phone.center.pending[IOSLastCall.prayersIdentifier] == nil)
    #expect(try await phone.center.contents == phone.wanted())
  }

  /// Salah's settings name the last day of each.
  @Test func settingsNameTheLastDayOfEach() async throws {
    let zone = try #require(TimeZone(identifier: "Asia/Riyadh"))
    let few = try Phone(Self.settings[0], opened: Self.openings[0])
    await few.openSalah()
    let ninth = CivilDay(year: 2027, month: 1, day: 9)
    #expect(few.service.lastFullyScheduledDay(in: zone) == ninth)
    #expect(few.service.lastDayOfPrayerTimes(in: zone) == ninth)
    let many = try Phone(Self.settings[3], opened: Self.openings[0])
    await many.openSalah()
    let thirtieth = CivilDay(year: 2026, month: 12, day: 30)
    #expect(many.service.lastFullyScheduledDay(in: zone) == thirtieth)
    #expect(many.service.lastDayOfPrayerTimes(in: zone) == thirtieth.adding(days: 5))
    let remindersOnly = try Phone(Self.settings[5], opened: Self.openings[0])
    await remindersOnly.openSalah()
    #expect(remindersOnly.service.lastDayOfPrayerTimes(in: zone) == nil)
    many.center.authorization = .denied
    await many.openSalah()
    #expect(many.service.lastDayOfPrayerTimes(in: zone) == nil)
  }

  /// Either one's button renews the alerts without opening Salah or asking for the passcode. On
  /// a paired watch, iOS shows the same button and runs it on the iPhone.
  @Test(arguments: IOSLastCall.identifiers)
  func theButtonRenewsTheAlertsWithoutOpeningSalah(on identifier: String) async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    _ = phone.makeRuntime(BackgroundTasks())
    await phone.openSalah()
    try phone.pass(until: identifier)
    let notice = try #require(phone.center.shown(identifier))
    #expect(notice.body == "Touch and hold, then tap Renew Alerts. Or open Salah.")
    let buttons = phone.center.buttons(of: notice)
    let button = try #require(buttons.first)
    #expect(buttons.count == 1)
    #expect(button.title == "Renew Alerts")
    #expect(button.options.isEmpty)
    var opened: [URL] = []
    phone.service.onOpenURL = { opened.append($0) }
    await phone.service.respond(to: button.identifier, on: identifier)
    #expect(opened.isEmpty)
    #expect(try await phone.center.contents == phone.wanted())
    // Neither is true any more.
    for identifier in IOSLastCall.identifiers { #expect(phone.center.shown(identifier) == nil) }
  }

  /// Someone has left the saved place since the last renewal, so only an open Salah can go on.
  /// The button from before the journey says so at once, rather than letting the alerts end.
  /// Clearing that answer doesn't bring it back.
  @Test(arguments: [settings[0], settings[3]], ["Europe/London", "Asia/Tokyo"])
  func theButtonSaysWhenOnlyAnOpenSalahHelps(_ setting: Setting, in place: String) async throws {
    let notices = [IOSLastCall.identifier, IOSLastCall.endedIdentifier]
    for identifier in setting.prayerDays == nil ? notices : IOSLastCall.identifiers {
      let phone = try Phone(setting, opened: Self.openings[0])
      phone.saved.update { $0.preferences.useCurrentLocation = true }
      _ = phone.makeRuntime(BackgroundTasks())
      await phone.openSalah()
      try phone.pass(until: identifier)
      phone.deviceTimeZone.now = try #require(TimeZone(identifier: place))
      let button = try #require(phone.center.shown(identifier).map(phone.center.buttons)?.first)
      let before = phone.center.delivered.count
      await phone.service.respond(to: button.identifier, on: identifier)
      #expect(phone.center.delivered.count == before + 1, "\(identifier)")
      let answer = try #require(phone.center.delivered.last)
      #expect(phone.center.deliveryDate(of: answer) == phone.clock.now)
      let content = try #require(phone.center.shown(answer))
      #expect(content.body.hasPrefix("Open Salah to "))
      #expect(content.title.hasSuffix("have stopped") == phone.alerts.isEmpty)
      #expect(phone.center.buttons(of: content).isEmpty)
      await phone.service.respond(to: UNNotificationDismissActionIdentifier, on: answer)
      await phone.renewal.renewIfDue()
      #expect(phone.center.delivered.count == before + 1, "\(identifier)")
    }
  }

  /// On a later journey to the same place, the renewal tells them again whose alerts they get.
  /// That's the button's answer, and no second one follows.
  @Test func theButtonAnswersOnceOnALaterJourney() async throws {
    let phone = try Phone(Self.settings[0], opened: Self.openings[1])
    phone.saved.update { $0.preferences.useCurrentLocation = true }
    _ = phone.makeRuntime(BackgroundTasks())
    await phone.openSalah()
    let home = phone.deviceTimeZone.now
    let london = try #require(TimeZone(identifier: "Europe/London"))
    for place in [london, home] {
      phone.deviceTimeZone.now = place
      await phone.renewal.renewIfDue()
    }
    try phone.pass(until: IOSLastCall.identifier)
    phone.deviceTimeZone.now = london
    let before = phone.center.delivered
    #expect(before.filter { $0 == IOSTripNotice.identifier }.count == 1)
    await phone.service.respond(
      to: IOSPrayerNotificationContent.renewAction, on: IOSLastCall.identifier)
    #expect(Array(phone.center.delivered.dropFirst(before.count)) == [IOSTripNotice.identifier])
  }

  /// Tapped only after the last alert has come, the button answers that they have stopped. To
  /// someone who has turned the alerts off since, it says nothing.
  @Test(arguments: [IOSLastCall.identifier, IOSLastCall.prayersIdentifier], [false, true])
  func theButtonSaysWhenTheAlertsHaveStopped(on identifier: String, isTurnedOff: Bool)
    async throws
  {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    phone.saved.update { $0.preferences.useCurrentLocation = true }
    phone.service.onRenew = { await phone.runSalah(isOpen: false) }
    await phone.openSalah()
    try phone.pass(until: identifier)
    phone.deviceTimeZone.now = try #require(TimeZone(identifier: "Europe/London"))
    while !phone.alerts.isEmpty { phone.pass(hours: 1) }
    if isTurnedOff { phone.saved.update { Change.noAlerts.apply(to: &$0.preferences) } }
    let before = phone.center.delivered.count
    await phone.service.respond(to: IOSPrayerNotificationContent.renewAction, on: identifier)
    #expect(phone.center.delivered.count == before + (isTurnedOff ? 0 : 1))
    if !isTurnedOff {
      let answer = try #require(phone.center.shown(identifier))
      #expect(answer.title == "Your prayer alerts have stopped")
      #expect(answer.body == "Open Salah to renew them.")
    }
  }

  /// Once Salah knows that the person has left, neither notice offers the button.
  @Test func awayFromTheSavedPlaceThereIsNoButton() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    try await phone.leavePlace()
    await phone.renewal.renewIfDue()
    for identifier in [IOSLastCall.identifier, IOSLastCall.endedIdentifier] {
      let notice = try #require(phone.center.pending[identifier]?.content)
      #expect(notice.body == "Open Salah to renew them.")
      #expect(phone.center.buttons(of: notice).isEmpty)
    }
    phone.deviceTimeZone.now = try #require(phone.preferences.location).timeZone
    await phone.renewal.renewIfDue()
    for identifier in IOSLastCall.identifiers {
      let notice = try #require(phone.center.pending[identifier]?.content)
      #expect(phone.center.buttons(of: notice).count == 1)
    }
  }

  /// The button speaks the language chosen in Salah, whoever installed the alerts last.
  @Test func theButtonFollowsTheLanguage() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    await phone.openSalah()
    phone.saved.update { $0.preferences.language = .arabic }
    await phone.renewal.renewIfDue()
    let notice = try #require(phone.center.pending[IOSLastCall.identifier]?.content)
    #expect(phone.center.buttons(of: notice).map(\.title) == ["تجديد التنبيهات"])
    #expect(notice.body.contains("تجديد التنبيهات"))
    #expect(try await phone.center.contents == phone.wanted())
  }

  @Test(arguments: [
    // Fajr and the reminder before it: the evening before.
    ("2027-01-02T05:35:00+03:00", "2027-01-01T21:00:00+03:00"),
    ("2027-01-02T00:20:00+03:00", "2027-01-01T21:00:00+03:00"),
    ("2027-01-02T11:59:00+03:00", "2027-01-01T21:00:00+03:00"),
    // From noon on, the same day.
    ("2027-01-02T12:00:00+03:00", "2027-01-02T09:00:00+03:00"),
    ("2027-01-02T19:20:00+03:00", "2027-01-02T16:20:00+03:00"),
    ("2027-06-02T23:50:00+03:00", "2027-06-02T20:50:00+03:00"),
  ])
  func theLastCallLeavesThreeHoursAndNeverComesAtNight(end: String, expected: String) throws {
    let zone = try #require(TimeZone(identifier: "Asia/Riyadh"))
    let format = ISO8601DateFormatter()
    let end = try #require(format.date(from: end))
    let date = IOSLastCall.date(before: end, now: end.addingTimeInterval(-86_400 * 3), in: zone)
    #expect(date == format.date(from: expected))
    // Too late to ask: nothing is scheduled in the past.
    #expect(IOSLastCall.date(before: end, now: end.addingTimeInterval(-3_600), in: zone) == nil)
  }

  @Test func aRenewalTakesBackALastCallThatArrived() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    await phone.openSalah()
    try phone.pass(until: IOSLastCall.identifier)
    await phone.renewal.renewIfDue()
    #expect(phone.center.deliveryDate(of: IOSLastCall.identifier) == nil)
    #expect(phone.center.pendingIdentifiers.isSuperset(of: IOSLastCall.identifiers))
  }

  @Test func withoutAlertsOrPermissionNobodyIsAsked() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    await phone.openSalah()
    phone.saved.update { $0.preferences.apply(.silent) }
    await phone.openSalah()
    #expect(phone.center.pendingIdentifiers.isEmpty)
    phone.pass(hours: 24)
    await phone.renewal.renewIfDue()
    #expect(phone.center.pendingIdentifiers.isEmpty)

    let refused = try Phone(Self.settings[3], opened: Self.openings[0])
    refused.center.authorization = .denied
    await refused.openSalah()
    await refused.renewal.renewIfDue()
    #expect(refused.center.pendingIdentifiers.isEmpty)
  }

  /// macOS has stored alerts with another interruption level than the one asked for. Were iOS
  /// to do that, the alerts still arrive, so nobody hears that they're about to stop.
  @Test func alertsIOSStoredDifferentlyAreNotMissing() async throws {
    let asked = try Phone(Self.settings[3], opened: Self.openings[0])
    await asked.openSalah()
    let altered = try Phone(Self.settings[3], opened: Self.openings[0])
    altered.center.lowersInterruptions = true
    await altered.openSalah()
    #expect(altered.service.report?.confirmed.isEmpty == false)
    #expect(altered.center.pendingIdentifiers == asked.center.pendingIdentifiers)
    #expect(altered.center.lastCallDate == asked.center.lastCallDate)
    // Nor does every widget timeline install them again.
    altered.pass(hours: 1)
    altered.center.forgetChanges()
    await altered.renewal.renewIfDue()
    #expect(altered.center.changes == 0)
  }

  /// An alert arrives while Salah is still installing the others. It isn't missing either.
  @Test func anAlertThatArrivesMeanwhileIsNotMissing() async throws {
    let phone = try Phone(Self.settings[3], opened: "2026-12-29T17:43:59+03:00")
    let first = try #require(try phone.enabledAlerts(days: 1).first)
    phone.clock.now = first.fireDate.addingTimeInterval(-1)
    phone.center.afterCall = { @MainActor _ in
      // Two seconds pass once the first alerts are in place.
      guard phone.center.pending.count == 5 else { return }
      phone.center.afterCall = nil
      phone.pass(hours: 2 / 3_600)
    }
    await phone.openSalah()
    #expect(phone.center.delivered == [phone.identifier(first)])
    let missing = try #require(
      try phone.enabledAlerts(days: 10).first {
        $0 != first && !phone.center.pendingIdentifiers.contains(phone.identifier($0))
      })
    let date = try #require(phone.center.lastCallDate)
    #expect((3..<16).contains(missing.fireDate.timeIntervalSince(date) / 3_600))
    // Nor do Salah's settings miss one at a prayer time.
    #expect(first.isAtPrayerTime)
    let zone = try #require(TimeZone(identifier: "Asia/Riyadh"))
    #expect(
      phone.service.lastDayOfPrayerTimes(in: zone) == CivilDay(year: 2027, month: 1, day: 4))
  }

  /// iOS turns some alerts away. Salah asks for the first missing one's day, and the next
  /// timeline tries again.
  @Test func alertsIOSTurnsAwayAreTriedAgain() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    phone.center.refusesAfter = 40
    await phone.openSalah()
    let held = phone.center.pendingIdentifiers
    let missing = try #require(
      try phone.enabledAlerts(days: 10).first { !held.contains(phone.identifier($0)) })
    let date = try #require(phone.center.lastCallDate)
    #expect(held.count < 45)
    #expect((3..<16).contains(missing.fireDate.timeIntervalSince(date) / 3_600))
    phone.center.refusesAfter = nil
    await phone.renewal.renewIfDue()
    #expect(try await phone.center.contents == phone.wanted())
  }

  /// The same for the last call alone. Its place doesn't stay empty until an alert has arrived.
  @Test func aLastCallIOSTurnsAwayIsTriedAgain() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    phone.center.refuses = IOSLastCall.identifier
    await phone.openSalah()
    #expect(phone.center.lastCallDate == nil)
    phone.center.refuses = nil
    await phone.renewal.renewIfDue()
    #expect(try await phone.center.contents == phone.wanted())
    let renewed = phone.center.changes
    await phone.renewal.renewIfDue()
    #expect(phone.center.changes == renewed)
  }

  /// The last call has arrived, and iOS turns the next one away. The person can still tap the old
  /// one until there is another.
  @Test func aLastCallStaysUntilIOSHasTheNextOne() async throws {
    let phone = try Phone(Self.settings[0], opened: Self.openings[0])
    await phone.openSalah()
    try phone.pass(until: IOSLastCall.identifier)
    phone.center.refuses = IOSLastCall.identifier
    await phone.renewal.renewIfDue()
    #expect(phone.center.lastCallDate == nil)
    #expect(phone.center.shown(IOSLastCall.identifier) != nil)
    phone.center.refuses = nil
    await phone.renewal.renewIfDue()
    #expect(phone.center.lastCallDate != nil)
    #expect(phone.center.shown(IOSLastCall.identifier) == nil)
  }

  /// With notifications off, iOS tells Salah nothing about its alerts and keeps them. Turned on
  /// again without opening Salah, they're renewed for the settings saved meanwhile, also for
  /// someone who has left the saved place.
  @Test(arguments: [false, true])
  func alertsReturnWithNotificationsForTheLatestSettings(isAway: Bool) async throws {
    let phone = try Phone(isAway ? Self.even : Self.settings[3], opened: Self.openings[0])
    if isAway { try await phone.leavePlace() } else { await phone.openSalah() }
    let held = phone.alerts
    phone.center.authorization = .denied
    phone.saved.update { (isAway ? Change.times : .city).apply(to: &$0.preferences) }
    await phone.openSalah()
    phone.center.authorization = .authorized
    await phone.renewal.renewIfDue()
    if isAway {
      try await expectAlerts(of: phone, endingLike: held)
    } else {
      #expect(try await phone.center.contents == phone.wanted())
    }
  }

  // MARK: The widget's process

  /// Renewing from the widget changes nothing the app installed: the same alerts, times, words
  /// and sounds, in every language.
  @Test(arguments: AppLanguage.allCases)
  func theWidgetInstallsTheAppsOwnAlerts(_ language: AppLanguage) async throws {
    let phone = try Phone(Self.settings[4], opened: Self.openings[0])
    phone.saved.update { $0.preferences.language = language }
    await phone.openSalah()
    let before = phone.center.contents
    phone.center.forgetChanges()
    let saved = phone.saved.value
    let timeZone = phone.deviceTimeZone.now
    _ = try await IOSAlertInstaller(
      center: phone.center, now: { phone.opened }, deviceTimeZone: { timeZone }
    ).install(
      saved.preferences, schedule: try #require(saved.preferences.mirror?.schedule),
      content: IOSPrayerNotificationContent(
        preferences: saved.preferences, systemLanguage: saved.systemLanguage),
      from: phone.opened, isOpen: false, hasClip: { saved.clips?.contains($0) ?? true })
    #expect(phone.center.contents == before)
    // Only the notices are written again, which name no place.
    #expect(phone.center.addedPlaces.allSatisfy { $0.isEmpty })
  }

  /// The widget can't look into the app's folder of sounds, so the app tells it what's there.
  @Test func theWidgetNamesOnlySoundsTheAppPrepared() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let files = IOSAudioFiles(
      audioDirectory: folder.appendingPathComponent("Audio"),
      soundsDirectory: folder.appendingPathComponent("Sounds"))
    try files.prepareSoftTone()
    let clips = files.clipNames()
    #expect(clips == [IOSNotificationClip.softToneName])
    for sound in IOSSound.builtIn + [.custom("mine.m4a"), .custom("../mine.m4a")] {
      for muted in [false, true] {
        #expect(
          IOSNotificationClip.sound(for: sound, muted: muted) { clips.contains($0) }
            == files.notificationSound(for: sound, muted: muted))
      }
    }
  }

  /// An alert that arrives leaves its place to the next one, and a widget's next timeline
  /// fills it. All sizes of the widget ask for theirs in one go, so only the first has anything
  /// to do.
  @Test func aTimelineFillsThePlaceOfAnAlertThatArrived() async throws {
    let phone = try Phone(Self.settings[0], opened: Self.openings[0])
    await phone.openSalah()
    let installed = phone.center.changes
    let first = try #require(try phone.enabledAlerts(days: 1).first)
    phone.clock.now = first.fireDate.addingTimeInterval(-1)
    await phone.renewal.renewIfDue()
    #expect(phone.center.changes == installed)
    phone.pass(hours: 2 / 3_600)
    await phone.renewal.renewIfDue()
    let renewed = phone.center.changes
    #expect(renewed > installed)
    #expect(try await phone.center.contents == phone.wanted())
    for _ in 0..<5 { await phone.renewal.renewIfDue() }
    #expect(phone.center.changes == renewed)
    // With the clock set back, the last installation lies ahead and says nothing.
    phone.clock.now = phone.clock.now.addingTimeInterval(-86_400)
    await phone.renewal.renewIfDue()
    #expect(phone.center.changes > renewed)
  }

  /// Alerts on Fridays alone leave most places free, for as far ahead as Salah plans. That's no
  /// reason to install them again with every timeline.
  @Test func alertsThatLeavePlacesFreeAreNotRenewedForThat() async throws {
    let phone = try Phone(Self.settings[0], opened: Self.openings[0])
    phone.saved.update {
      let friday = $0.preferences.alerts(for: .dhuhr)
      $0.preferences.apply(.silent)
      $0.preferences.jumuahAlerts = friday
      $0.preferences.jumuahOverrideEnabled = true
    }
    await phone.openSalah()
    #expect((8...10).contains(phone.alerts.count))
    let installed = phone.center.changes
    await phone.renewal.renewIfDue()
    #expect(phone.center.changes == installed)
    phone.pass(hours: 7 * 24)
    await phone.renewal.renewIfDue()
    #expect(try await phone.center.contents == phone.wanted())
  }

  /// Several widgets that ask at once share one renewal.
  @Test func widgetsThatAskTogetherRenewOnce() async throws {
    let alone = try Phone(Self.settings[3], opened: Self.openings[0])
    let together = try Phone(Self.settings[3], opened: Self.openings[0])
    for phone in [alone, together] {
      await phone.openSalah()
      phone.pass(hours: 30)
      phone.center.forgetChanges()
    }
    await alone.renewal.renewIfDue()
    await withTaskGroup { group in
      for _ in 0..<7 { group.addTask { await together.renewal.renewIfDue() } }
    }
    #expect(alone.center.changes > 5)
    #expect(together.center.changes == alone.center.changes)
  }

  /// iOS suspends the extension once it has a timeline. So each start asks for the time to
  /// finish, also one that joins a renewal iOS had suspended. They give it back once the alerts
  /// are in place, or earlier when iOS says that the time is up.
  @Test(arguments: [false, true])
  func everyStartAsksForTheTimeToFinish(timeIsUp: Bool) async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    let activities = phone.activities
    phone.center.beforeCall = { @MainActor count in
      guard count == 40 else { return }
      await Phone.wait { activities.asked == 3 }
      if timeIsUp {
        activities.expire()
        await Phone.wait { activities.ended == 3 }
      } else {
        try? await Task.sleep(for: .milliseconds(100))
      }
      #expect(activities.ended == (timeIsUp ? 3 : 0))
    }
    await withTaskGroup { group in
      for _ in 0..<3 { group.addTask { await phone.renewal.renewIfDue() } }
    }
    await Phone.wait { activities.ended == 3 }
    #expect(activities.asked == 3)
    #expect(activities.ended == 3)
    #expect(try await phone.center.contents == phone.wanted())
  }

  /// The person moves to another city and language while the widget renews the alerts, at every
  /// moment of the renewal in turn: before each call reaches iOS, and after it. The new city's
  /// alerts are what stays. After 82 hours, the first of those comes too soon for a last call
  /// before it.
  @Test(arguments: [false, true], [80.0, 82])
  func settingsSavedDuringAWidgetsRenewalWin(afterTheCall: Bool, hours: Double) async throws {
    let installed = try Phone(Self.settings[3], opened: Self.openings[0])
    await installed.openSalah()
    installed.pass(hours: hours)
    var moment = 0
    var happened = true
    while happened {
      moment += 1
      happened = false
      let phone = try installed.copy()
      let change = phone.center.calls + moment
      let move: @MainActor (Int) async -> Void = { count in
        guard count == change else { return }
        happened = true
        phone.saved.update {
          $0.preferences = Phone.moved($0.preferences)
          $0.preferences.language = .arabic
        }
        await phone.openSalah()
        phone.center.forgetChanges()
      }
      if afterTheCall { phone.center.afterCall = move } else { phone.center.beforeCall = move }
      await phone.renewal.renewIfDue()
      guard happened else { break }
      // iOS can stop the extension at any time, so it couldn't take an old alert back. Only one
      // that was already on its way can arrive late, and the renewal replaces it.
      #expect(
        phone.center.addedPlaces.filter { $0 == "Makkah" }.count <= (afterTheCall ? 0 : 1),
        "Call \(moment)")
      // Nor could it bring back the button's new language.
      #expect(!phone.center.declaredButtons.contains("Renew Alerts"), "Call \(moment)")
      #expect(try await phone.center.contents == phone.wanted(), "Call \(moment)")
    }
    // Its reads, the alerts of those hours and the notices.
    #expect(moment > 40)
  }

  /// The person changes a setting and Salah ends while it installs the new alerts, at every
  /// moment in turn. They may have changed it back before that. The widget's next timeline
  /// finishes it.
  @Test(arguments: [Change.city, .sound, .noAlerts], [false, true])
  func theWidgetFinishesWhatSalahDidNot(_ change: Change, changedBack: Bool) async throws {
    let installed = try Phone(Self.settings[3], opened: Self.openings[0])
    await installed.openSalah()
    installed.pass(hours: 1)
    var moment = 0
    var finished = false
    while !finished {
      let phone = try installed.copy()
      let before = phone.preferences
      phone.saved.update { change.apply(to: &$0.preferences) }
      let start = phone.center.calls
      phone.center.end(after: moment)
      await phone.openSalah()
      finished = phone.center.calls - start <= moment
      phone.center.end(after: nil)
      if changedBack { phone.saved.update { $0.preferences = before } }
      await phone.renewal.renewIfDue()
      #expect(try await phone.center.contents == phone.wanted(), "Ended after call \(moment)")
      moment += 1
    }
    #expect(moment > (change == .noAlerts ? 5 : 60))
  }

  /// The same with no widget to finish it. Alerts for another city's times don't pass for the
  /// new one's: the person is asked to open Salah within a day.
  @Test func alertsOfAnotherCityDoNotPassForTheNewOnes() async throws {
    let installed = try Phone(Self.settings[3], opened: Self.openings[0])
    await installed.openSalah()
    var moment = 0
    var finished = false
    while !finished {
      let phone = try installed.copy()
      phone.saved.update { $0.preferences = Phone.moved($0.preferences) }
      let start = phone.center.calls
      phone.center.end(after: moment)
      await phone.openSalah()
      finished = phone.center.calls - start <= moment
      phone.center.end(after: nil)
      moment += 1
      // Until its first change, the installation has left everything as it was.
      let contents = phone.center.contents
      let alerts = try await phone.wanted().filter { IOSNotificationService.owns($0.key) }
      guard phone.center.changes > 0, alerts.contains(where: { contents[$0.key] != $0.value })
      else { continue }
      let date = try #require(phone.center.lastCallDate)
      #expect(date.timeIntervalSince(phone.opened) <= 86_400, "Ended after call \(moment)")
    }
    #expect(moment > 60)
  }

  /// The extension's last call can reach iOS just after the person turned every alert off.
  /// Nothing is about to stop then, so the next timeline takes it back, also from someone who
  /// has left the saved place.
  @Test(arguments: [false, true])
  func aLastCallWithoutAlertsGoes(hasLeft: Bool) async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    let alerts = phone.preferences.notifications
    if hasLeft {
      phone.saved.update { $0.preferences.useCurrentLocation = true }
      phone.deviceTimeZone.now = try #require(TimeZone(identifier: "Europe/London"))
    }
    for identifier in IOSLastCall.identifiers {
      await phone.openSalah()
      let late = try #require(phone.center.pending[identifier])
      phone.saved.update { Change.noAlerts.apply(to: &$0.preferences) }
      await phone.openSalah()
      try await phone.center.add(late)
      await phone.renewal.renewIfDue()
      #expect(phone.center.pendingIdentifiers.isEmpty)
      phone.saved.update { $0.preferences.notifications = alerts }
    }
  }

  /// Someone in Los Angeles chooses another city and Salah ends while it installs the alerts, at
  /// every moment in turn. Whatever last call stands then, it comes by their day.
  @Test func anUnfinishedInstallationAsksByDay() async throws {
    let device = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let installed = try Phone(Self.settings[3], opened: Self.openings[0])
    installed.deviceTimeZone.now = device
    await installed.openSalah()
    installed.pass(hours: 17)
    var moment = 0
    var finished = false
    while !finished {
      let phone = try installed.copy()
      phone.saved.update { Change.city.apply(to: &$0.preferences) }
      let start = phone.center.calls
      phone.center.end(after: moment)
      await phone.openSalah()
      finished = phone.center.calls - start <= moment
      phone.center.end(after: nil)
      moment += 1
      let lastCall = try #require(phone.center.lastCallDate)
      #expect((9...21).contains(Phone.hour(of: lastCall, in: device)), "Ended after call \(moment)")
    }
    #expect(moment > 60)
  }

  /// iOS turns replacements away, so older alerts keep their places, with another time or
  /// another sound. The next timeline tries again.
  @Test(arguments: [Change.city, .sound])
  func replacementsIOSTurnsAwayAreTriedAgain(_ change: Change) async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    await phone.openSalah()
    phone.saved.update { change.apply(to: &$0.preferences) }
    phone.center.refusesReplacements = true
    await phone.openSalah()
    #expect(try await phone.center.contents != phone.wanted())
    phone.center.refusesReplacements = false
    await phone.renewal.renewIfDue()
    #expect(try await phone.center.contents == phone.wanted())
  }

  /// iOS suspends the extension in the middle of a renewal and resumes it days later, for the
  /// next timeline. That one brings the alerts of its own day. Salah itself has no timeline, and
  /// starts over once its plan leaves out an alert that's due.
  @Test(arguments: [(24.0, true), (72, true), (101, true), (72, false), (101, false)])
  func aRenewalSuspendedForDaysStartsOver(hours: Double, byWidget: Bool) async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    await phone.openSalah()
    phone.pass(hours: 80)
    let suspended = phone.center.calls + 20
    phone.center.beforeCall = { @MainActor count in
      if count == suspended { phone.pass(hours: hours) }
    }
    if byWidget { await phone.renewal.renewIfDue() } else { await phone.runSalah(isOpen: false) }
    #expect(try await phone.center.contents == phone.wanted())
  }

  /// iOS suspends Salah for a day while it gives its alerts another sound. Those whose time came
  /// meanwhile are put too late, so iOS keeps them for the next month. The notices and the dates
  /// in Settings go by the others, and the next renewal takes these back.
  @Test(arguments: [true, false])
  func anAlertPutAfterItsTimeGoesWithTheNextRenewal(byWidget: Bool) async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    await phone.openSalah()
    phone.saved.update { $0.preferences.muteSounds = true }
    let suspended = phone.center.calls + 10
    phone.center.beforeCall = { @MainActor count in
      if count == suspended { phone.pass(hours: 24) }
    }
    await phone.runSalah(isOpen: false)
    let now = phone.clock.now
    let late = phone.center.pending.values.filter {
      IOSNotificationService.owns($0.identifier) && PhoneNotificationCenter.date(of: $0) <= now
    }
    #expect(!late.isEmpty)
    let missing = try phone.firstMissing().fireDate
    #expect(phone.service.report?.confirmedCoveredUntil == missing)
    #expect(try now < #require(phone.center.lastCallDate))
    #expect(try #require(phone.center.lastCallDate) < missing)
    let ended = try #require(phone.center.pending[IOSLastCall.endedIdentifier])
    #expect(PhoneNotificationCenter.date(of: ended) < missing.addingTimeInterval(7 * 86_400))

    phone.pass(hours: 12)
    if byWidget { await phone.renewal.renewIfDue() } else { await phone.runSalah(isOpen: false) }
    #expect(try await phone.center.contents == phone.wanted())
  }

  /// A person far from the saved place opens Salah and leaves it again. iOS suspends it before it
  /// has renewed the alerts, and resumes it after the last of them. Nobody has it open by then, so
  /// it prolongs nothing.
  @Test func aSuspendedSalahProlongsNothingAway() async throws {
    let phone = try Phone(Self.settings[0], opened: Self.openings[0])
    try await phone.leavePlace()
    let suspended = phone.center.calls + 3
    phone.center.afterCall = { @MainActor count in
      if count == suspended { phone.pass(hours: 14 * 24) }
    }
    await phone.openSalah()
    #expect(phone.alerts.isEmpty)
  }

  /// An update finds the alerts of an older version, which has no last call. When iOS stops the
  /// first renewal, at every moment in turn, and nothing else ever runs, the person still hears
  /// that the alerts end before one is missing. That also holds for someone who has left the
  /// saved place, whose alerts are all there and only say something new, and a day after an
  /// ordinary installation.
  @Test(arguments: [
    (settings[3], false, true), (settings[0], true, true), (settings[3], false, false),
  ])
  func aRenewalCutOffAtAnyMomentStillEndsWithTheLastCall(
    _ setting: Setting, isAway: Bool, isUpdate: Bool
  ) async throws {
    let updated = try Phone(setting, opened: Self.openings[1])
    if isUpdate {
      try await updated.installAsVersion1()
    } else {
      await updated.openSalah()
      updated.pass(hours: 30)
    }
    if isAway {
      updated.saved.update { $0.preferences.useCurrentLocation = true }
      updated.deviceTimeZone.now = try #require(TimeZone(identifier: "Europe/London"))
    }
    var moment = 0
    var finished = false
    while !finished {
      let phone = try updated.copy()
      let start = phone.center.calls
      phone.center.end(after: moment)
      await phone.renewal.renewIfDue()
      finished = phone.center.calls - start <= moment
      phone.center.end(after: nil)
      defer { moment += 1 }
      // Until its first change, the renewal has left everything as it was.
      guard phone.center.changes > 0 else { continue }
      phone.pass(hours: 30 * 24)
      let asked = try #require(phone.center.deliveryDate(of: IOSLastCall.identifier))
      let (missing, end) = try phone.firstMissingAndEnd()
      #expect(asked < missing.fireDate, "Stopped after call \(moment)")
      let remindersEndFirst = end.fireDate.timeIntervalSince(missing.fireDate) >= 86_400
      #expect(
        phone.center.shown(IOSLastCall.identifier)?.title
          == (remindersEndFirst
            ? "Your prayer reminders are about to stop" : "Your prayer alerts are about to stop"),
        "Stopped after call \(moment)")
      #expect(phone.center.delivered.filter { $0 == IOSLastCall.identifier }.count == 1)
      if let ended = phone.center.delivered.firstIndex(of: IOSLastCall.endedIdentifier) {
        #expect(
          !phone.center.delivered[ended...].contains(where: IOSNotificationService.owns),
          "Stopped after call \(moment)")
      }
    }
    #expect(moment > (isUpdate ? 60 : 30))
  }

  /// With nothing chosen, as after starting over from unreadable settings, the extension plans
  /// nothing, whatever the app published before.
  @Test func theWidgetPlansOnlyForAChosenPlace() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = IOSSharedPreferencesStore(directory: folder)
    let suite = "AlertRenewalTests." + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let published = SharedValue<SalahSettings>(appGroup: suite, key: "settings") { _ in }
    let clips = SharedValue<[String]>(appGroup: suite, key: "clips") { _ in }
    func load() -> IOSAlertRenewal.Saved? {
      .load(from: store, published: published, clips: clips)
    }
    #expect(load() == nil)

    var preferences = try Phone(Self.settings[0], opened: Self.openings[0]).preferences
    preferences.language = .system
    try store.save(preferences)
    var settings = try #require(preferences.mirror)
    settings.preferredLanguageIdentifier = "fr-FR"
    _ = try published.save(settings)
    _ = try clips.save(["mine-notification.caf"])
    let saved = try #require(load())
    #expect(saved.preferences == preferences.normalized())
    #expect(saved.systemLanguage == "fr-FR")
    #expect(saved.clips == ["mine-notification.caf"])
    // The words follow the language the app runs in, which the extension can't see itself.
    let content = IOSPrayerNotificationContent(
      preferences: saved.preferences, systemLanguage: saved.systemLanguage)
    #expect(content.locale.language.languageCode == .french)

    try store.resetToDefaults()
    #expect(load() == nil)
  }

  /// Each installation records which settings its alerts belong to, so their name has to be the
  /// same in every process and after every save.
  @Test func settingsKeepTheirFingerprint() throws {
    let preferences = try Phone(Self.settings[4], opened: Self.openings[0]).preferences
    let copy = try JSONDecoder().decode(
      IOSPreferences.self, from: JSONEncoder().encode(preferences))
    #expect(copy.fingerprint == preferences.fingerprint)
    var reordered = preferences
    for kind in PrayerKind.allCases.reversed() {
      let alerts = reordered.notifications.removeValue(forKey: kind)
      reordered.notifications[kind] = alerts
    }
    #expect(reordered.fingerprint == preferences.fingerprint)
    #expect(Phone.moved(preferences).fingerprint != preferences.fingerprint)
  }

  /// Someone whose place Salah follows has travelled: the device keeps another time. Only an
  /// open Salah finds the new place. Whatever else runs, the old one's alerts end when they
  /// would have, and settings still reach them. For a chosen city they go on.
  @Test(arguments: [false, true])
  func onlyAnOpenSalahProlongsTheAlertsOfAPlaceThePersonLeft(follows: Bool) async throws {
    let phone = try Phone(Self.even, opened: Self.openings[0])
    phone.saved.update { $0.preferences.useCurrentLocation = follows }
    await phone.openSalah()
    let last = try #require(phone.alerts.last)
    phone.pass(hours: 30)
    let device = try #require(TimeZone(identifier: "America/Los_Angeles"))
    phone.deviceTimeZone.now = device
    await phone.renewal.renewIfDue()
    #expect((phone.alerts.last == last) == follows)

    // Mute in Control Center runs Salah without showing it.
    phone.saved.update { $0.preferences.muteSounds = true }
    await phone.runSalah(isOpen: false)
    try await expectAlerts(of: phone, endingLike: follows ? [last] : phone.alerts)
    #expect((phone.alerts.last == last) == follows)
    #expect(phone.center.contents.values.allSatisfy { $0.hasSuffix("silent") })
    // Nor does Salah's settings screen promise more.
    let covered = try #require(phone.service.report?.confirmedCoveredUntil)
    #expect(try covered <= phone.firstMissing().fireDate)

    // The last call keeps to the day of the place they're in.
    let lastCall = try #require(phone.center.lastCallDate)
    #expect((9...21).contains(Phone.hour(of: lastCall, in: device)))

    await phone.openSalah()
    #expect(phone.alerts.contains(last))
    #expect(phone.alerts.last != last)
  }

  /// Away, the person changes a setting without a new fix, and Salah ends while it installs the
  /// alerts, at every moment in turn. The widget's next timeline brings the new settings to
  /// every alert that's there. One that comes a few minutes later than before stays, too.
  @Test(arguments: [Change.times, .sound])
  func theWidgetFinishesTheAlertsOfALeftPlace(_ change: Change) async throws {
    let left = try Phone(Self.even, opened: Self.openings[0])
    try await left.leavePlace()
    var moment = 0
    var finished = false
    while !finished {
      let phone = try left.copy()
      phone.saved.update { change.apply(to: &$0.preferences) }
      let start = phone.center.calls
      phone.center.end(after: moment)
      await phone.openSalah()
      finished = phone.center.calls - start <= moment
      phone.center.end(after: nil)
      let held = phone.alerts
      await phone.renewal.renewIfDue()
      try await expectAlerts(of: phone, endingLike: held, "Ended after call \(moment)")
      moment += 1
    }
    #expect(moment > 60)
  }

  /// Away with many reminders, those go on until the last prayer time's alert that was there
  /// already, and nothing comes after that.
  @Test func awayRemindersGoOnToTheLastPrayerTime() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    phone.saved.update { $0.preferences.useCurrentLocation = true }
    await phone.openSalah()
    let last = try #require(phone.alerts.last)
    phone.deviceTimeZone.now = try #require(TimeZone(identifier: "Europe/London"))
    for _ in 0..<(12 * 24) {
      phone.pass(hours: 1)
      await phone.renewal.renewIfDue()
    }
    let enabled = try phone.enabledAlerts(days: 12).map(phone.identifier)
    let end = try #require(enabled.firstIndex(of: last))
    #expect(phone.center.delivered.filter(IOSNotificationService.owns) == Array(enabled[...end]))
  }

  /// Away, a setting moves the last alert iOS holds from before the reminder after Maghrib to
  /// after it. The alerts now end there, so that reminder comes too. It's the last one for some
  /// of the hours at which Salah can have been opened.
  @Test func aLastAlertThatMovesLeavesNoGap() async throws {
    var tried = 0
    for hour in 0..<24 {
      let setting = Setting(
        testDescription: "two reminders", before: [.isha], after: [.maghrib], days: 8)
      let phone = try Phone(setting, opened: Self.openings[0])
      phone.pass(hours: Double(hour))
      phone.saved.update {
        $0.preferences.notifications[.isha]?.beforeMinutes = 75
        $0.preferences.notifications[.maghrib]?.afterMinutes = 20
      }
      try await phone.leavePlace()
      let held = phone.alerts
      guard held.last?.hasSuffix("isha/before") == true else { continue }
      tried += 1
      phone.saved.update { $0.preferences.notifications[.isha]?.beforeMinutes = 5 }
      await phone.renewal.renewIfDue()
      try await expectAlerts(of: phone, endingLike: held)
      #expect(phone.alerts.count == held.count + 1)
    }
    #expect(tried > 0)
  }

  /// Away and without a new fix, the person has Salah open. It installs the alerts while a
  /// widget's timeline renews them, and iOS answers one of the timeline's calls, each in turn,
  /// only once Salah is done. What stays is what Salah installs on its own.
  ///
  /// The timeline starts at Salah's call `start`; at 0, it's before a setting changes.
  @Test(arguments: [nil, Change.sound, .times], [0, 5, 45])
  func aRenewalTakesNothingFromAnOpenSalah(_ change: Change?, start: Int) async throws {
    let left = try Phone(Self.settings[3], opened: Self.openings[0])
    try await left.leavePlace()
    var answeredLate = 0
    var happened = true
    while happened {
      answeredLate += 1
      let phone = try left.copy()
      let calls = phone.center.calls
      var isInstalled = false
      var timeline: Task<Void, Never>?
      var timelineCalls = 0
      var timelineIsDone = false
      /// Returns when the timeline waits for its late answer or is done.
      let startTimeline: @MainActor () async -> Void = {
        timeline = Task {
          await PhoneNotificationCenter.$isExtension.withValue(true) {
            await phone.renewal.renewIfDue()
          }
          timelineIsDone = true
        }
        await Phone.wait { timelineCalls == answeredLate || timelineIsDone }
      }
      phone.center.beforeCall = { @MainActor count in
        if PhoneNotificationCenter.isExtension {
          timelineCalls += 1
          if timelineCalls == answeredLate { await Phone.wait { isInstalled } }
        } else if timeline == nil, count == calls + start {
          await startTimeline()
        }
      }
      if start == 0 { await startTimeline() }
      if let change { phone.saved.update { change.apply(to: &$0.preferences) } }
      await phone.openSalah()
      isInstalled = true
      await timeline?.value
      #expect(timelineIsDone)
      #expect(try await phone.center.contents == phone.wanted(), "Late: call \(answeredLate)")
      happened = timelineCalls >= answeredLate
    }
    #expect(answeredLate > 10)
  }

  /// Away for two weeks without opening Salah: the person hears once that the alerts end, by
  /// the day of the place they're in, and home again, they come back by themselves.
  @Test(arguments: ["America/Los_Angeles", "Europe/London", "Asia/Tokyo"])
  func alertsComeBackWithThePerson(from place: String) async throws {
    let phone = try Phone(Self.even, opened: Self.openings[0])
    phone.saved.update { $0.preferences.useCurrentLocation = true }
    await phone.openSalah()
    let installed = phone.center.pendingIdentifiers.count
    let device = try #require(TimeZone(identifier: place))
    phone.deviceTimeZone.now = device
    for _ in 0..<(14 * 24) {
      phone.pass(hours: 1)
      await phone.renewal.renewIfDue()
    }
    #expect(phone.center.pendingIdentifiers.isEmpty)
    let delivered = phone.center.delivered
    // And at once whose alerts they still get.
    #expect(delivered.filter { $0 == IOSTripNotice.identifier }.count == 1)
    #expect(delivered.count == installed + 1)
    for identifier in [IOSLastCall.identifier, IOSLastCall.endedIdentifier] {
      #expect(delivered.filter { $0 == identifier }.count == 1)
    }
    #expect(delivered.last == IOSLastCall.endedIdentifier)
    let asked = try #require(phone.center.deliveryDate(of: IOSLastCall.identifier))
    #expect((9...21).contains(Phone.hour(of: asked, in: device)))
    let missing = try #require(
      try phone.enabledAlerts(days: 14).first { !delivered.contains(phone.identifier($0)) })
    #expect((3..<16).contains(missing.fireDate.timeIntervalSince(asked) / 3_600))
    // Until then there's nothing to plan, only to look.
    let calls = phone.center.calls
    await phone.renewal.renewIfDue()
    #expect(phone.center.calls == calls + 2)
    // Another name for the same time is no journey.
    phone.deviceTimeZone.now = try #require(TimeZone(identifier: "Asia/Kuwait"))
    await phone.renewal.renewIfDue()
    #expect(try await phone.center.contents == phone.wanted())
  }

  /// Someone whose place Salah follows has travelled to another time. The first renewal there
  /// says at once whose alerts they still get, at night without a sound, and doesn't repeat it.
  @Test(arguments: [
    // The hour in London.
    (landing: "2026-12-31T14:30:00Z", isByDay: true),
    (landing: "2026-12-31T23:30:00Z", isByDay: false),
    (landing: "2027-01-01T04:10:00Z", isByDay: false),
  ])
  func aTravellerHearsWhoseAlertsTheyAre(landing: String, isByDay: Bool) async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    phone.saved.update { $0.preferences.useCurrentLocation = true }
    await phone.openSalah()
    let format = ISO8601DateFormatter()
    let landed = try #require(format.date(from: landing))
    phone.pass(hours: landed.timeIntervalSince(phone.opened) / 3_600)
    await phone.renewal.renewIfDue()
    #expect(phone.center.shown(IOSTripNotice.identifier) == nil)

    phone.deviceTimeZone.now = try #require(TimeZone(identifier: "Europe/London"))
    for _ in 0..<(3 * 6) {
      await phone.renewal.renewIfDue()
      phone.pass(hours: 4)
    }
    #expect(phone.center.delivered.filter { $0 == IOSTripNotice.identifier }.count == 1)
    #expect(phone.center.deliveryDate(of: IOSTripNotice.identifier) == landed)
    let notice = try #require(phone.center.shown(IOSTripNotice.identifier))
    #expect(notice.sound == (isByDay ? .default : nil))
    #expect(notice.interruptionLevel == (isByDay ? .active : .passive))
    #expect(notice.title == "Your prayer alerts are still for Makkah")
    #expect(notice.body == "Open Salah to update your location.")
    var nameless = phone.preferences
    nameless.placeNames = nil
    nameless.location?.name = nil
    let unnamed = IOSPrayerNotificationContent(preferences: nameless).leftPlace()
    #expect(unnamed.title == "Open Salah to update your location.")
    #expect(unnamed.body.isEmpty)

    // Salah is opened and finds the new place, so that's no longer true.
    phone.saved.update { $0.preferences = Phone.moved($0.preferences) }
    await phone.openSalah()
    #expect(phone.center.shown(IOSTripNotice.identifier) == nil)
    #expect(try await phone.center.contents == phone.wanted())
  }

  /// Opened there, Salah takes a moment to find the new place, so nothing asks for it to be
  /// opened just then. If it found none, as without a connection, the person hears it a day later,
  /// and the alerts don't go on for the old place unnoticed. Somebody who had heard it before
  /// doesn't hear it again.
  @Test(arguments: [false, true])
  func aTravellerHearsItAgainIfSalahFoundNoPlace(heardBefore: Bool) async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[1])
    try await phone.leavePlace()
    func look(hours: Int) async {
      for _ in 0..<(hours / 4) {
        await phone.renewal.renewIfDue()
        phone.pass(hours: 4)
      }
    }
    func times() -> Int { phone.center.delivered.filter { $0 == IOSTripNotice.identifier }.count }
    if heardBefore { await look(hours: 12) }
    let before = times()
    #expect(before == (heardBefore ? 1 : 0))
    // Someone who opens Salah every day sees there whose alerts they get.
    for _ in 0..<3 {
      await phone.openSalah()
      // One that's there already stays true as long as Salah finds no place.
      #expect((phone.center.shown(IOSTripNotice.identifier) != nil) == heardBefore)
      await look(hours: 24)
      #expect(times() == before)
    }
    await look(hours: 5 * 24)
    #expect(times() == 1)
  }

  /// Salah starts for the screen after a journey. Until its scene comes to the front, iOS says
  /// the same of it as of a start in the background. So it mentions nothing before it knows what
  /// it was started for. If it finds no new place, the person hears it a day later.
  @Test func aStartForTheScreenMentionsNoJourney() async throws {
    let left = try Phone(Self.settings[3], opened: Self.openings[1])
    try await left.leavePlace()
    let phone = try left.copy()
    let runtime = phone.makeRuntime(BackgroundTasks())
    runtime.renewAlertsAfterLaunch()
    await Phone.wait { phone.record.map { $0.clock != nil && $0.installed != nil } ?? false }
    #expect(phone.center.shown(IOSTripNotice.identifier) == nil)
    await runtime.activate()
    runtime.deactivate(inBackground: true)
    for (hours, isMentioned) in [(1.0, false), (22, false), (2, true)] {
      phone.pass(hours: hours)
      await phone.renewal.renewIfDue()
      #expect((phone.center.shown(IOSTripNotice.identifier) != nil) == isMentioned)
    }
  }

  /// Where iOS starts Salah for a cleared alert there, the person hears it from that start, and
  /// once, whether or not the alerts had been renewed before Salah knew what it was started for.
  /// Salah can also come to the screen while it renews them.
  @Test(arguments: [false, true], [false, true])
  func aStartForAClearedAlertMentionsTheJourney(isRenewed: Bool, isOpened: Bool) async throws {
    let left = try Phone(Self.settings[3], opened: Self.openings[1])
    try await left.leavePlace()
    let phone = try left.copy()
    let runtime = phone.makeRuntime(BackgroundTasks())
    runtime.renewAlertsAfterLaunch()
    if isRenewed {
      await Phone.wait { phone.record.map { $0.clock != nil && $0.installed != nil } ?? false }
    }
    phone.screen.showsSalah = isOpened
    let alert = try #require(phone.center.delivered.last(where: IOSNotificationService.owns))
    await phone.service.respond(to: UNNotificationDismissActionIdentifier, on: alert)
    #expect(
      phone.center.delivered.filter { $0 == IOSTripNotice.identifier }.count == (isOpened ? 0 : 1))
  }

  /// So does a start for background work, and it asks for its next run first.
  @Test func aStartForBackgroundWorkMentionsTheJourney() async throws {
    let left = try Phone(Self.settings[3], opened: Self.openings[1])
    try await left.leavePlace()
    let phone = try left.copy()
    let tasks = BackgroundTasks()
    let runtime = phone.makeRuntime(tasks)
    runtime.renewAlertsAfterLaunch()
    await runtime.runBackgroundWork(IOSBackgroundWork.processingIdentifier)
    #expect(phone.center.delivered.filter { $0 == IOSTripNotice.identifier }.count == 1)
    #expect(tasks.requests.first?.identifier == IOSBackgroundWork.processingIdentifier)
  }

  /// iOS starts Salah for its action in Shortcuts or for a control. That one has a service of its
  /// own and knows that nobody opened Salah. A refresh of the start itself, which doesn't know it,
  /// can replace its refresh, and the person hears of the journey all the same.
  @Test func aStartForAnActionMentionsTheJourney() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[1])
    try await phone.leavePlace()
    let replaced = phone.center.calls + 1
    var newer: Task<Void, Never>?
    phone.center.beforeCall = { @MainActor count in
      guard count == replaced else { return }
      newer = Task { await phone.runSalah(isOpen: nil) }
      await Phone.wait { phone.center.calls > count }
    }
    await phone.runSalah(isOpen: false, forAnIntent: true)
    await newer?.value
    #expect(newer != nil)
    #expect(phone.center.delivered.filter { $0 == IOSTripNotice.identifier }.count == 1)
  }

  /// A traveller who changes planes hears it in each place with another time, but not again where
  /// they come through once more. From the first renewal there, the last call keeps to the day of
  /// that place. Somebody who opened Salah in the first one, where it found no place, hears it in
  /// the next one at once.
  @Test(arguments: [false, true])
  func aTravellerWhoGoesOnHearsItThereToo(opensInLondon: Bool) async throws {
    let phone = try Phone(Self.even, opened: Self.openings[1])
    phone.saved.update { $0.preferences.useCurrentLocation = true }
    await phone.openSalah()
    phone.pass(hours: 5)
    for (place, times) in [
      ("Europe/London", opensInLondon ? 0 : 1), ("Asia/Tokyo", opensInLondon ? 1 : 2),
      ("Europe/London", 2),
    ] {
      let device = try #require(TimeZone(identifier: place))
      phone.deviceTimeZone.now = device
      if opensInLondon, phone.clock.now < phone.opened.addingTimeInterval(6 * 3_600) {
        await phone.openSalah()
      }
      for _ in 0..<5 {
        await phone.renewal.renewIfDue()
        let lastCall = try #require(phone.center.lastCallDate)
        #expect((9...21).contains(Phone.hour(of: lastCall, in: device)))
        phone.pass(hours: 4)
      }
      #expect(
        phone.center.delivered.filter { $0 == IOSTripNotice.identifier }.count == times, "\(place)")
    }
  }

  /// iOS turns the notice away. It doesn't count as heard, so the next renewal sends it.
  @Test func aTripNoticeIOSTurnsAwayComesLater() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[1])
    try await phone.leavePlace()
    phone.center.refusesAfter = 0
    await phone.renewal.renewIfDue()
    #expect(phone.center.shown(IOSTripNotice.identifier) == nil)
    phone.center.refusesAfter = nil
    await phone.renewal.renewIfDue()
    #expect(phone.center.shown(IOSTripNotice.identifier) != nil)
  }

  /// iOS suspends the extension in the middle of its first renewal on a journey and resumes it
  /// when the person is home again. Nobody needs to hear of the journey then.
  @Test func aRenewalResumedAtHomeMentionsNoJourney() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[1])
    let home = phone.deviceTimeZone.now
    try await phone.leavePlace()
    let suspended = phone.center.calls + 10
    phone.center.beforeCall = { @MainActor count in
      guard count == suspended else { return }
      phone.pass(hours: 30)
      phone.deviceTimeZone.now = home
    }
    await phone.renewal.renewIfDue()
    #expect(phone.center.calls > suspended)
    #expect(!phone.center.delivered.contains(IOSTripNotice.identifier))
    #expect(try await phone.center.contents == phone.wanted())
  }

  /// The same, and it's resumed there at night. The notice wakes nobody.
  @Test func aRenewalResumedAtNightMakesNoSound() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[1])
    try await phone.leavePlace()
    #expect(Phone.hour(of: phone.clock.now, in: phone.deviceTimeZone.now) == 11)
    let suspended = phone.center.calls + 10
    phone.center.beforeCall = { @MainActor count in
      guard count == suspended else { return }
      phone.pass(hours: 14)
    }
    await phone.renewal.renewIfDue()
    let notice = try #require(phone.center.shown(IOSTripNotice.identifier))
    #expect(notice.sound == nil)
    #expect(notice.interruptionLevel == .passive)
  }

  /// The last call arrives while iOS has suspended a renewal there, after each of its calls in
  /// turn. It's still true, and there's no better moment left, so it stays on the Lock Screen.
  @Test func aLastCallThatArrivesMeanwhileStays() async throws {
    let left = try Phone(Self.settings[0], opened: Self.openings[1])
    left.saved.update { $0.preferences.useCurrentLocation = true }
    await left.openSalah()
    let london = try #require(TimeZone(identifier: "Europe/London"))
    let lastCall = try #require(left.center.lastCallDate)
    #expect((9...21).contains(Phone.hour(of: lastCall, in: london)))
    left.deviceTimeZone.now = london
    left.pass(hours: lastCall.timeIntervalSince(left.opened) / 3_600 - 0.5)
    var moment = 0
    var happened = true
    while happened {
      moment += 1
      happened = false
      let phone = try left.copy()
      let suspended = phone.center.calls + moment
      phone.center.afterCall = { @MainActor count in
        guard count == suspended else { return }
        happened = true
        phone.pass(hours: 1)
      }
      await phone.renewal.renewIfDue()
      let isThere = phone.center.shown(IOSLastCall.identifier) != nil
      #expect(isThere == happened, "Suspended after call \(moment)")
      // Set again, iOS would keep it for the same day of the next month.
      if happened { #expect(phone.center.lastCallDate == nil, "Suspended after call \(moment)") }
    }
    #expect(moment > 10)
  }

  /// A widget's renewal puts a last call first, for an alert that's due soon. iOS turns that alert
  /// away, and now it's too late to say that the alerts are about to stop. So the renewal takes its
  /// own last call back.
  @Test func aRenewalTakesBackItsOwnLastCall() async throws {
    let phone = try Phone(Self.settings[0], opened: Self.openings[1])
    let next = try #require(try phone.enabledAlerts(days: 1).first)
    #expect(next.fireDate.timeIntervalSince(phone.opened) < 3 * 3_600)
    phone.center.refuses = phone.identifier(next)
    var wasPut = false
    phone.center.afterCall = { @MainActor _ in
      if phone.center.lastCallDate != nil { wasPut = true }
    }
    await phone.renewal.renewIfDue()
    #expect(wasPut)
    #expect(!phone.alerts.isEmpty)
    #expect(phone.center.lastCallDate == nil)
  }

  /// At home, the last call arrives while iOS has suspended a renewal that has just read what iOS
  /// holds. Then iOS ends the extension, at every later moment in turn. Until the next last call
  /// is there, the one that arrived stays.
  @Test func thereIsALastCallAtEveryMomentAfterAPause() async throws {
    let left = try Phone(Self.settings[0], opened: Self.openings[1])
    await left.openSalah()
    let lastCall = try #require(left.center.lastCallDate)
    left.pass(hours: lastCall.timeIntervalSince(left.opened) / 3_600 - 0.5)
    var moment = 0
    var finished = false
    while !finished {
      moment += 1
      let phone = try left.copy()
      let start = phone.center.calls
      phone.center.end(after: moment)
      phone.center.afterCall = { @MainActor count in
        if count == start + 3 { phone.pass(hours: 1) }
      }
      await phone.renewal.renewIfDue()
      finished = phone.center.calls - start <= moment
      let missing = try phone.firstMissing().fireDate
      let isToCome = phone.center.lastCallDate.map { $0 < missing } ?? false
      let isThere = phone.center.shown(IOSLastCall.identifier) != nil
      #expect(isToCome || isThere, "Ended after call \(moment)")
      // Then there are new alerts again, and the old one is no longer true.
      if finished { #expect(isToCome && !isThere) }
    }
    #expect(moment > 60)
  }

  /// At home, iOS suspends a renewal that has just read what iOS holds, and resumes it after three
  /// days, when reminders are missing already. Then iOS ends the extension, at every later moment
  /// in turn, and nothing runs again. Whatever alerts it could still add, the person hears that
  /// they have stopped only after the last of them.
  @Test func alertsAddedAfterAPauseOfDaysComeBeforeTheEnd() async throws {
    let left = try Phone(Self.settings[3], opened: Self.openings[1])
    await left.openSalah()
    left.pass(hours: 50)
    var moment = 2
    var finished = false
    while !finished {
      moment += 1
      let phone = try left.copy()
      let start = phone.center.calls
      phone.center.end(after: moment)
      phone.center.afterCall = { @MainActor count in
        if count == start + 3 { phone.pass(hours: 72) }
      }
      await phone.renewal.renewIfDue()
      finished = phone.center.calls - start <= moment
      phone.pass(hours: 20 * 24)
      let delivered = phone.center.delivered
      let last = try #require(delivered.lastIndex(where: IOSNotificationService.owns))
      let ended = delivered.indices.filter { delivered[$0] == IOSLastCall.endedIdentifier }
      #expect(ended.count == 1 && ended.allSatisfy { $0 > last }, "Ended after call \(moment)")
    }
    #expect(moment > 60)
  }

  /// At home, iOS suspends a renewal that has just read what iOS holds. The person travels and opens
  /// Salah there, which adds alerts and the notices before their end. When the renewal goes on days
  /// later, what's left of those alerts ends together. So the person is asked once, not twice.
  @Test func aTravellerIsAskedOnceAfterAPauseOfDays() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    phone.saved.update { $0.preferences.useCurrentLocation = true }
    await phone.openSalah()
    try phone.pass(until: IOSLastCall.prayersIdentifier)
    let london = try #require(TimeZone(identifier: "Europe/London"))
    let suspended = phone.center.calls + 3
    phone.center.afterCall = { @MainActor count in
      guard count == suspended else { return }
      phone.deviceTimeZone.now = london
      await phone.openSalah()
      #expect(phone.center.pendingIdentifiers.contains(IOSLastCall.prayersIdentifier))
      phone.pass(hours: 4 * 24)
    }
    await phone.renewal.renewIfDue()
    #expect(!phone.alerts.isEmpty)
    let before = phone.center.delivered.count
    phone.pass(hours: 10 * 24)
    let asked = phone.center.delivered[before...].filter {
      $0 == IOSLastCall.identifier || $0 == IOSLastCall.prayersIdentifier
    }
    #expect(asked == [IOSLastCall.identifier])
  }

  /// iOS suspends a renewal there, after each of its calls in turn, and resumes it only after the
  /// last alert or after the first one that's missing. Salah can no longer prolong them, so it
  /// mentions no alerts that don't come, doesn't say that they're about to stop, and leaves what
  /// was true. A day later, the person hears that they have stopped.
  @Test(arguments: [(settings[0], "Asia/Tokyo"), (settings[3], "Europe/London")])
  func aRenewalResumedAfterTheEndSaysNothingUntrue(_ setting: Setting, in place: String)
    async throws
  {
    let left = try Phone(setting, opened: Self.openings[1])
    left.saved.update { $0.preferences.useCurrentLocation = true }
    await left.openSalah()
    let held = left.alerts
    let enabled = try left.enabledAlerts(days: 20)
    let index = try #require(enabled.lastIndex { held.contains(left.identifier($0)) })
    let (last, end) = (enabled[index].fireDate, enabled[index + 1].fireDate)
    left.deviceTimeZone.now = try #require(TimeZone(identifier: place))
    left.pass(hours: end.timeIntervalSince(left.opened) / 3_600 - 31)
    for hours in [30.0, 6, 4] {
      for resumed in [
        last.addingTimeInterval(60), end.addingTimeInterval(3_600), end.addingTimeInterval(72_000),
      ] {
        var moment = 0
        var happened = true
        while happened {
          moment += 1
          happened = false
          let phone = try left.copy()
          phone.pass(hours: 31 - hours)
          let suspended = phone.center.calls + moment
          phone.center.afterCall = { @MainActor count in
            guard count == suspended else { return }
            happened = true
            phone.pass(hours: resumed.timeIntervalSince(phone.clock.now) / 3_600)
          }
          await phone.renewal.renewIfDue()
          guard happened else { break }
          phone.pass(hours: 6 * 24)
          let comment: Comment =
            "Suspended after call \(moment), \(hours) hours before the end, until \(resumed)"
          if let said = phone.center.deliveryDate(of: IOSTripNotice.identifier) {
            #expect(said < last, comment)
          }
          let asked = [IOSLastCall.identifier, IOSLastCall.prayersIdentifier]
            .compactMap(phone.center.deliveryDate)
          #expect(!asked.isEmpty && asked.allSatisfy { $0 < end }, comment)
          let ended = try #require(
            phone.center.deliveryDate(of: IOSLastCall.endedIdentifier), comment)
          #expect(ended >= last.addingTimeInterval(21 * 3_600), comment)
          #expect(ended <= end.addingTimeInterval(33 * 3_600), comment)
          #expect(phone.center.lateNotices.isEmpty, comment)
        }
        #expect(moment > 10)
      }
    }
  }

  /// The same journey, and nothing ran for more than a week.
  @Test func aLongPauseIsNoNewJourney() async throws {
    let phone = try Phone(Self.settings[0], opened: Self.openings[1])
    phone.saved.update { $0.preferences.useCurrentLocation = true }
    await phone.openSalah()
    phone.deviceTimeZone.now = try #require(TimeZone(identifier: "Europe/London"))
    for hours in [1.0, 200, 30] {
      await phone.renewal.renewIfDue()
      phone.pass(hours: hours)
    }
    await phone.renewal.renewIfDue()
    #expect(phone.center.delivered.filter { $0 == IOSTripNotice.identifier }.count == 1)
  }

  /// iOS ends the extension at every moment of its first renewal there, and the next start
  /// finishes it. The person hears of the journey, and only an end just between the notice and
  /// its record makes that twice.
  @Test func aRenewalCutOffMentionsAJourneyOnce() async throws {
    let left = try Phone(Self.settings[3], opened: Self.openings[1])
    try await left.leavePlace()
    var moment = 0
    var repeated = 0
    var finished = false
    while !finished {
      let phone = try left.copy()
      let start = phone.center.calls
      phone.center.end(after: moment)
      await phone.renewal.renewIfDue()
      finished = phone.center.calls - start <= moment
      phone.center.end(after: nil)
      await phone.renewal.renewIfDue()
      let times = phone.center.delivered.filter { $0 == IOSTripNotice.identifier }.count
      #expect((1...2).contains(times), "Ended after call \(moment)")
      repeated += times - 1
      moment += 1
    }
    #expect(moment > 20)
    #expect(repeated == 1)
  }

  /// In the background, Salah can have more than one reason to renew the alerts, and each refresh
  /// replaces the one before, at every moment in turn. That makes it twice only where the newer
  /// one begins just between the older one's notice and its record.
  @Test func refreshesThatReplaceEachOtherMentionAJourneyOnce() async throws {
    let left = try Phone(Self.settings[3], opened: Self.openings[1])
    try await left.leavePlace()
    var moment = 0
    var repeated = 0
    var happened = true
    while happened {
      moment += 1
      happened = false
      let phone = try left.copy()
      let replaced = phone.center.calls + moment
      var newer: Task<Void, Never>?
      phone.center.beforeCall = { @MainActor count in
        guard count == replaced else { return }
        happened = true
        newer = Task { await phone.runSalah(isOpen: false) }
        await Phone.wait { phone.center.calls > count }
      }
      await phone.runSalah(isOpen: false)
      await newer?.value
      let times = phone.center.delivered.filter { $0 == IOSTripNotice.identifier }.count
      #expect((1...2).contains(times), "Replaced at call \(moment)")
      repeated += times - 1
    }
    #expect(moment > 20)
    #expect(repeated <= 2)
  }

  /// Near a border, a phone can take its time from the other side's network several times a day,
  /// also at home. That's one journey, however often Salah is opened and finds the place again,
  /// and no alert is left out.
  @Test(arguments: [false, true])
  func aPhoneNearABorderHearsItOnce(opensDaily: Bool) async throws {
    let phone = try Phone(Self.even, opened: Self.openings[1])
    phone.saved.update { $0.preferences.useCurrentLocation = true }
    await phone.openSalah()
    let home = phone.deviceTimeZone.now
    let other = try #require(TimeZone(identifier: "Africa/Cairo"))
    for step in 1...(10 * 4) {
      phone.pass(hours: 6)
      if !step.isMultiple(of: 3) {
        phone.deviceTimeZone.now = phone.deviceTimeZone.now == home ? other : home
      }
      if opensDaily, step.isMultiple(of: 4) {
        // A fix never lands on the same coordinates twice.
        phone.saved.update { $0.preferences.location?.latitude += 0.000_01 }
        await phone.openSalah()
      }
      await phone.renewal.renewIfDue()
    }
    let delivered = phone.center.delivered
    #expect(delivered.filter { $0 == IOSTripNotice.identifier }.count == 1)
    #expect(
      delivered.filter { $0 != IOSTripNotice.identifier }
        == (try phone.enabledAlerts(days: 10).map(phone.identifier)))
  }

  /// A journey that begins within a week of the last one isn't mentioned again. One after that is.
  @Test func aNewJourneyIsMentionedAfterAWeekAtHome() async throws {
    let phone = try Phone(Self.even, opened: Self.openings[1])
    phone.saved.update { $0.preferences.useCurrentLocation = true }
    await phone.openSalah()
    let home = phone.deviceTimeZone.now
    let london = try #require(TimeZone(identifier: "Europe/London"))
    for (daysAtHome, heard) in [(0, 1), (6, 1), (8, 2)] {
      phone.deviceTimeZone.now = home
      for _ in 0..<daysAtHome {
        await phone.renewal.renewIfDue()
        #expect(phone.center.shown(IOSTripNotice.identifier) == nil)
        phone.pass(hours: 24)
      }
      phone.deviceTimeZone.now = london
      await phone.renewal.renewIfDue()
      let times = phone.center.delivered.filter { $0 == IOSTripNotice.identifier }.count
      #expect(times == heard, "After \(daysAtHome) days at home")
    }
  }

  /// Other settings for the same place, as from Control Center, are no reason to say it again.
  @Test func mutingAwayFromThePlaceSaysNothingNew() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[1])
    phone.saved.update { $0.preferences.useCurrentLocation = true }
    await phone.openSalah()
    phone.deviceTimeZone.now = try #require(TimeZone(identifier: "Europe/London"))
    await phone.renewal.renewIfDue()
    for _ in 0..<3 {
      phone.saved.update { $0.preferences.muteSounds.toggle() }
      await phone.runSalah(isOpen: false)
      phone.pass(hours: 1)
      await phone.renewal.renewIfDue()
    }
    #expect(phone.center.delivered.filter { $0 == IOSTripNotice.identifier }.count == 1)
  }

  /// In the last hours before the end, the last call can be too late for a better moment there.
  /// It keeps its own, but no button that can't help.
  @Test func aLastCallThatCannotMoveLosesItsButton() async throws {
    let phone = try Phone(Self.settings[0], opened: Self.openings[1])
    phone.saved.update { $0.preferences.useCurrentLocation = true }
    await phone.openSalah()
    let lastCall = try #require(phone.center.lastCallDate)
    phone.pass(hours: lastCall.addingTimeInterval(-3_600).timeIntervalSince(phone.opened) / 3_600)
    // An hour before it arrives, it's late in the evening there.
    let offset = 23 * 3_600 - Int(Phone.hour(of: phone.clock.now, in: .gmt) * 3_600)
    phone.deviceTimeZone.now = try #require(
      TimeZone(secondsFromGMT: offset > 14 * 3_600 ? offset - 86_400 : offset))
    for _ in 0..<2 {
      await phone.renewal.renewIfDue()
      #expect(phone.center.lastCallDate == lastCall)
      let content = try #require(phone.center.pending[IOSLastCall.identifier]?.content)
      #expect(phone.center.buttons(of: content).isEmpty)
      #expect(content.body == "Open Salah to renew them.")
      phone.center.forgetChanges()
    }
    await phone.renewal.renewIfDue()
    #expect(phone.center.changes == 0)
  }

  /// Somebody leaves the place shortly before the alerts end, and only an open Salah could prolong
  /// them. They still hear before the end that the alerts are about to stop, also where it's too
  /// late for a better moment there, and never after it.
  @Test(arguments: [settings[0], settings[3]])
  func theLastCallComesBeforeTheEndThereToo(_ setting: Setting) async throws {
    let left = try Phone(setting, opened: Self.openings[1])
    left.saved.update { $0.preferences.useCurrentLocation = true }
    await left.openSalah()
    let last = try #require(left.alerts.last.flatMap { left.center.pending[$0] })
    let end = PhoneNotificationCenter.date(of: last)
    left.deviceTimeZone.now = try #require(TimeZone(identifier: "Europe/London"))
    left.pass(hours: end.timeIntervalSince(left.opened) / 3_600 - 31)
    for hours in 1...30 {
      let phone = try left.copy()
      phone.pass(hours: Double(31 - hours))
      await phone.renewal.renewIfDue()
      phone.pass(hours: 5 * 24)
      let arrivals = [IOSLastCall.identifier, IOSLastCall.prayersIdentifier].filter {
        phone.center.shown($0)?.title == "Your prayer alerts are about to stop"
      }.compactMap(phone.center.deliveryDate)
      #expect(arrivals.count == 1, "\(hours) hours before the end")
      #expect(arrivals.allSatisfy { $0 < end }, "\(hours) hours before the end")
    }
  }

  /// Once the person has heard it, a widget's timelines there have nothing to renew, also in the
  /// hours between the last call and the last alert. They only look.
  @Test func awayThereIsNothingToRenew() async throws {
    let phone = try Phone(Self.even, opened: Self.openings[1])
    phone.saved.update { $0.preferences.useCurrentLocation = true }
    await phone.openSalah()
    phone.deviceTimeZone.now = try #require(TimeZone(identifier: "Europe/London"))
    await phone.renewal.renewIfDue()
    for _ in 0..<(10 * 8) {
      phone.pass(hours: 3)
      let calls = phone.center.calls
      await phone.renewal.renewIfDue()
      #expect(phone.center.calls == calls + 2)
    }
    #expect(phone.alerts.isEmpty)
  }

  /// The way back counts at once: Salah was opened on the journey and found the new place. So does
  /// the same journey once more in that week, after Salah was opened at home.
  @Test func theWayBackIsAJourneyToo() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[1])
    phone.saved.update { $0.preferences.useCurrentLocation = true }
    await phone.openSalah()
    let (home, atHome) = (phone.deviceTimeZone.now, phone.preferences)
    let london = try #require(TimeZone(identifier: "Europe/London"))
    phone.deviceTimeZone.now = london
    await phone.renewal.renewIfDue()
    let there = try #require(phone.center.shown(IOSTripNotice.identifier))
    #expect(there.title == "Your prayer alerts are still for Makkah")
    phone.saved.update { $0.preferences = Phone.moved($0.preferences) }
    await phone.openSalah()
    #expect(phone.center.shown(IOSTripNotice.identifier) == nil)
    phone.pass(hours: 24)
    phone.deviceTimeZone.now = home
    await phone.renewal.renewIfDue()
    let back = try #require(phone.center.shown(IOSTripNotice.identifier))
    #expect(back.title == "Your prayer alerts are still for London")
    phone.saved.update { $0.preferences = atHome }
    await phone.openSalah()
    #expect(phone.center.shown(IOSTripNotice.identifier) == nil)
    phone.pass(hours: 24)
    phone.deviceTimeZone.now = london
    await phone.renewal.renewIfDue()
    let again = try #require(phone.center.shown(IOSTripNotice.identifier))
    #expect(again.title == "Your prayer alerts are still for Makkah")
  }

  /// The notice goes once it's no longer true: back home, and when the person turns every alert
  /// off, in Salah or as the widget finds it.
  @Test(arguments: [(nil, false), (Change.noAlerts, false), (.noAlerts, true)])
  func aTripNoticeThatIsNoLongerTrueGoes(_ change: Change?, isOpened: Bool) async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    phone.saved.update { $0.preferences.useCurrentLocation = true }
    await phone.openSalah()
    let home = phone.deviceTimeZone.now
    phone.deviceTimeZone.now = try #require(TimeZone(identifier: "Europe/London"))
    await phone.renewal.renewIfDue()
    #expect(phone.center.shown(IOSTripNotice.identifier) != nil)
    if let change {
      phone.saved.update { change.apply(to: &$0.preferences) }
    } else {
      phone.deviceTimeZone.now = home
    }
    if isOpened { await phone.openSalah() } else { await phone.renewal.renewIfDue() }
    #expect(phone.center.shown(IOSTripNotice.identifier) == nil)
    #expect(try await phone.center.contents == phone.wanted())
  }

  /// A widget can find the journey while Salah is open and already looks for the new place. The
  /// notice doesn't come over Salah then, but it's there when the person leaves.
  @Test func anOpenSalahShowsNoTripNotice() throws {
    let phone = try Phone(Self.settings[0], opened: Self.openings[0])
    #expect(phone.service.foregroundPresentationOptions(for: IOSTripNotice.identifier) == .list)
    for identifier in IOSLastCall.identifiers {
      #expect(phone.service.foregroundPresentationOptions(for: identifier).contains(.banner))
    }
  }

  /// Nobody hears of a journey who chose a city, or who has no alerts.
  @Test func onlyAlertsOfAFollowedPlaceMentionAJourney() async throws {
    for (follows, hasAlerts) in [(false, true), (true, false)] {
      let phone = try Phone(Self.settings[3], opened: Self.openings[1])
      phone.saved.update {
        $0.preferences.useCurrentLocation = follows
        if !hasAlerts { Change.noAlerts.apply(to: &$0.preferences) }
      }
      await phone.openSalah()
      phone.deviceTimeZone.now = try #require(TimeZone(identifier: "Europe/London"))
      phone.pass(hours: 24)
      await phone.renewal.renewIfDue()
      await phone.runSalah(isOpen: false)
      #expect(!phone.center.delivered.contains(IOSTripNotice.identifier))
    }
  }

  /// A widget's next timeline renews the alerts, and doesn't wait for them.
  @Test func aWidgetsTimelineRenewsTheAlerts() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    _ = IOSPrayerWidgetProvider(renewal: phone.renewal).timeline(for: .systemSmall)
    for _ in 0..<1_000 where phone.center.pending.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(!phone.center.pending.isEmpty)
    await phone.renewal.renewIfDue()
    #expect(try await phone.center.contents == phone.wanted())
  }

  /// Version 1.0 kept reminders for two days only and had no last call. iOS also keeps the
  /// categories it was given, which didn't ask to hear of cleared alerts. The renewal after an
  /// update brings all three, before anyone has opened Salah, and also to someone who has left
  /// the saved place: the last prayer time iOS holds is further away than the new reminders.
  @Test(arguments: [settings[2], settings[3]], [false, true])
  func anUpdateBringsEverythingBeforeSalahIsOpened(_ setting: Setting, isAway: Bool)
    async throws
  {
    let phone = try Phone(setting, opened: Self.openings[0])
    try await phone.installAsVersion1()
    #expect(phone.center.categories.isEmpty)
    if isAway {
      phone.saved.update { $0.preferences.useCurrentLocation = true }
      phone.deviceTimeZone.now = try #require(TimeZone(identifier: "Europe/London"))
    }
    await phone.renewal.renewIfDue()
    // The traveller also hears whose alerts they get. That takes no place from any of them.
    #expect((phone.center.shown(IOSTripNotice.identifier) != nil) == isAway)
    #expect(try await phone.center.contents == phone.wanted())
    for request in phone.center.pending.values {
      let category = try #require(phone.center.category(of: request.content))
      #expect(category.options.contains(.customDismissAction))
    }
  }

  /// iOS terminates a process that sleeps with a lock on a shared file, and it can suspend a
  /// widget at any moment. So the widget reads the settings without the lock.
  @Test func theWidgetReadsTheSettingsWithoutTheirLock() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = IOSSharedPreferencesStore(directory: folder)
    #expect(try store.peek() == nil)
    var preferences = IOSPreferences()
    preferences.muteSounds = true
    try store.save(preferences)
    let lock = try #require(
      FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL }.first { $0.pathExtension == "lock" })
    let descriptor = open(lock.path, O_RDWR)
    defer { close(descriptor) }
    #expect(flock(descriptor, LOCK_EX) == 0)
    #expect(try store.peek() == preferences.normalized())
  }

  /// iOS has every alert the saved settings enable up to the last of those it `held`, and none
  /// after that. The last call comes in time for the first that's missing.
  private func expectAlerts(
    of phone: Phone, endingLike held: [String], _ comment: Comment? = nil,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let enabled = try phone.enabledAlerts(days: 20).filter { $0.fireDate > phone.clock.now }
      .map(phone.identifier)
    let end = try #require(
      enabled.lastIndex(where: held.contains), comment, sourceLocation: sourceLocation)
    let alerts = phone.alerts
    #expect(alerts == Array(enabled[...end]), comment, sourceLocation: sourceLocation)
    let contents = phone.center.contents
    let wanted = try await phone.wanted()
    #expect(
      alerts.allSatisfy { contents[$0] == wanted[$0] }, comment, sourceLocation: sourceLocation)
    let missing = try phone.firstMissing()
    let lastCall = try #require(phone.center.lastCallDate, comment, sourceLocation: sourceLocation)
    #expect(
      (3..<16).contains(missing.fireDate.timeIntervalSince(lastCall) / 3_600), comment,
      sourceLocation: sourceLocation)
  }

  // MARK: The app's process

  /// Whoever waits for a refresh, such as a background task that ends when it returns, finds
  /// the newest plan installed, also when a newer refresh replaced the one it waited for.
  @Test func aReplacedRefreshReturnsOnceTheNewestPlanIsInstalled() async throws {
    let phone = try Phone(Self.settings[0], opened: Self.openings[0])
    phone.center.afterCall = { _ in try? await Task.sleep(for: .milliseconds(1)) }
    // As the app does when its first read of the permission differs from what it had stored.
    var newest: Task<Void, Never>?
    phone.service.onAuthorizationChanged = { _ in
      guard newest == nil else { return }
      newest = Task { await phone.openSalah() }
    }
    await phone.openSalah()
    let alerts = phone.center.pendingIdentifiers.filter(IOSNotificationService.owns)
    #expect(alerts.count == 62)
    await newest?.value
  }

  /// A first installation ends at every moment in turn, and nothing runs again. Within a day, the
  /// person hears that the alerts are about to stop, and not only the reminders: hardly any of
  /// the prayer times' own are there.
  @Test func aFirstInstallationCutOffSpeaksOfEveryAlert() async throws {
    var moment = 0
    while true {
      let phone = try Phone(Self.settings[3], opened: Self.openings[1])
      phone.center.end(after: moment)
      await phone.openSalah()
      let finished = phone.center.calls <= moment
      phone.center.end(after: nil)
      if finished { break }
      moment += 1
      guard phone.center.changes > 0 else { continue }
      // Its last calls set the notices for good.
      let isComplete = phone.alerts.count == 61
      phone.pass(hours: 30 * 24)
      let asked = try #require(phone.center.deliveryDate(of: IOSLastCall.identifier))
      if isComplete {
        #expect(asked < (try phone.firstMissingAndEnd().missing.fireDate))
      } else {
        #expect(asked.timeIntervalSince(phone.opened) <= 86_400, "Ended after call \(moment)")
        let title = phone.center.shown(IOSLastCall.identifier)?.title
        #expect(title == "Your prayer alerts are about to stop", "Ended after call \(moment)")
      }
    }
    #expect(moment > 65)
  }

  /// Two changes in quick succession, the second one by turns in Salah and by an intent, as from
  /// Control Center. iOS answers one of the older installation's calls, each in turn, only once
  /// the newer one is complete. The older one changes nothing more then. While the older one
  /// installs its alerts, the newer one waits for it, so that call is answered.
  @Test func anOlderInstallationNeverReplacesANewerOne() async throws {
    let installed = try Phone(Self.settings[3], opened: Self.openings[0])
    await installed.openSalah()
    var moment = 0
    var complete = 0
    var happened = true
    while happened {
      moment += 1
      happened = false
      let phone = try installed.copy()
      phone.saved.update { Change.city.apply(to: &$0.preferences) }
      let late = phone.center.calls + moment
      var newer: Task<Void, Never>?
      phone.center.afterCall = { @MainActor count in
        guard count == late else { return }
        happened = true
        phone.saved.update { Change.times.apply(to: &$0.preferences) }
        var isComplete = false
        newer = Task {
          await phone.runSalah(isOpen: true, forAnIntent: count.isMultiple(of: 2))
          isComplete = true
        }
        // It works out its plan before its third call. After that, it pauses only to wait: twenty
        // other tasks come through, one after another, and it still hasn't called iOS again.
        var calls = 0
        var passed = 0
        while !isComplete, passed < 20 {
          if phone.center.calls < count + 3 || calls != phone.center.calls {
            calls = phone.center.calls
            passed = 0
          }
          await Self.letAnotherTaskPass()
          passed += 1
        }
        if isComplete { complete += 1 }
      }
      await phone.openSalah()
      await newer?.value
      #expect(try await phone.center.contents == phone.wanted(), "Late: call \(moment)")
    }
    #expect(moment > 60)
    #expect(complete > 10)
  }

  /// Waits for a task that starts now, pauses briefly and has a low priority. On a busy machine
  /// it's as slow as the work it's compared with, which a fixed time isn't. Awaiting the task
  /// itself would raise its priority.
  private static func letAnotherTaskPass() async {
    await withCheckedContinuation { continuation in
      Task.detached(priority: .low) {
        try? await Task.sleep(for: .milliseconds(5))
        continuation.resume()
      }
    }
  }

  @Test func aTapOpensTodayAndClearingAnAlertRenewsThem() async throws {
    let phone = try Phone(Self.settings[0], opened: Self.openings[0])
    var opened: [URL] = []
    var renewals = 0
    phone.service.onOpenURL = { opened.append($0) }
    phone.service.onRenew = { renewals += 1 }
    await phone.openSalah()
    let alert = try #require(
      phone.center.pendingIdentifiers.first(where: IOSNotificationService.owns))
    let own = [alert] + IOSAlertInstaller.noticeIdentifiers
    for identifier in own + ["another.app"] {
      await phone.service.respond(to: UNNotificationDefaultActionIdentifier, on: identifier)
      await phone.service.respond(to: UNNotificationDismissActionIdentifier, on: identifier)
    }
    let today = try #require(URL(string: "salah://today"))
    #expect(opened == Array(repeating: today, count: own.count))
    #expect(renewals == own.count)
    // iOS reports a cleared alert only for a category that asks for it. Only the notices have
    // a button.
    for request in phone.center.pending.values {
      let category = try #require(phone.center.category(of: request.content))
      #expect(category.options.contains(.customDismissAction))
      #expect(category.actions.count == (IOSNotificationService.owns(request.identifier) ? 0 : 1))
    }
  }

  /// The running app, from iOS's report of a cleared alert to the installed alerts.
  @Test func clearingAnAlertRunsSalahsOwnRenewal() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    let tasks = BackgroundTasks()
    let runtime = phone.makeRuntime(tasks)
    let alert = IOSNotificationService.prefix + "prayers/2026-12-29/fajr/atTime"
    await phone.service.respond(to: UNNotificationDismissActionIdentifier, on: alert)
    #expect(try await phone.center.contents == phone.wanted())
    #expect(tasks.requests.map(\.identifier) == IOSBackgroundWork.identifiers)
    // iOS started Salah for the alert, and shows its scene in the background. What it was asked
    // for keeps its place.
    runtime.deactivate(inBackground: true)
    await runtime.renewAlerts()
    #expect(tasks.requests.count == 2)
    // Leaving the screen counts anew from then.
    await runtime.activate()
    let before = tasks.requests.count
    runtime.deactivate(inBackground: true)
    #expect(tasks.requests.count == before + 2)
  }

  /// iOS suspends Salah in the middle of a renewal and resumes it days later, for a cleared
  /// alert. That start brings the alerts of its own day.
  @Test func aClearedAlertDoesNotSettleForASuspendedRenewal() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    let runtime = phone.makeRuntime(BackgroundTasks())
    var woken: Task<Void, Never>?
    phone.center.beforeCall = { @MainActor count in
      guard count == 20 else { return }
      phone.pass(hours: 72)
      let alert = IOSNotificationService.prefix + "prayers/2026-12-29/fajr/atTime"
      woken = Task {
        await phone.service.respond(to: UNNotificationDismissActionIdentifier, on: alert)
      }
    }
    await runtime.renewAlerts()
    await woken?.value
    #expect(woken != nil)
    #expect(try await phone.center.contents == phone.wanted())
  }

  @Test func onlyOpeningSalahRenewsForAPersonWhoTravelled() async throws {
    let phone = try Phone(Self.settings[3], opened: Self.openings[0])
    phone.saved.update { $0.preferences.useCurrentLocation = true }
    phone.deviceTimeZone.now = try #require(TimeZone(identifier: "Europe/London"))
    let runtime = phone.makeRuntime(BackgroundTasks())
    await runtime.renewAlerts()
    #expect(phone.center.pendingIdentifiers.isEmpty)
    await runtime.activate()
    #expect(phone.center.pendingIdentifiers.count == 64)
    runtime.deactivate(inBackground: true)
  }

  // MARK: Background work

  @Test func onlyMissingBackgroundRequestsAreSubmitted() async throws {
    let tasks = BackgroundTasks()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let work = IOSBackgroundWork(center: tasks, now: { now })
    work.submit()
    #expect(tasks.requests.map(\.identifier) == IOSBackgroundWork.identifiers)
    #expect(tasks.requests.allSatisfy { $0.earliestBeginDate == now.addingTimeInterval(21_600) })
    #expect(tasks.requests[0] is BGAppRefreshTaskRequest)
    let processing = try #require(tasks.requests[1] as? BGProcessingTaskRequest)
    #expect(!processing.requiresExternalPower && !processing.requiresNetworkConnectivity)

    await work.submitMissing()
    #expect(tasks.requests.count == 2)
    tasks.finish(IOSBackgroundWork.refreshIdentifier)
    await work.submitMissing()
    #expect(tasks.requests.map(\.identifier).suffix(1) == [IOSBackgroundWork.refreshIdentifier])
    #expect(tasks.requests.count == 3)
  }

  /// iOS runs only the work the app declares.
  @Test func theAppDeclaresItsBackgroundWork() throws {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("SalahIOS/Info.plist")
    let info = try #require(NSDictionary(contentsOf: file))
    #expect(
      info["BGTaskSchedulerPermittedIdentifiers"] as? [String] == IOSBackgroundWork.identifiers)
    let modes = try #require(info["UIBackgroundModes"] as? [String])
    #expect(Set(modes).isSuperset(of: ["fetch", "processing"]))
  }
}

/// An iPhone with Salah on it: its clock, its notification center, the saved settings, the
/// app's service and the widget's renewal.
@MainActor private final class Phone {
  let opened: Date
  let clock: Clock
  let center: PhoneNotificationCenter
  let saved: SavedSettings
  let service: IOSNotificationService
  /// The service that an intent makes for itself.
  private(set) lazy var intents = Self.service(
    files, center, clock, pump, installDelegate: false)
  let renewal: IOSAlertRenewal
  let deviceTimeZone: DeviceTimeZone
  let screen = Screen()
  private let files: URL
  private let pump: IOSNotificationService.Pump
  let activities = ExpiringActivities()
  private let setting: AlertRenewalTests.Setting
  private var runtime: IOSAppRuntime?
  // The moments of one test expect the same results, and working those out takes a while.
  private static var wanted:
    [(preferences: IOSPreferences, date: Date, zone: TimeZone, contents: [String: String])] = []
  private static var enabled:
    [(preferences: IOSPreferences, opened: Date, days: Int, alerts: [PlannedAlert])] = []

  init(_ setting: AlertRenewalTests.Setting, opened text: String) throws {
    self.setting = setting
    opened = try #require(ISO8601DateFormatter().date(from: text))
    var preferences = IOSPreferences()
    preferences.location = PrayerLocation(
      latitude: 21.4225, longitude: 39.8262,
      timeZone: try #require(TimeZone(identifier: "Asia/Riyadh")), countryCode: "SA",
      name: "Makkah")
    preferences.language = .english
    preferences.setPlaceName(
      "Makkah", languageCode: "en", for: try #require(preferences.location))
    preferences.onboardingCompleted = true
    for kind in PrayerKind.allCases {
      var alerts = preferences.alerts(for: kind)
      alerts.atTime = setting.atTime.contains(kind)
      alerts.beforeEnabled = setting.before.contains(kind)
      alerts.afterEnabled = setting.after.contains(kind)
      alerts.sound = .system
      alerts.beforeSound = .system
      alerts.afterSound = .system
      preferences.notifications[kind] = alerts
    }
    let clock = Clock(opened)
    let center = PhoneNotificationCenter(now: { clock.now })
    let saved = SavedSettings(preferences.normalized())
    let deviceTimeZone = DeviceTimeZone(try #require(preferences.location).timeZone)
    files = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    pump = IOSNotificationService.Pump(
      IOSAlertInstaller(
        center: center, now: { clock.now }, deviceTimeZone: { deviceTimeZone.now },
        isOnScreen: { [screen] in screen.showsSalah }))
    service = Self.service(files, center, clock, pump, installDelegate: true)
    renewal = IOSAlertRenewal(
      center: center, load: { saved.value }, now: { clock.now },
      deviceTimeZone: { deviceTimeZone.now }, askForTime: { [activities] in activities.run($0) })
    self.deviceTimeZone = deviceTimeZone
    self.clock = clock
    self.center = center
    self.saved = saved
  }

  /// A service with sounds of its own, which it needs only to prepare them.
  private static func service(
    _ folder: URL, _ center: PhoneNotificationCenter, _ clock: Clock,
    _ pump: IOSNotificationService.Pump, installDelegate: Bool
  ) -> IOSNotificationService {
    defer { try? FileManager.default.removeItem(at: folder) }
    return IOSNotificationService(
      center: center,
      files: IOSAudioFiles(
        audioDirectory: folder.appendingPathComponent("Audio"),
        soundsDirectory: folder.appendingPathComponent("Sounds")),
      installDelegate: installDelegate, now: { clock.now }, pump: pump)
  }

  var preferences: IOSPreferences { saved.value.preferences }
  /// What the newest installation left for the next one.
  var record: IOSAlertRecord? { IOSAlertRecord(in: Array(center.pending.values)) }

  /// A phone with the same settings, notifications and time, whose Salah has just started.
  /// Nothing has changed its notifications yet.
  func copy() throws -> Phone {
    let phone = try Phone(setting, opened: ISO8601DateFormatter().string(from: opened))
    phone.clock.now = clock.now
    phone.deviceTimeZone.now = deviceTimeZone.now
    phone.saved.update { $0.preferences = preferences }
    phone.center.take(over: center)
    return phone
  }

  /// Salah installs the saved settings' alerts, as it does whenever it runs.
  func openSalah() async { await runSalah(isOpen: true) }

  /// The same without showing Salah, as for a cleared alert or an intent, or from a start that
  /// doesn't know yet what it's for.
  func runSalah(isOpen: Bool?, forAnIntent: Bool = false) async {
    await (forAnIntent ? intents : service).refresh(
      schedule: preferences.mirror?.schedule, preferences: preferences, now: clock.now,
      isOpen: isOpen)
  }

  /// Waits for up to ten seconds.
  static func wait(until isTrue: () -> Bool) async {
    for _ in 0..<2_000 where !isTrue() { try? await Task.sleep(for: .milliseconds(5)) }
  }

  /// The time of day at `date`, in hours.
  static func hour(of date: Date, in timeZone: TimeZone) -> Double {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return date.timeIntervalSince(calendar.startOfDay(for: date)) / 3_600
  }

  /// Salah has installed the alerts of the place it found. Three days later, the device keeps
  /// another time.
  func leavePlace() async throws {
    saved.update { $0.preferences.useCurrentLocation = true }
    await openSalah()
    pass(hours: 80)
    deviceTimeZone.now = try #require(TimeZone(identifier: "America/Los_Angeles"))
  }

  /// The alerts iOS holds, in order.
  var alerts: [String] {
    center.pending.values.filter { IOSNotificationService.owns($0.identifier) }
      .sorted { PhoneNotificationCenter.date(of: $0) < PhoneNotificationCenter.date(of: $1) }
      .map(\.identifier)
  }

  /// Once everything has arrived: the first enabled alert that never came, and the first one
  /// after the last that did.
  func firstMissingAndEnd() throws -> (missing: PlannedAlert, end: PlannedAlert) {
    let enabled = try enabledAlerts(days: 70)
    let delivered = Set(center.delivered)
    let hasArrived = enabled.map { delivered.contains(identifier($0)) }
    let missing = try #require(hasArrived.firstIndex(of: false))
    let last = try #require(hasArrived.lastIndex(of: true))
    return (enabled[missing], enabled[last + 1])
  }

  /// The first enabled alert from now on that iOS doesn't hold.
  func firstMissing() throws -> PlannedAlert {
    let held = center.pendingIdentifiers
    return try #require(
      try enabledAlerts(days: 30).first {
        $0.fireDate > clock.now && !held.contains(identifier($0))
      })
  }

  /// The same settings in London.
  static func moved(_ preferences: IOSPreferences) -> IOSPreferences {
    var preferences = preferences
    let london = PrayerLocation(
      latitude: 51.5074, longitude: -0.1278,
      timeZone: TimeZone(identifier: "Europe/London") ?? .gmt, countryCode: "GB", name: "London")
    preferences.location = london
    preferences.setPlaceName("London", languageCode: "en", for: london)
    return preferences.normalized()
  }

  /// What a new phone with the same settings installs at the same time.
  func wanted() async throws -> [String: String] {
    let (preferences, date, zone) = (preferences, clock.now, deviceTimeZone.now)
    let known = Self.wanted.first {
      $0.preferences == preferences && $0.date == date && $0.zone == zone
    }
    if let known { return known.contents }
    let phone = try Phone(setting, opened: ISO8601DateFormatter().string(from: date))
    phone.clock.now = date
    phone.deviceTimeZone.now = zone
    phone.saved.update { $0.preferences = preferences }
    await phone.openSalah()
    Self.wanted.append((preferences, date, zone, phone.center.contents))
    return phone.center.contents
  }

  /// The alerts version 1.0 installed, in words of its own: sixty, reminders for two days only,
  /// and no last call.
  func installAsVersion1() async throws {
    let planner = AlertPlanner()
    let alerts = try planner.schedule(
      try #require(preferences.mirror?.schedule), namespace: IOSNotificationService.namespace,
      from: clock.now, to: clock.now.addingTimeInterval(14 * 86_400),
      maximumReminderOffset: .seconds(120 * 60)
    ) { IOSNotificationPolicy.settings(for: $0, preferences: preferences) { _ in true } }
    let content = IOSPrayerNotificationContent(preferences: preferences)
    let clock = clock
    let scheduler = NotificationScheduler(
      identifierPrefix: IOSNotificationService.prefix, namespace: IOSNotificationService.namespace,
      center: center, now: { clock.now })
    _ = try await scheduler.apply(
      planner.notificationPlan(alerts, from: clock.now, budget: AlertBudget(maxPending: 60))
    ) { alert in
      let older = content.make(alert)
      older.body = "Version 1.0"
      return older
    }
    #expect(center.pending.count == 60)
    center.forgetChanges()
  }

  /// Salah itself, with this phone's notifications and settings.
  func makeRuntime(_ tasks: BackgroundTasks) -> IOSAppRuntime {
    let clock = clock
    let runtime = IOSAppRuntime(
      configuration: IOSLaunchConfiguration(
        repository: PhonePreferences(saved), now: { clock.now }),
      notifications: service,
      activities: IOSActivityCoordinator(
        lifecycle: IOSActivityLifecycle(activities: { [] }, end: { _ in })),
      watch: IOSWatchSync(session: nil), backgroundWork: IOSBackgroundWork(center: tasks))
    self.runtime = runtime
    return runtime
  }

  func pass(hours: Double) {
    clock.now = clock.now.addingTimeInterval(hours * 3_600)
    center.deliver(until: clock.now)
  }

  /// Lets time pass until a notification has arrived.
  func pass(until identifier: String) throws {
    for _ in 0..<(80 * 24) where center.deliveryDate(of: identifier) == nil { pass(hours: 1) }
    _ = try #require(center.deliveryDate(of: identifier))
  }

  func identifier(_ alert: PlannedAlert) -> String {
    alert.id.requestIdentifier(prefix: IOSNotificationService.prefix)
  }

  /// Every alert the settings enable from the opening on, in order, whatever iOS holds.
  func enabledAlerts(days: Int) throws -> [PlannedAlert] {
    let (preferences, opened) = (preferences, opened)
    let known = Self.enabled.first {
      $0.preferences == preferences && $0.opened == opened && $0.days == days
    }
    if let known { return known.alerts }
    let schedule = try #require(preferences.mirror?.schedule)
    var alerts: [PlannedAlert] = []
    for day in stride(from: 0, to: days, by: 20) {
      alerts += try AlertPlanner().schedule(
        schedule, namespace: IOSNotificationService.namespace,
        from: opened.addingTimeInterval(Double(day) * 86_400),
        to: opened.addingTimeInterval(Double(min(day + 20, days)) * 86_400)
      ) {
        IOSNotificationPolicy.settings(for: $0, preferences: preferences) { _ in true }
      }.alerts
    }
    Self.enabled.append((preferences, opened, days, alerts))
    return alerts
  }
}

nonisolated private final class Clock: @unchecked Sendable {
  private let lock = NSLock()
  private var date: Date
  init(_ date: Date) { self.date = date }
  var now: Date {
    get { lock.withLock { date } }
    set { lock.withLock { date = newValue } }
  }
}

nonisolated private final class DeviceTimeZone: @unchecked Sendable {
  private let lock = NSLock()
  private var zone: TimeZone
  init(_ zone: TimeZone) { self.zone = zone }
  var now: TimeZone {
    get { lock.withLock { zone } }
    set { lock.withLock { zone = newValue } }
  }
}

/// Whether iOS shows Salah or is about to.
nonisolated private final class Screen: @unchecked Sendable {
  private let lock = NSLock()
  private var isOn = false
  var showsSalah: Bool {
    get { lock.withLock { isOn } }
    set { lock.withLock { isOn = newValue } }
  }
}

/// The time an extension asks iOS for: a block runs until the work is done, and once more when
/// the time is up.
nonisolated private final class ExpiringActivities: @unchecked Sendable {
  private let lock = NSLock()
  private var blocks: [@Sendable (Bool) -> Void] = []
  private var returned = 0
  var asked: Int { lock.withLock { blocks.count } }
  var ended: Int { lock.withLock { returned } }

  func run(_ block: @escaping @Sendable (Bool) -> Void) {
    lock.withLock { blocks.append(block) }
    DispatchQueue.global().async {
      block(false)
      self.lock.withLock { self.returned += 1 }
    }
  }

  func expire() {
    for block in lock.withLock({ blocks }) { block(true) }
  }
}

nonisolated private final class SavedSettings: @unchecked Sendable {
  private let lock = NSLock()
  private var saved: IOSAlertRenewal.Saved

  init(_ preferences: IOSPreferences) {
    saved = IOSAlertRenewal.Saved(
      preferences: preferences, systemLanguage: Locale.preferredLanguages.first, clips: [])
  }

  var value: IOSAlertRenewal.Saved { lock.withLock { saved } }

  func update(_ change: (inout IOSAlertRenewal.Saved) -> Void) {
    lock.withLock { change(&saved) }
  }
}

/// The phone's saved settings as the app reads and writes them.
private final class PhonePreferences: IOSPreferencesRepository {
  private let saved: SavedSettings
  init(_ saved: SavedSettings) { self.saved = saved }
  func load() throws -> IOSPreferences? { saved.value.preferences }
  func save(_ preferences: IOSPreferences) throws { saved.update { $0.preferences = preferences } }
}

extension IOSLaunchConfiguration {
  fileprivate init(repository: any IOSPreferencesRepository, now: @escaping @Sendable () -> Date) {
    self.repository = repository
    self.now = now
    isTesting = false
  }
}

/// A notification center that keeps the nearest 64 requests, as iOS does, and delivers them as
/// time passes. What comes for a time that has passed waits for the same day of the next month.
nonisolated private final class PhoneNotificationCenter: IOSNotificationCenter,
  @unchecked Sendable
{
  /// Whether the widget extension makes the call, rather than Salah.
  @TaskLocal static var isExtension = false

  private let lock = NSRecursiveLock()
  private var requests: [String: UNNotificationRequest] = [:]
  /// When those arrive that were put after their time.
  private var postponed: [String: Date] = [:]
  private var arrived: [(identifier: String, date: Date)] = []
  private var visible: [String: UNNotificationContent] = [:]
  private let now: @Sendable () -> Date
  private var status: UNAuthorizationStatus = .authorized
  private var declared: Set<UNNotificationCategory> = []
  private var called = 0
  private var lastCall: Int?
  private var writes = 0
  private var places: [String] = []
  private var titles: [String] = []
  private var before: (@MainActor (Int) async -> Void)?
  private var after: (@MainActor (Int) async -> Void)?
  private var lowers = false
  private var limit: Int?
  private var keepsOlder = false
  private var unwanted: String?
  private var tooLate: [String] = []

  init(now: @escaping @Sendable () -> Date) { self.now = now }

  /// Holds and shows what another phone does.
  func take(over other: PhoneNotificationCenter) {
    let (requests, postponed, arrived, visible, declared) = other.lock.withLock {
      (other.requests, other.postponed, other.arrived, other.visible, other.declared)
    }
    lock.withLock {
      self.requests = requests
      self.postponed = postponed
      self.arrived = arrived
      self.visible = visible
      self.declared = declared
    }
  }

  /// Stores every alert as an ordinary one, whatever was asked.
  var lowersInterruptions: Bool {
    get { lock.withLock { lowers } }
    set { lock.withLock { lowers = newValue } }
  }
  /// Turns away new alerts once this many are pending.
  var refusesAfter: Int? {
    get { lock.withLock { limit } }
    set { lock.withLock { limit = newValue } }
  }

  /// Turns away alerts that would replace a pending one.
  var refusesReplacements: Bool {
    get { lock.withLock { keepsOlder } }
    set { lock.withLock { keepsOlder = newValue } }
  }

  /// Turns this notification away.
  var refuses: String? {
    get { lock.withLock { unwanted } }
    set { lock.withLock { unwanted = newValue } }
  }

  /// Called before and after each call to iOS with its number.
  var beforeCall: (@MainActor (Int) async -> Void)? {
    get { lock.withLock { before } }
    set { lock.withLock { before = newValue } }
  }
  var afterCall: (@MainActor (Int) async -> Void)? {
    get { lock.withLock { after } }
    set { lock.withLock { after = newValue } }
  }
  var calls: Int { lock.withLock { called } }
  /// The notices that were put for a time that had already passed.
  var lateNotices: [String] { lock.withLock { tooLate } }

  /// The calling process ends after this many more calls: the later ones never reach iOS. `nil`
  /// starts it again.
  func end(after calls: Int?) { lock.withLock { lastCall = calls.map { called + $0 } } }
  var authorization: UNAuthorizationStatus {
    get { lock.withLock { status } }
    set { lock.withLock { status = newValue } }
  }
  var pending: [String: UNNotificationRequest] { lock.withLock { requests } }
  var pendingIdentifiers: Set<String> { Set(pending.keys) }
  var lastCallDate: Date? { pending[IOSLastCall.identifier].map(Self.date(of:)) }
  /// The identifiers delivered so far, in order.
  var delivered: [String] { lock.withLock { arrived.map(\.identifier) } }
  /// How often pending requests were added or removed.
  var changes: Int { lock.withLock { writes } }
  /// The places named by the alerts added so far.
  var addedPlaces: [String] { lock.withLock { places } }
  /// The titles of the buttons declared so far.
  var declaredButtons: [String] { lock.withLock { titles } }
  func forgetChanges() {
    lock.withLock {
      writes = 0
      places = []
      titles = []
    }
  }
  /// What each pending alert says, and when. For the last notice also whose alerts it says are
  /// all there.
  var contents: [String: String] {
    pending.mapValues { request in
      let content = request.content
      let record = IOSAlertRecord(in: [request])
      return [
        Self.date(of: request).description, content.title, content.subtitle, content.body,
        record.map { record in
          let clock = record.clock.map(String.init) ?? "at the place"
          return (record.installed == nil ? "unfinished" : record.settings) + " " + clock
        } ?? "",
        buttons(of: content).map(\.title).joined(separator: ", "),
        content.sound.map { $0 == .default ? "system" : "clip" } ?? "silent",
      ].joined(separator: " | ")
    }
  }
  var categories: Set<UNNotificationCategory> { lock.withLock { declared } }
  func category(of content: UNNotificationContent) -> UNNotificationCategory? {
    categories.first { $0.identifier == content.categoryIdentifier }
  }
  func buttons(of content: UNNotificationContent) -> [UNNotificationAction] {
    category(of: content)?.actions ?? []
  }
  /// A notification that's still on the Lock Screen.
  func shown(_ identifier: String) -> UNNotificationContent? {
    lock.withLock { visible[identifier] }
  }

  /// When a notification that's still on the Lock Screen arrived.
  func deliveryDate(of identifier: String) -> Date? {
    lock.withLock {
      visible[identifier] == nil ? nil : arrived.last { $0.identifier == identifier }?.date
    }
  }

  func deliver(until now: Date) {
    lock.withLock {
      let due = requests.values.map { (request: $0, date: arrival(of: $0)) }
        .filter { $0.date <= now }
        .sorted { ($0.date, $0.request.identifier) < ($1.date, $1.request.identifier) }
      for (request, date) in due {
        arrive(request, at: date)
      }
    }
  }
  private func arrival(of request: UNNotificationRequest) -> Date {
    postponed[request.identifier] ?? Self.date(of: request)
  }
  private func arrive(_ request: UNNotificationRequest, at date: Date) {
    requests[request.identifier] = nil
    postponed[request.identifier] = nil
    arrived.append((request.identifier, date))
    visible[request.identifier] = request.content
  }

  static func date(of request: UNNotificationRequest) -> Date {
    (request.trigger as? UNCalendarNotificationTrigger)?.dateComponents.date ?? .distantFuture
  }

  var delegate: (any UNUserNotificationCenterDelegate)? {
    get { nil }
    set {}
  }
  /// One call to iOS, whose effect a process that has ended no longer has.
  private func call<T: Sendable>(_ effect: @Sendable () -> T, ended: T) async -> T {
    let (count, before) = lock.withLock { () -> (Int, (@MainActor (Int) async -> Void)?) in
      called += 1
      return (called, self.before)
    }
    await before?(count)
    let result = lock.withLock { count > lastCall ?? .max ? ended : effect() }
    await afterCall?(count)
    return result
  }

  func authorizationStatus() async -> UNAuthorizationStatus {
    await call({ self.authorization }, ended: authorization)
  }
  /// With notifications off, iOS says that nothing is pending.
  func pendingNotificationRequests() async throws -> [UNNotificationRequest] {
    await call({ self.authorization == .denied ? [] : Array(self.pending.values) }, ended: [])
  }
  func add(_ request: UNNotificationRequest) async throws {
    let isAllowed = await call({ self.store(request) }, ended: true)
    guard isAllowed else { throw UNError(.notificationsNotAllowed) }
  }
  private func store(_ request: UNNotificationRequest) -> Bool {
    lock.withLock {
      guard status != .denied, request.identifier != unwanted else { return false }
      let isNew = requests[request.identifier] == nil
      if !IOSLastCall.identifiers.contains(request.identifier),
        isNew ? requests.count >= limit ?? .max : keepsOlder
      {
        return false
      }
      writes += 1
      places.append(request.content.subtitle)
      if IOSLastCall.identifiers.contains(request.identifier), Self.date(of: request) <= now() {
        tooLate.append(request.identifier)
      }
      var request = request
      if lowers, let content = request.content.mutableCopy() as? UNMutableNotificationContent {
        content.interruptionLevel = .active
        request = UNNotificationRequest(
          identifier: request.identifier, content: content, trigger: request.trigger)
      }
      // Without a trigger, it arrives at once.
      guard request.trigger != nil else {
        arrive(request, at: now())
        return true
      }
      requests[request.identifier] = request
      postponed[request.identifier] = nil
      if Self.date(of: request) <= now() {
        let calendar = Calendar(identifier: .gregorian)
        let time = calendar.dateComponents(
          [.day, .hour, .minute, .second], from: Self.date(of: request))
        postponed[request.identifier] = calendar.nextDate(
          after: now(), matching: time, matchingPolicy: .nextTime)
      }
      if requests.count > 64,
        let farthest = requests.values.max(by: { arrival(of: $0) < arrival(of: $1) })
      {
        requests[farthest.identifier] = nil
        postponed[farthest.identifier] = nil
      }
      return true
    }
  }
  func removePendingNotificationRequests(withIdentifiers identifiers: [String]) async {
    await call(
      {
        self.lock.withLock {
          for identifier in identifiers where self.requests.removeValue(forKey: identifier) != nil {
            self.postponed[identifier] = nil
            self.writes += 1
          }
        }
      }, ended: ())
  }
  func deliveredNotificationRecords() async -> [DeliveredNotificationRecord] {
    lock.withLock {
      arrived.filter { visible[$0.identifier] != nil }
        .map { DeliveredNotificationRecord(identifier: $0.identifier, date: $0.date) }
    }
  }
  func removeDeliveredNotifications(withIdentifiers identifiers: [String]) async {
    await call(
      { self.lock.withLock { for identifier in identifiers { self.visible[identifier] = nil } } },
      ended: ())
  }
  func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { true }
  func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {
    lock.withLock {
      declared = categories
      titles += categories.flatMap(\.actions).map(\.title)
    }
  }
}

@MainActor private final class BackgroundTasks: IOSBackgroundTaskCenter {
  private(set) var requests: [BGTaskRequest] = []
  private var held: Set<String> = []
  func waiting() async -> Set<String> { held }
  func submit(_ request: BGTaskRequest) throws {
    requests.append(request)
    held.insert(request.identifier)
  }
  func finish(_ identifier: String) { held.remove(identifier) }
}
