import Foundation
import SalahAlerts
import SalahCore
import Testing
import UserNotifications

/// Salah's alert wiring on SalahAlerts: what `PrayerAlertCoordinator` plans, the requests
/// and content it installs, when it asks for permission, what it posts and plays when
/// alerts come due, and how it catches up after sleep or a clock change.
///
/// Every test drives the real coordinator through its seams: scratch preferences, a fake
/// notification center, a recording audio player and a manual clock. Times are the
/// fixture's (Makkah, Tue 2 June 2026): Fajr 04:11, Sunrise 05:38, Dhuhr 12:19, Asr 15:35,
/// Maghrib 19:00, Isha 20:30. Friday is 5 June (`dayOffset: 3`).
@Suite("PrayerAlertCoordinator")
struct PrayerAlertCoordinatorTests {
  init() { TestEnvironment.configure() }

  // MARK: - Harness

  /// One coordinator over its own preferences, fake center, audio player and clock.
  final class Harness {
    let scratch = ScratchDefaults()
    let preferences: Preferences
    let clock: ManualAlertClock
    let center: FakeNotificationCenter
    let audio = RecordingAudioPlayer()
    let looks: Looks
    let coordinator: PrayerAlertCoordinator

    /// Prayers missing from `settings` keep the app's defaults, or are switched off with
    /// `othersOff`. `prepare` runs before the coordinator exists.
    init(
      now: Date,
      settings: [PrayerKind: PrayerNotificationConfig] = [:],
      othersOff: Bool = false,
      language: AppLanguage = .english,
      status: UNAuthorizationStatus = .authorized,
      statusAfterRequest: UNAuthorizationStatus = .authorized,
      pending: [UNNotificationRequest] = [],
      timeSensitive: UNNotificationSetting = .enabled,
      rejectCalendarAdds: Bool = false,
      beforeDueDecision: (@Sendable () async -> Void)? = nil,
      prepare: (Preferences) -> Void = { _ in }
    ) {
      var resolved = settings
      if othersOff {
        for prayer in PrayerKind.allCases where resolved[prayer] == nil { resolved[prayer] = .off }
      }
      preferences = .scratch(scratch, settings: resolved)
      preferences.appLanguage = language
      // An app past its first launch's welcome, as every test but the welcome's assumes.
      preferences.onboardingCompleted = true
      prepare(preferences)
      clock = ManualAlertClock(now)
      looks = Looks(clock)
      center = FakeNotificationCenter(
        status: status, statusAfterRequest: statusAfterRequest, time: clock.instant,
        pending: pending, timeSensitive: timeSensitive, rejectCalendarAdds: rejectCalendarAdds)
      let instant = clock.instant
      let todayOpened = Counter()
      self.todayOpened = todayOpened
      coordinator = PrayerAlertCoordinator(
        preferences: preferences, center: center, audio: audio,
        openToday: { todayOpened.count += 1 }, clock: clock,
        schedulerNow: { instant.readByScheduler() }, beforeDueDecision: beforeDueDecision,
        pause: { [looks] in await looks.next($0) })
    }

    private let todayOpened: Counter
    /// How many times a tap opened Today.
    var todayOpenCount: Int { todayOpened.count }

    final class Counter {
      var count = 0
    }

    /// `update(schedule:)` as the app calls it, then waits for the installation and any
    /// delivery it started.
    @discardableResult
    func update(_ schedule: PrayerSchedule = Fixture.schedule()) async -> NotificationApplyReport? {
      coordinator.update(schedule: schedule)
      return await settle()
    }

    /// Waits for the latest installation and delivery; returns the installation's report.
    @discardableResult
    func settle() async -> NotificationApplyReport? {
      let report = await coordinator.installation?.value ?? nil
      await coordinator.delivery?.value
      return report
    }

    /// Fires the engine's armed wake-up, as its timer would, and waits for the delivery.
    func fire() async {
      clock.fire()
      await settle()
    }

    /// Moves the clock without firing the wake-up (a sleep or a clock change), then does
    /// what the app does on wake: `catchUp(schedule:)`.
    func wake(at date: Date) async {
      clock.now = date
      coordinator.catchUp(schedule: Fixture.schedule())
      await settle()
    }

    /// Changes every request right after the center has accepted it, as a macOS would that
    /// keeps less of a request than the one that was measured.
    func macOSChanges(_ change: @escaping @Sendable (UNMutableNotificationContent) -> Void) {
      center.afterCalendarAdd = { [unowned center] added in
        center.changePending(added, change)
      }
    }

    /// The request identifiers pending in the fake center.
    var pendingIdentifiers: [String] { center.pending.map(\.identifier) }
    /// The identifiers of the requests added since the calls were last forgotten.
    var addedIdentifiers: [String] {
      center.calls.compactMap { if case .add(let identifier) = $0 { identifier } else { nil } }
    }
    var removedPendingIdentifiers: Set<String> {
      Set(
        center.calls.flatMap { call -> [String] in
          if case .removePending(let identifiers) = call { return identifiers }
          return []
        })
    }
  }

  /// The pauses between two looks at where macOS has an alert, while Salah leaves an overdue one
  /// to it. Tests don't wait there: they say what happens.
  final class Looks {
    private let clock: ManualAlertClock
    private(set) var count = 0
    /// How many times longer than asked for a pause takes.
    var stretch = 1.0
    private var steps: [Int: () async -> Void] = [:]

    init(_ clock: ManualAlertClock) {
      self.clock = clock
    }

    /// What happens in the pause with this number, the first one being 1.
    func during(_ pause: Int, _ step: @escaping () async -> Void) {
      steps[pause] = step
    }

    /// A pause: the clock moves on by its length, and then the step for it happens. Returns how
    /// long the Mac was awake. A step that moves the clock further stands for a sleep.
    func next(_ length: Duration) async -> Duration {
      count += 1
      let awake = length * stretch
      clock.now = clock.now.addingTimeInterval(awake / .seconds(1))
      await steps[count]?()
      return awake
    }
  }

  /// Waits until another task has brought something about, for five seconds at most. The pauses
  /// between Salah's looks take no real time here, but that does.
  static func wait(until condition: () -> Bool) async {
    for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
  }

  /// How many pauses Salah makes in this time.
  nonisolated static func pauses(in time: Duration) -> Int {
    Int(time / PrayerAlertCoordinator.deliveryLookInterval)
  }
  /// How many it makes before it withdraws an overdue alert that macOS still has scheduled.
  nonisolated static let pausesToWithdrawal = pauses(in: PrayerAlertCoordinator.withdrawalLimit)
  /// How many it makes before it posts an overdue alert that macOS hasn't delivered.
  nonisolated static let pausesToPosting = pauses(in: PrayerAlertCoordinator.deliveryLimit)
  /// The longest that macOS 27.3 was measured to take for an alert it had begun with. It gives up
  /// on Apple Intelligence's answer after ten seconds.
  nonisolated static let longestMeasuredDelivery = pauses(in: .seconds(11))

  /// The request identifier of a fixture alert.
  static func identifier(_ prayer: PrayerKind, _ kind: AlertKind, dayOffset: Int = 0) -> String {
    NotificationIdentity(
      namespace: "prayers", scheduleDay: Fixture.civilDay(offset: dayOffset), prayer: prayer,
      kind: kind
    ).requestIdentifier(prefix: "com.omarkhaled.salah.")
  }

  /// The instant a request's calendar trigger names.
  static func fireDate(of request: UNNotificationRequest) -> Date? {
    (request.trigger as? UNCalendarNotificationTrigger)?.dateComponents.date
  }

  /// A request another app or feature left pending.
  static func foreignRequest(_ identifier: String) -> UNNotificationRequest {
    UNNotificationRequest(
      identifier: identifier, content: UNMutableNotificationContent(),
      trigger: UNTimeIntervalNotificationTrigger(timeInterval: 3_600, repeats: false))
  }

  /// Whether two instants agree to a millisecond, past floating-point noise.
  static func isNear(_ date: Date, _ other: Date) -> Bool {
    abs(date.timeIntervalSince(other)) < 0.001
  }

  /// Text without its bidi isolates (U+2068, U+2069).
  static func withoutIsolates(_ text: String) -> String {
    text.replacing("\u{2068}", with: "").replacing("\u{2069}", with: "")
  }

  /// Text as Figma writes it: without bidi isolates, and with the clock's narrow
  /// no-break space (U+202F) as a plain space.
  static func plain(_ text: String) -> String {
    withoutIsolates(text).replacing("\u{202F}", with: " ").replacing("\u{00A0}", with: " ")
  }

  static let asr = Fixture.event(.asr)
  static let maghrib = Fixture.event(.maghrib)
  static let adhan = BuiltInAdhanSound.adhan.bundledURL
  static let adhan2 = BuiltInAdhanSound.adhan2.bundledURL

  // MARK: - Planning and requests

  /// At 13:00 with Maghrib's reminders on, the coordinator installs exactly the default
  /// budget's 60 requests: every alert of the next two days (both days' Maghrib reminders
  /// among them), then later at-time alerts. Each has its stable identifier, Salah's
  /// thread and a non-repeating Gregorian UTC calendar trigger at its fire instant, and
  /// the read-back confirms them all.
  ///
  /// Regression: the scheduler used the wall clock while the plan used the injected one,
  /// so at the fixture's instant (in the wall clock's past) it added nothing.
  @Test func installsTheBudgetedPlanUnderStableIdentifiers() async throws {
    let now = Fixture.date(13, 0)
    let harness = Harness(now: now, settings: [.maghrib: .alert(before: 10, after: 5)])
    let report = try #require(await harness.update())
    let schedule = try #require(harness.coordinator.alertSchedule)
    let alerts = Dictionary(
      uniqueKeysWithValues: schedule.alerts.map {
        ($0.id.requestIdentifier(prefix: PrayerAlertCoordinator.identifierPrefix), $0)
      })

    let pending = harness.center.pending
    #expect(pending.count == 60)
    let utc = TimeZone(identifier: "UTC")
    for request in pending {
      let alert = try #require(alerts[request.identifier])
      #expect(
        NotificationIdentity(
          requestIdentifier: request.identifier, prefix: "com.omarkhaled.salah.")
          == alert.id)
      #expect(alert.id.namespace == "prayers")
      #expect(request.content.threadIdentifier == "salah-prayers-\(alert.id.scheduleDay)")
      #expect(request.content.categoryIdentifier == "salah-prayer")
      let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)
      #expect(!trigger.repeats)
      #expect(trigger.dateComponents.calendar?.identifier == .gregorian)
      #expect(trigger.dateComponents.timeZone == utc)
      #expect(trigger.dateComponents.date == alert.fireDate)
      #expect(alert.fireDate > now)
    }
    #expect(
      pending.contains {
        $0.identifier == "com.omarkhaled.salah.prayers/2026-06-02/asr/atTime"
      })
    let identifiers = Set(pending.map(\.identifier))
    for day in 0...1 {
      #expect(identifiers.contains(Self.identifier(.maghrib, .before, dayOffset: day)))
      #expect(identifiers.contains(Self.identifier(.maghrib, .after, dayOffset: day)))
    }
    // The third day's reminders fall after the near-term window: the engine keeps them.
    #expect(!identifiers.contains(Self.identifier(.maghrib, .before, dayOffset: 2)))
    #expect(alerts[Self.identifier(.maghrib, .before, dayOffset: 2)] != nil)
    #expect(!pending.contains { $0.identifier.contains("/sunrise/") })

    #expect(
      Set(report.confirmed.map(\.notification))
        == Set(pending.compactMap { alerts[$0.identifier]?.id }))
    #expect(report.failures.isEmpty)
    #expect(!report.superseded)
    let covered = try #require(report.confirmedCoveredUntil)
    #expect(covered > now)
  }

  /// Quit Salah turns everything off: Salah's pending alerts go, another app's request
  /// stays, and nothing is planned, posted or played afterwards, even when an alert comes due.
  @Test func withdrawingForQuitRemovesThePendingAlertsAndPlansNoMore() async throws {
    let foreign = Self.foreignRequest("com.example.other")
    let harness = Harness(now: Fixture.date(13, 0), pending: [foreign])
    await harness.update()
    #expect(harness.pendingIdentifiers.count > 1)
    let armed = try #require(harness.clock.armed)

    await harness.coordinator.withdraw()
    #expect(harness.pendingIdentifiers == [foreign.identifier])

    harness.center.forgetCalls()
    await harness.update()
    harness.clock.now = armed
    harness.clock.fireLate()
    await harness.settle()
    #expect(harness.pendingIdentifiers == [foreign.identifier])
    #expect(harness.center.calls.isEmpty, "Nothing reaches the center after Quit Salah")
    #expect(harness.audio.plays.isEmpty)
  }

  /// The English content, as Figma's notification stack shows it: the prayer's name as the
  /// title; the place as the subtitle; the at-time body with Salah's clock text; the
  /// reminders' bodies with their minutes and, before the prayer, its time; Salah's
  /// interruption levels (only the prayer time is time-sensitive) and `userInfo`; the
  /// prayer day's thread and Salah's category; and a notification sound
  /// only for the system sound.
  @Test func buildsSalahsContentInEnglish() async throws {
    let harness = Harness(
      now: Fixture.date(13, 0),
      settings: [
        .dhuhr: .alert(sound: .system),
        .maghrib: .alert(before: 10, beforeSound: .system, after: 5, afterSound: .system),
        .isha: .alert(sound: .none),
      ])
    await harness.update()
    let center = harness.center
    let text = SalahText(locale: Locale(identifier: "en"), timeZone: Fixture.timeZone)

    let atTime = try #require(center.pendingRequest(Self.identifier(.asr, .atTime))).content
    #expect(atTime.title == "Asr")
    #expect(atTime.subtitle == "Makkah")
    #expect(Self.plain(atTime.body) == "It’s time for Asr (3:35 PM).")
    #expect(
      atTime.body == "It’s time for Asr (\(text.timeFormatter().string(from: Self.asr.time))).")
    #expect(atTime.threadIdentifier == "salah-prayers-2026-06-02")
    #expect(atTime.categoryIdentifier == "salah-prayer")
    #expect(atTime.interruptionLevel == .timeSensitive)
    #expect(atTime.userInfo["prayer"] as? String == "asr")
    #expect(atTime.userInfo["kind"] as? String == "prayerTime")
    #expect(atTime.userInfo["offsetMinutes"] as? Int == 0)
    // Asr's built-in adhan is played by the app, not by the notification.
    #expect(atTime.sound == nil)

    let before = try #require(center.pendingRequest(Self.identifier(.maghrib, .before))).content
    #expect(before.title == "Maghrib")
    #expect(before.subtitle == "Makkah")
    #expect(Self.plain(before.body) == "Maghrib in 10 minutes, at 7:00 PM.")
    #expect(before.interruptionLevel == .active)
    #expect(before.threadIdentifier == "salah-prayers-2026-06-02")
    #expect(before.categoryIdentifier == "salah-prayer")
    #expect(before.userInfo["kind"] as? String == "preReminder")
    #expect(before.userInfo["offsetMinutes"] as? Int == 10)
    #expect(before.sound == .default)

    let after = try #require(center.pendingRequest(Self.identifier(.maghrib, .after))).content
    #expect(after.title == "Maghrib")
    #expect(after.subtitle == "Makkah")
    #expect(after.body == "Maghrib began 5 minutes ago.")
    #expect(after.threadIdentifier == "salah-prayers-2026-06-02")
    #expect(after.categoryIdentifier == "salah-prayer")
    #expect(after.interruptionLevel == .active)
    #expect(after.userInfo["prayer"] as? String == "maghrib")
    #expect(after.userInfo["kind"] as? String == "postReminder")
    #expect(after.userInfo["offsetMinutes"] as? Int == 5)
    #expect(after.sound == .default)

    let system = try #require(center.pendingRequest(Self.identifier(.dhuhr, .atTime, dayOffset: 1)))
    #expect(system.content.sound == .default)
    #expect(system.content.threadIdentifier == "salah-prayers-2026-06-03")
    let silent = try #require(center.pendingRequest(Self.identifier(.isha, .atTime)))
    #expect(silent.content.sound == nil)
  }

  /// The content follows the app's language: Arabic, with its own digits and plural
  /// forms, as Figma's Arabic stack shows it, and French. Foundation's formatting in a
  /// right-to-left locale isolates each argument, so the Arabic bodies are compared
  /// without their isolates, and the isolation is checked on its own.
  @Test func buildsTheContentInTheAppsLanguage() async throws {
    let settings: [PrayerKind: PrayerNotificationConfig] = [
      .maghrib: .alert(before: 10, after: 5), .isha: .alert(before: 1, after: 2),
      .asr: .alert(before: 11),
    ]
    let arabic = Harness(now: Fixture.date(13, 0), settings: settings, language: .arabic)
    await arabic.update()
    func arabicBody(_ prayer: PrayerKind, _ kind: AlertKind) throws -> String {
      let request = try #require(arabic.center.pendingRequest(Self.identifier(prayer, kind)))
      return Self.plain(request.content.body)
    }
    let arabicAsr = try #require(arabic.center.pendingRequest(Self.identifier(.asr, .atTime)))
    #expect(arabicAsr.content.title == "العصر")
    // The default place is named in the app's language.
    #expect(arabicAsr.content.subtitle == "مكة المكرمة")
    #expect(try arabicBody(.asr, .atTime) == "حان وقت العصر (٣:٣٥ م).")
    #expect(arabicAsr.content.body.contains("\u{2068}العصر\u{2069}"))
    #expect(arabicAsr.content.threadIdentifier == "salah-prayers-2026-06-02")
    #expect(try arabicBody(.maghrib, .atTime) == "حان وقت المغرب (٧:٠٠ م).")
    let arabicBefore = try #require(
      arabic.center.pendingRequest(Self.identifier(.maghrib, .before)))
    #expect(arabicBefore.content.title == "المغرب")
    #expect(try arabicBody(.maghrib, .before) == "المغرب بعد ١٠ دقائق، الساعة ٧:٠٠ م.")
    #expect(try arabicBody(.maghrib, .after) == "دخل وقت المغرب منذ ٥ دقائق.")
    // Arabic's other plural forms: one, two and many.
    #expect(try arabicBody(.isha, .before) == "العشاء بعد دقيقة، الساعة ٨:٣٠ م.")
    #expect(try arabicBody(.isha, .after) == "دخل وقت العشاء منذ دقيقتين.")
    #expect(try arabicBody(.asr, .before) == "العصر بعد ١١ دقيقة، الساعة ٣:٣٥ م.")

    let english = Harness(now: Fixture.date(13, 0), settings: settings)
    await english.update()
    let englishOne = try #require(english.center.pendingRequest(Self.identifier(.isha, .before)))
    #expect(Self.plain(englishOne.content.body) == "Isha in 1 minute, at 8:30 PM.")
    let englishTwo = try #require(english.center.pendingRequest(Self.identifier(.isha, .after)))
    #expect(englishTwo.content.body == "Isha began 2 minutes ago.")

    let french = Harness(now: Fixture.date(13, 0), settings: settings, language: .french)
    await french.update()
    let frenchText = SalahText(locale: Locale(identifier: "fr"), timeZone: Fixture.timeZone)
    let frenchAsr = try #require(french.center.pendingRequest(Self.identifier(.asr, .atTime)))
    #expect(
      frenchAsr.content.body
        == "C’est l’heure : Asr (\(frenchText.timeFormatter().string(from: Self.asr.time))).")
    let frenchBefore = try #require(
      french.center.pendingRequest(Self.identifier(.maghrib, .before)))
    #expect(
      frenchBefore.content.body
        == "Maghrib dans 10 minutes, à \(frenchText.timeFormatter().string(from: Self.maghrib.time))."
    )
    let frenchOne = try #require(french.center.pendingRequest(Self.identifier(.isha, .before)))
    #expect(frenchOne.content.body.hasPrefix("Isha dans 1 minute, à "))
  }

  // MARK: - Threads, category and convergence

  /// Each prayer day has its own thread, named by the day the prayer belongs to in the
  /// location's time zone. Around midnight a prayer's alerts stay together: an Isha after
  /// midnight and its reminders join the day the Isha belongs to, and a Fajr reminder
  /// before midnight joins Fajr's day.
  @Test func eachPrayerDaysAlertsShareOneThreadAcrossMidnight() throws {
    let scratch = ScratchDefaults()
    let content = PrayerAlertContent(preferences: .scratch(scratch, settings: [:]))
    let tuesday = Fixture.civilDay()
    let wednesday = Fixture.civilDay(offset: 1)
    func alert(
      _ prayer: PrayerKind, _ kind: AlertKind, day: CivilDay, at time: Date, offset: Int = 0
    ) -> PlannedAlert {
      let event = PrayerEvent(scheduleDay: day, kind: prayer, time: time)
      return PlannedAlert(
        id: NotificationIdentity(
          namespace: "prayers", scheduleDay: day, prayer: prayer, kind: kind),
        event: event, fireDate: time.adding(minutes: Double(offset)), sound: .none)
    }
    // Tuesday's Isha at 00:15 on Wednesday, with reminders at 00:05 and 00:20.
    let isha = Fixture.date(0, 15, dayOffset: 1)
    for (kind, offset) in [(AlertKind.before, -10), (.atTime, 0), (.after, 5)] {
      let made = content.make(alert(.isha, kind, day: tuesday, at: isha, offset: offset))
      #expect(made.threadIdentifier == "salah-prayers-2026-06-02", "\(kind)")
    }
    // Wednesday's Fajr at 00:05, with its reminder at 23:50 on Tuesday.
    let fajr = Fixture.date(0, 5, dayOffset: 1)
    let reminder = content.make(alert(.fajr, .before, day: wednesday, at: fajr, offset: -15))
    #expect(reminder.threadIdentifier == "salah-prayers-2026-06-03")
    let adhan = content.make(alert(.fajr, .atTime, day: wednesday, at: fajr))
    #expect(adhan.threadIdentifier == "salah-prayers-2026-06-03")
  }

  /// The thread follows the location's day, not the Mac's: in New York, Tuesday's Isha
  /// falls on Wednesday in Riyadh, the tests' process time zone, and still joins
  /// Tuesday's thread. The subtitle names the place.
  @Test func theThreadFollowsTheLocationsDayNotTheMacs() async throws {
    let harness = Harness(
      now: Fixture.date(16, 0), settings: [.isha: .alert(before: 10)], othersOff: true,
      prepare: {
        $0.updateLocation(
          latitude: 40.7128, longitude: -74.0060, city: "New York", state: "NY",
          country: "US", countryName: "United States", timeZone: "America/New_York")
      })
    await harness.update(harness.preferences.mirroredSettings.schedule)
    let identifier = NotificationIdentity(
      namespace: "prayers", scheduleDay: Fixture.civilDay(), prayer: .isha, kind: .atTime
    ).requestIdentifier(prefix: PrayerAlertCoordinator.identifierPrefix)
    let request = try #require(harness.center.pendingRequest(identifier))
    let fireDate = try #require(Self.fireDate(of: request))
    #expect(CivilDay(containing: fireDate, in: Fixture.timeZone) == Fixture.civilDay(offset: 1))
    #expect(request.content.threadIdentifier == "salah-prayers-2026-06-02")
    #expect(request.content.subtitle == "New York")
    let before = try #require(
      harness.center.pendingRequest(
        identifier.replacing("/isha/atTime", with: "/isha/before")))
    #expect(before.content.threadIdentifier == "salah-prayers-2026-06-02")
  }

  /// Salah registers its one category on the center it holds: no actions, and the
  /// prayer's name stays visible when previews are hidden.
  @Test func registersSalahsCategory() throws {
    let harness = Harness(now: Fixture.date(13, 0))
    let category = try #require(harness.center.categories.first)
    #expect(harness.center.categories.count == 1)
    #expect(category.identifier == PrayerAlertCoordinator.categoryIdentifier)
    #expect(category.actions.isEmpty)
    #expect(category.intentIdentifiers.isEmpty)
    #expect(category.options == .hiddenPreviewsShowTitle)
  }

  /// Replanning unchanged settings, as every wake, tick and setting change does, leaves
  /// the requests alone: the per-day thread, the place and the category are the same
  /// each time, so nothing is removed or added again.
  @Test func replanningUnchangedSettingsChurnsNothing() async {
    let settings: [PrayerKind: PrayerNotificationConfig] = [
      .maghrib: .alert(before: 10, after: 5), .isha: .alert(before: 15),
    ]
    let harness = Harness(now: Fixture.date(13, 0), settings: settings)
    await harness.update()
    let installed = harness.pendingIdentifiers
    #expect(installed.count == 60)
    harness.center.forgetCalls()
    harness.clock.now = Fixture.date(13, 5)

    await harness.update()

    #expect(!harness.center.calls.contains { if case .add = $0 { true } else { false } })
    #expect(harness.removedPendingIdentifiers.isEmpty)
    #expect(harness.pendingIdentifiers == installed)
  }

  /// A Mac upgrading from a Salah that wrote the old content (one shared thread, no
  /// subtitle or category, the old wording, a time-sensitive before-reminder) converges
  /// in one replan: each request is replaced once, in place, and the next replan adds
  /// nothing.
  @Test func requestsFromAnEarlierVersionConvergeInOneReplan() async throws {
    let settings: [PrayerKind: PrayerNotificationConfig] = [.maghrib: .alert(before: 10, after: 5)]
    let current = Harness(now: Fixture.date(13, 0), settings: settings)
    await current.update()
    let fresh = current.center.pending
    let legacy = fresh.map { request -> UNNotificationRequest in
      let content = UNMutableNotificationContent()
      content.title = request.content.title
      content.body = "Pre-reminder for \(request.content.title) (10 min before)."
      content.threadIdentifier = "salah-prayers"
      content.userInfo = request.content.userInfo
      content.sound = request.content.sound
      content.interruptionLevel = .timeSensitive
      content.relevanceScore = request.content.relevanceScore
      return UNNotificationRequest(
        identifier: request.identifier, content: content, trigger: request.trigger)
    }

    let upgraded = Harness(now: Fixture.date(13, 0), settings: settings, pending: legacy)
    await upgraded.update()
    let adds = upgraded.center.calls.compactMap { call -> String? in
      if case .add(let identifier) = call { return identifier }
      return nil
    }
    #expect(adds.sorted() == fresh.map(\.identifier).sorted())
    #expect(upgraded.removedPendingIdentifiers.isEmpty)
    #expect(Set(upgraded.pendingIdentifiers) == Set(fresh.map(\.identifier)))
    for request in upgraded.center.pending {
      let expected = try #require(fresh.first { $0.identifier == request.identifier })
      #expect(request.content.threadIdentifier == expected.content.threadIdentifier)
      let identity = try #require(
        NotificationIdentity(
          requestIdentifier: request.identifier, prefix: PrayerAlertCoordinator.identifierPrefix))
      #expect(request.content.threadIdentifier == "salah-prayers-\(identity.scheduleDay)")
      #expect(request.content.subtitle == "Makkah")
      #expect(request.content.categoryIdentifier == "salah-prayer")
      #expect(request.content.body == expected.content.body)
      #expect(request.content.interruptionLevel == expected.content.interruptionLevel)
    }

    upgraded.center.forgetCalls()
    await upgraded.update()
    #expect(!upgraded.center.calls.contains { if case .add = $0 { true } else { false } })
    #expect(upgraded.removedPendingIdentifiers.isEmpty)
  }

  // MARK: - Silent mode

  /// Silent mode keeps every alert, drops every sound from the plan and the requests, and
  /// plays nothing when an alert comes due; the same settings without it do play.
  @Test func silentModeKeepsTheAlertsAndDropsTheirSounds() async throws {
    let settings: [PrayerKind: PrayerNotificationConfig] = [
      .asr: .alert(sound: .adhan2),
      .maghrib: .alert(before: 10, beforeSound: .system, after: 5, afterSound: .adhan2),
    ]
    let silent = Harness(
      now: Fixture.date(15, 0), settings: settings, prepare: { $0.silentMode = true })
    let loud = Harness(now: Fixture.date(15, 0), settings: settings)
    await silent.update()
    await loud.update()

    let silentAlerts = try #require(silent.coordinator.alertSchedule).alerts
    let loudAlerts = try #require(loud.coordinator.alertSchedule).alerts
    #expect(!silentAlerts.isEmpty)
    #expect(silentAlerts.map(\.occurrenceID) == loudAlerts.map(\.occurrenceID))
    #expect(silentAlerts.allSatisfy { $0.sound == AlertSound.none })
    #expect(silent.pendingIdentifiers == loud.pendingIdentifiers)
    #expect(silent.center.pending.allSatisfy { $0.content.sound == nil })
    #expect(loud.center.pending.contains { $0.content.sound == .default })

    // An on-time refresh leaves an accepted request to the system, including its silence.
    let identifier = Self.identifier(.asr, .atTime)
    for harness in [silent, loud] {
      harness.clock.now = Self.asr.time.adding(seconds: 0.3)
      await harness.update()
      #expect(!harness.removedPendingIdentifiers.contains(identifier))
      #expect(harness.pendingIdentifiers.contains(identifier))
    }
    #expect(silent.audio.plays.isEmpty)
    #expect(silent.center.posted.isEmpty)
    #expect(loud.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  // MARK: - Jumu'ah

  /// With the Jumu'ah override on, Fridays' Dhuhr takes the Jumu'ah settings (a 20-minute
  /// before-reminder) and the Jumu'ah name; other days' Dhuhr keeps its own settings. The
  /// Friday reminder, past the near-term window, is posted when it comes due.
  @Test func fridaysDhuhrTakesTheJumuahSettingsWhileTheOverrideIsOn() async throws {
    let friday = Fixture.event(.dhuhr, dayOffset: 3)
    #expect(friday.observance == .jumuah)
    #expect(Fixture.event(.dhuhr, dayOffset: 2).observance == .ordinary)

    let harness = Harness(
      now: Fixture.date(13, 0),
      prepare: {
        $0.jumuahOverrideEnabled = true
        $0.setJumuahConfig(.alert(before: 20))
      })
    await harness.update()
    let schedule = try #require(harness.coordinator.alertSchedule)
    let reminders = schedule.alerts.filter { $0.id.prayer == .dhuhr && $0.kind == .before }
    // Fridays only: this one and the next, inside the two-week horizon.
    #expect(reminders.map(\.id.scheduleDay) == [3, 10].map { Fixture.civilDay(offset: $0) })
    #expect(reminders.first?.fireDate == friday.time.adding(minutes: -20))

    let fridayAdhan = try #require(
      harness.center.pendingRequest(Self.identifier(.dhuhr, .atTime, dayOffset: 3)))
    #expect(fridayAdhan.content.title == "Jumu’ah")
    let thursday = try #require(
      harness.center.pendingRequest(Self.identifier(.dhuhr, .atTime, dayOffset: 2)))
    #expect(thursday.content.title == "Dhuhr")

    harness.clock.now = friday.time.adding(minutes: -20, seconds: 1)
    harness.coordinator.resync()
    await harness.settle()
    let posted = try #require(harness.center.posted.first)
    #expect(posted.identifier == Self.identifier(.dhuhr, .before, dayOffset: 3))
    #expect(posted.content.title == "Jumu’ah")
    #expect(Self.plain(posted.content.body) == "Jumu’ah in 20 minutes, at 12:19 PM.")
    #expect(posted.content.threadIdentifier == "salah-prayers-2026-06-05")
  }

  /// With the override off, Friday's Dhuhr uses Dhuhr's own settings, even with Jumu'ah
  /// settings stored.
  @Test func fridaysDhuhrUsesDhuhrsSettingsWhileTheOverrideIsOff() async throws {
    let harness = Harness(
      now: Fixture.date(13, 0), settings: [.dhuhr: .alert(after: 5)],
      prepare: { $0.setJumuahConfig(.alert(before: 20)) })
    await harness.update()
    let schedule = try #require(harness.coordinator.alertSchedule)
    let dhuhr = schedule.alerts.filter { $0.id.prayer == .dhuhr }
    #expect(!dhuhr.contains { $0.kind == .before })
    let fridayKinds = dhuhr.filter { $0.id.scheduleDay == Fixture.civilDay(offset: 3) }.map(\.kind)
    #expect(fridayKinds == [.atTime, .after])
  }

  // MARK: - Authorization

  /// Undetermined permission with alerts to schedule: the coordinator asks once, even for
  /// two updates in a row, and then adds the requests.
  @Test func asksForPermissionOnceBeforeScheduling() async throws {
    let harness = Harness(now: Fixture.date(13, 0), status: .notDetermined)
    harness.coordinator.update(schedule: Fixture.schedule())
    harness.coordinator.update(schedule: Fixture.schedule())
    await harness.settle()

    let calls = harness.center.calls
    #expect(calls.filter { $0 == .requestAuthorization }.count == 1)
    let request = try #require(calls.firstIndex(of: .requestAuthorization))
    let firstAdd = try #require(
      calls.firstIndex {
        if case .add = $0 { return true }
        return false
      })
    #expect(request < firstAdd)
    #expect(!harness.center.pending.isEmpty)
  }

  /// A user who declines gets no requests.
  @Test func addsNothingWhenThePermissionIsDeclined() async {
    let harness = Harness(
      now: Fixture.date(13, 0), status: .notDetermined, statusAfterRequest: .denied)
    await harness.update()
    #expect(harness.center.calls.filter { $0 == .requestAuthorization }.count == 1)
    #expect(harness.center.pending.isEmpty)
  }

  /// Before the first launch's welcome is over the coordinator never asks: the welcome
  /// asks on its own page.
  @Test func neverAsksBeforeTheWelcomeIsOver() async {
    let harness = Harness(
      now: Fixture.date(13, 0), status: .notDetermined, prepare: { $0.onboardingCompleted = false })
    await harness.update()
    #expect(!harness.center.calls.contains(.requestAuthorization))
  }

  /// After the welcome's Not Now the coordinator doesn't ask either; the Notifications
  /// pane asks when it's opened.
  @Test func neverAsksAfterTheWelcomesNotNow() async {
    let harness = Harness(
      now: Fixture.date(13, 0), status: .notDetermined,
      prepare: { $0.notificationPromptDeferred = true })
    await harness.update()
    #expect(!harness.center.calls.contains(.requestAuthorization))
  }

  /// With every alert off there is nothing to schedule, so the coordinator never asks.
  @Test func neverAsksWhenEveryAlertIsOff() async {
    let harness = Harness(now: Fixture.date(13, 0), othersOff: true, status: .notDetermined)
    await harness.update()
    #expect(!harness.center.calls.contains(.requestAuthorization))
    #expect(harness.center.pending.isEmpty)
    #expect(harness.coordinator.alertSchedule?.alerts.isEmpty == true)
  }

  /// Denied permission: no adds, no prompt, and Salah's own pending requests are removed;
  /// other apps' and other namespaces' requests stay.
  @Test func deniedPermissionRemovesOnlySalahsPendingRequests() async {
    let owned = Self.identifier(.isha, .atTime, dayOffset: 1)
    let foreign = [
      "com.example.other.reminder", "com.omarkhaled.salah.other/2026-06-02/asr/atTime",
    ]
    let harness = Harness(
      now: Fixture.date(13, 0), status: .denied,
      pending: ([owned] + foreign).map(Self.foreignRequest))
    await harness.update()

    #expect(harness.pendingIdentifiers == foreign)
    #expect(!harness.center.calls.contains(.requestAuthorization))
    #expect(
      !harness.center.calls.contains { if case .add = $0 { return true } else { return false } })
    #expect(harness.center.calls.contains(.removePending([owned])))
  }

  /// Authorized: an obsolete Salah request is replaced, other apps' requests are never
  /// removed.
  @Test func replanningNeverRemovesOtherAppsRequests() async {
    let obsolete = "com.omarkhaled.salah.prayers/2026-05-30/isha/atTime"
    let foreign = [
      "com.example.other.reminder", "com.omarkhaled.salah.other/2026-06-02/asr/atTime",
    ]
    let harness = Harness(
      now: Fixture.date(13, 0), pending: ([obsolete] + foreign).map(Self.foreignRequest))
    await harness.update()

    let identifiers = harness.pendingIdentifiers
    #expect(!identifiers.contains(obsolete))
    #expect(Array(identifiers.prefix(2)) == foreign)
    #expect(identifiers.contains(Self.identifier(.asr, .atTime)))
    let removed = harness.center.calls.compactMap { call -> [String]? in
      if case .removePending(let identifiers) = call { return identifiers }
      return nil
    }
    #expect(removed == [[obsolete]])
  }

  // MARK: - Due alerts

  /// A reminder already due when planning starts isn't handed to the system: the app
  /// posts it, then leaves the future adhan to its native request. Each plays its own sound.
  @Test func postsWhatTheSystemWontDeliverAndPlaysTheAlertsSound() async throws {
    let harness = Harness(
      now: Self.asr.time.adding(minutes: -10, seconds: 0.15),
      settings: [.asr: .alert(sound: .adhan2, before: 10, beforeSound: .adhan)])
    await harness.update()
    let beforeID = Self.identifier(.asr, .before)
    let atTimeID = Self.identifier(.asr, .atTime)
    #expect(!harness.pendingIdentifiers.contains(beforeID))

    #expect(Self.isNear(harness.clock.now, Self.asr.time.adding(minutes: -10, seconds: 0.15)))
    let posted = try #require(harness.center.posted.first)
    #expect(harness.center.posted.count == 1)
    #expect(posted.identifier == beforeID)
    #expect(posted.trigger == nil)
    #expect(posted.content.threadIdentifier == "salah-prayers-2026-06-02")
    #expect(posted.content.categoryIdentifier == "salah-prayer")
    #expect(posted.content.title == "Asr")
    #expect(posted.content.subtitle == "Makkah")
    #expect(Self.plain(posted.content.body) == "Asr in 10 minutes, at 3:35 PM.")

    let reminder = try #require(harness.audio.plays.first)
    #expect(reminder.request.resource.url == Self.adhan)
    #expect(reminder.request.volume == 0.5)
    #expect(
      reminder.request.context
        == AudioPlaybackContext(
          source: .prayerAlert, slot: .preReminder, event: Self.asr, prayerAlertOffsetMinutes: 10))
    #expect(reminder.followUp == nil)

    await harness.fire()
    #expect(Self.isNear(harness.clock.now, Self.asr.time.adding(seconds: 0.15)))
    // The at-time request is still pending: the system delivers it, not the coordinator.
    #expect(harness.center.posted.map(\.identifier) == [beforeID])
    #expect(harness.pendingIdentifiers.contains(atTimeID))
    #expect(harness.audio.plays.count == 2)
    let adhan = try #require(harness.audio.plays.last)
    #expect(adhan.request.resource.url == Self.adhan2)
    #expect(
      adhan.request.context
        == AudioPlaybackContext(source: .prayerAlert, slot: .alert, event: Self.asr))
    let dua = try #require(adhan.followUp)
    #expect(dua.resource == .speech(text: AudioPlaybackController.duaText, language: "ar-SA"))
    #expect(dua.context == AudioPlaybackContext(source: .dua, slot: .alert, event: Self.asr))
  }

  /// An alert that comes due as a fresh plan lands, inside the engine's early leeway, is
  /// installed and not posted as well: the posting waits for the installation, which
  /// leaves the request pending.
  ///
  /// Regression: the posting ran first, found nothing pending and posted the alert, then
  /// the installation added its request too, so the banner showed twice.
  @Test func anAlertDueAsThePlanLandsIsNotPostedTwice() async throws {
    let harness = Harness(
      now: Self.asr.time.addingTimeInterval(-1), settings: [.asr: .alert(sound: .adhan2)],
      othersOff: true)
    await harness.update()
    #expect(harness.pendingIdentifiers.contains(Self.identifier(.asr, .atTime)))
    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// The system can consume a request before its delivered-notifications query sees it.
  /// Reposting the identifier in that interval replaces the notification in flight. An
  /// accepted request is the system's to deliver, even if it comes back changed and so
  /// isn't confirmed.
  @Test(arguments: [false, true])
  func anAcceptedAlertIsNotRepostedDuringSystemDelivery(comesBackChanged: Bool) async throws {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    if comesBackChanged { harness.macOSChanges { $0.subtitle = "" } }
    let report = try #require(await harness.update())
    let identifier = Self.identifier(.asr, .atTime)
    let identity = try #require(
      NotificationIdentity(
        requestIdentifier: identifier, prefix: PrayerAlertCoordinator.identifierPrefix))
    #expect(report.confirmed.contains { $0.notification == identity } == !comesBackChanged)
    #expect(report.failures[identity] == (comesBackChanged ? .unconfirmed : nil))
    #expect(harness.pendingIdentifiers.contains(identifier))
    harness.center.dropPending(identifier)
    #expect(harness.center.delivered.isEmpty)
    harness.center.forgetCalls()

    await harness.fire()

    #expect(harness.center.posted.isEmpty)
    #expect(!harness.center.calls.contains(.add(identifier)))
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// Holds one successful add open while the native request starts delivery.
  actor ScheduledAddGate {
    private var arrival: CheckedContinuation<Void, Never>?
    private var blocked: CheckedContinuation<Void, Never>?

    func pause() async {
      await withCheckedContinuation {
        blocked = $0
        arrival?.resume()
        arrival = nil
      }
    }

    func waitUntilPaused() async {
      if blocked != nil { return }
      await withCheckedContinuation { arrival = $0 }
    }

    func release() {
      blocked?.resume()
      blocked = nil
    }
  }

  /// An accepted add can cross its deadline before either installation read-back sees it.
  /// The due handler waits for that installation without replacing the native delivery.
  @Test func anInstallationCrossingTheDeadlineKeepsItsAcceptedHandoff() async throws {
    let harness = Harness(
      now: Self.asr.time.adding(seconds: -2), settings: [.asr: .alert(sound: .adhan2)],
      othersOff: true)
    let identifier = Self.identifier(.asr, .atTime)
    let instant = harness.clock.instant
    let center = harness.center
    let due = Self.asr.time
    let gate = ScheduledAddGate()
    center.afterCalendarAdd = { added in
      guard added == identifier else { return }
      instant.value = due.addingTimeInterval(0.3)
      center.dropPending(identifier)
      await gate.pause()
    }
    defer { center.afterCalendarAdd = nil }
    let installation = Task { await harness.update() }
    await gate.waitUntilPaused()
    harness.clock.fireLate()
    await gate.release()
    let report = try #require(await installation.value)
    await harness.settle()

    #expect(report.verifiedAt == due.adding(seconds: 0.3))
    #expect(!report.confirmed.contains { $0.fireDate == due })
    #expect(!harness.pendingIdentifiers.contains(identifier))
    #expect(harness.center.delivered.isEmpty)
    #expect(harness.center.posted.isEmpty)
    #expect(harness.center.calls.filter { $0 == .add(identifier) }.count == 1)
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// A failed replacement leaves the prior native request alive: here one with an earlier
  /// wording, which the system keeps when it turns the new one away.
  @Test func aFailedReplacementPreservesTheSurvivingNativeHandoff() async throws {
    let seed = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await seed.update()
    let identifier = Self.identifier(.asr, .atTime)
    let current = try #require(seed.center.pendingRequest(identifier))
    let earlier = try #require(current.content.mutableCopy() as? UNMutableNotificationContent)
    earlier.body = "Asr"
    let existing = UNNotificationRequest(
      identifier: identifier, content: earlier, trigger: current.trigger)
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true,
      pending: [existing], rejectCalendarAdds: true)
    let report = try #require(await harness.update())
    #expect(report.confirmed.isEmpty)
    #expect(!report.failures.isEmpty)
    #expect(harness.pendingIdentifiers.contains(identifier))
    harness.center.dropPending(identifier)
    #expect(harness.center.delivered.isEmpty)

    await harness.fire()

    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// A failed first add has no earlier native request to protect, so it needs fallback.
  @Test func aRejectedFirstCalendarAddStillGetsImmediateDelivery() async throws {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true,
      rejectCalendarAdds: true)
    let report = try #require(await harness.update())
    let identifier = Self.identifier(.asr, .atTime)
    #expect(report.confirmed.isEmpty)
    #expect(!report.failures.isEmpty)
    #expect(harness.center.pending.isEmpty)

    await harness.fire()

    #expect(harness.center.posted.map(\.identifier) == [identifier])
    #expect(harness.center.posted.map(\.content.interruptionLevel) == [.timeSensitive])
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// An ordinary refresh can report the alert while native delivery is between queries.
  /// The preceding handoff remains valid for the same enabled, on-time occurrence.
  @Test func anOnTimeRefreshKeepsTheNativeDeliveryInFlight() async throws {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    harness.center.dropPending(identifier)
    #expect(harness.center.delivered.isEmpty)
    harness.center.forgetCalls()
    harness.clock.now = Self.asr.time.adding(seconds: 0.3)

    await harness.update()

    #expect(harness.center.posted.isEmpty)
    #expect(!harness.center.calls.contains(.add(identifier)))
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// An on-time refresh leaves the accepted request intact, although the future-only plan
  /// no longer contains it.
  @Test func anOnTimeRefreshKeepsThePendingNativeRequest() async throws {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    #expect(harness.pendingIdentifiers.contains(identifier))
    harness.center.forgetCalls()
    harness.clock.now = Self.asr.time.adding(seconds: 0.3)

    await harness.update()

    #expect(!harness.removedPendingIdentifiers.contains(identifier))
    #expect(harness.pendingIdentifiers.contains(identifier))
    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// An early report can complete before a refresh starts. If that refresh's async
  /// installation crosses the fire date, the scheduler drops the alert from its future
  /// plan, but the already reported occurrence still belongs to the native request.
  @Test(arguments: [UNNotificationSetting.enabled, .disabled])
  func anEarlyReportKeepsItsRequestWhenARefreshCrossesTheDeadline(
    timeSensitive: UNNotificationSetting
  ) async throws {
    let harness = Harness(
      now: Self.asr.time.adding(seconds: -1), settings: [.asr: .alert(sound: .adhan2)],
      othersOff: true, timeSensitive: timeSensitive)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    let original = try #require(harness.center.pendingRequest(identifier))
    let occurrence = try #require(
      harness.coordinator.alertSchedule?.alerts.first { $0.event == Self.asr }?.occurrenceID)
    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
    harness.center.forgetCalls()

    harness.clock.now = Self.asr.time.adding(seconds: -0.5)
    harness.coordinator.update(schedule: Fixture.schedule())
    // No suspension before advancing: the plan is made before the deadline, while its
    // installation and scheduler batch run after it. The first due task already finished.
    harness.clock.now = Self.asr.time.adding(seconds: 0.3)
    let refreshed = try #require(await harness.settle())

    #expect(refreshed.verifiedAt == Self.asr.time.adding(seconds: 0.3))
    #expect(!refreshed.confirmed.contains(occurrence))
    #expect(harness.center.pendingRequest(identifier) === original)
    #expect(
      !harness.center.calls.contains {
        if case .removePending(let identifiers) = $0 { return identifiers.contains(identifier) }
        return false
      })
    #expect(!harness.center.calls.contains(.add(identifier)))
    #expect(harness.center.delivered.isEmpty)
    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// A refresh can make the first early report itself, after it queues installation.
  /// Native retention must observe that report when the queued installation starts,
  /// rather than snapshotting an empty report set before the engine update runs.
  @Test(arguments: [UNNotificationSetting.enabled, .disabled])
  func aFirstEarlyReportKeepsItsRequestWhenARefreshCrossesTheDeadline(
    timeSensitive: UNNotificationSetting
  ) async throws {
    let harness = Harness(
      now: Self.asr.time.adding(seconds: -60), settings: [.asr: .alert(sound: .adhan2)],
      othersOff: true, timeSensitive: timeSensitive)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    let original = try #require(harness.center.pendingRequest(identifier))
    #expect(harness.audio.plays.isEmpty)
    #expect(harness.center.posted.isEmpty)
    harness.center.forgetCalls()

    harness.clock.now = Self.asr.time.adding(seconds: -1)
    harness.coordinator.update(schedule: Fixture.schedule())
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
    // The engine has now reported this occurrence for the first time. Its installation
    // has not started: advancing without suspension makes that batch cross the deadline.
    harness.clock.now = Self.asr.time.adding(seconds: 0.3)
    let refreshed = try #require(await harness.settle())

    #expect(refreshed.verifiedAt == Self.asr.time.adding(seconds: 0.3))
    #expect(harness.center.pendingRequest(identifier) === original)
    #expect(
      !harness.center.calls.contains {
        if case .removePending(let identifiers) = $0 { return identifiers.contains(identifier) }
        return false
      })
    #expect(!harness.center.calls.contains(.add(identifier)))
    #expect(harness.center.delivered.isEmpty)
    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// A queued installation evaluates retention at its actual start, so a completed
  /// early report does not protect a stale native request beyond the catch-up grace.
  @Test(arguments: [UNNotificationSetting.enabled, .disabled])
  func aCompletedEarlyReportsRetentionExpiresWhileInstallationWaits(
    timeSensitive: UNNotificationSetting
  ) async throws {
    let harness = Harness(
      now: Self.asr.time.adding(seconds: -1), settings: [.asr: .alert(sound: .adhan2)],
      othersOff: true, timeSensitive: timeSensitive)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    #expect(harness.pendingIdentifiers.contains(identifier))
    #expect(harness.audio.plays.count == 1)
    harness.center.forgetCalls()

    harness.clock.now = Self.asr.time.adding(seconds: -0.5)
    harness.coordinator.update(schedule: Fixture.schedule())
    harness.clock.now = Self.asr.time.adding(seconds: 301)
    let refreshed = try #require(await harness.settle())

    #expect(refreshed.verifiedAt == Self.asr.time.adding(seconds: 301))
    #expect(!harness.pendingIdentifiers.contains(identifier))
    #expect(
      harness.center.calls.contains {
        if case .removePending(let identifiers) = $0 { return identifiers.contains(identifier) }
        return false
      })
    #expect(!harness.center.calls.contains(.add(identifier)))
    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// The due task can finish before a refresh starts. The engine then remembers the
  /// occurrence and emits no second callback, so withdrawing its native request loses it.
  /// Later unchanged refreshes retain that responsibility while it is still in catch-up.
  @Test(arguments: [UNNotificationSetting.enabled, .disabled], [0.3, 2.0, 120.0])
  func aRefreshAfterACompletedOnTimeReportKeepsItsNativeRequest(
    timeSensitive: UNNotificationSetting, refreshDelay: Double
  ) async throws {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true,
      timeSensitive: timeSensitive)
    let installed = try #require(await harness.update())
    let identifier = Self.identifier(.asr, .atTime)
    let original = try #require(harness.center.pendingRequest(identifier))
    let occurrence = try #require(
      harness.coordinator.alertSchedule?.alerts.first { $0.event == Self.asr }?.occurrenceID)
    #expect(installed.confirmed.contains(occurrence))

    harness.clock.now = Self.asr.time.adding(seconds: 0.3)
    harness.clock.fireLate()
    await harness.settle()
    #expect(harness.center.pendingRequest(identifier) === original)
    #expect(harness.center.delivered.isEmpty)
    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.count == 1)
    harness.center.forgetCalls()

    for delay in [refreshDelay, refreshDelay + 0.1] {
      harness.clock.now = Self.asr.time.adding(seconds: delay)
      let refreshed = try #require(await harness.update())
      // This overdue occurrence is not part of the scheduler's future coverage report.
      #expect(!refreshed.confirmed.contains(occurrence))
      #expect(harness.center.pendingRequest(identifier) === original)
      #expect(!harness.center.calls.contains(.add(identifier)))
      #expect(!harness.removedPendingIdentifiers.contains(identifier))
      #expect(harness.center.delivered.isEmpty)
      #expect(harness.center.posted.isEmpty)
      #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
    }
  }

  /// Where macOS has an accepted alert once its time has come.
  nonisolated enum DeliveryStage: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// Still scheduled.
    case scheduled
    /// Being delivered: scheduled no longer, and not listed as delivered yet.
    case inNeitherList
    /// Listed in Notification Center.
    case delivered
    /// Cleared by the person.
    case cleared

    var testDescription: String { rawValue }

    /// Takes a scheduled alert to this stage.
    func reach(_ identifier: String, in center: FakeNotificationCenter) {
      if self == .scheduled { return }
      center.beginDelivery(identifier)
      if self == .inNeitherList { return }
      center.finishDelivery(identifier)
      if self == .cleared { center.clearDelivered(identifier) }
    }
  }

  /// Wherever macOS has an alert that Salah has reported on time, an unchanged refresh leaves
  /// it there: it's neither withdrawn nor asked for again nor posted by Salah.
  @Test(arguments: DeliveryStage.allCases)
  func anUnchangedRefreshLeavesTheDeliveryToMacOS(_ stage: DeliveryStage) async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    harness.center.forgetCalls()
    harness.clock.now = Self.asr.time.adding(seconds: 0.3)
    harness.clock.fireLate()
    await harness.settle()

    stage.reach(identifier, in: harness.center)
    let delivered = harness.center.delivered
    #expect(
      delivered.map(\.date) == (stage == .delivered ? [Self.asr.time] : []),
      "macOS dates a delivery at the alert's own time")
    harness.clock.now = Self.asr.time.adding(seconds: 0.4)
    await harness.update()

    #expect(harness.pendingIdentifiers.contains(identifier) == (stage == .scheduled))
    #expect(harness.center.delivered == delivered)
    #expect(harness.removedPendingIdentifiers.isEmpty)
    #expect(harness.addedIdentifiers.isEmpty)
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// A refresh can look for the scheduled alerts just after macOS has taken one off to deliver
  /// it. It doesn't ask for that alert again, because that could cancel the delivery.
  @Test func aRefreshAsMacOSTakesTheAlertDoesNotAddItAgain() async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    harness.center.forgetCalls()
    harness.clock.now = Self.asr.time.adding(seconds: -1)
    let (center, instant, due) = (harness.center, harness.clock.instant, Self.asr.time)
    center.beforeCall = { [unowned center] call in
      guard call == .pendingRequests, instant.value < due else { return }
      instant.value = due.addingTimeInterval(0.01)
      center.beginDelivery(identifier)
    }

    await harness.update()
    center.finishDelivery(identifier)

    #expect(harness.addedIdentifiers.isEmpty)
    #expect(center.delivered == [DeliveredNotificationRecord(identifier: identifier, date: due)])
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// The same with a refresh that wants to replace the alert, because its wording changed, and
  /// whose time comes before it does.
  @Test func aReplacementThatComesTooLateIsNotAdded() async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    harness.center.forgetCalls()
    harness.clock.now = Self.asr.time.adding(seconds: -1)
    harness.preferences.appLanguage = .arabic
    let (center, instant, due) = (harness.center, harness.clock.instant, Self.asr.time)
    center.beforeCall = { [unowned center] call in
      guard call == .deliveredNotifications, instant.value < due else { return }
      instant.value = due.addingTimeInterval(0.01)
      center.beginDelivery(identifier)
    }

    await harness.update()
    center.finishDelivery(identifier)

    #expect(!harness.addedIdentifiers.contains(identifier))
    #expect(!harness.addedIdentifiers.isEmpty, "Later alerts get the new wording")
    #expect(center.delivered == [DeliveredNotificationRecord(identifier: identifier, date: due)])
  }

  /// macOS can lose an alert it has accepted: above 100 scheduled ones it drops some. One that
  /// it doesn't list before its time isn't macOS's to deliver, so Salah posts it.
  @Test func anAcceptedAlertThatMacOSLosesIsPostedBySalah() async throws {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    let identifier = Self.identifier(.asr, .atTime)
    harness.center.afterCalendarAdd = { [unowned center = harness.center] added in
      if added == identifier { center.dropPending(identifier) }
    }
    let report = try #require(await harness.update())
    #expect(!report.confirmed.contains { $0.fireDate == Self.asr.time })
    #expect(harness.center.posted.isEmpty)

    await harness.fire()

    #expect(harness.center.posted.map(\.identifier) == [identifier])
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// A read of the scheduled alerts that fails can give an empty list. Salah reads once more then,
  /// so it neither takes its alerts for lost nor posts them as well.
  @Test func aFailedReadLeavesTheAlertsToMacOS() async throws {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    // The next read after the last add is the scheduler's read-back.
    harness.center.afterCalendarAdd = { [unowned center = harness.center] _ in
      center.failingReads = 1
    }
    let report = try #require(await harness.update())
    #expect(report.confirmed.count == harness.center.pending.count)
    let identifier = Self.identifier(.asr, .atTime)
    #expect(harness.pendingIdentifiers.contains(identifier))

    harness.clock.now = Self.asr.time.adding(seconds: 0.3)
    harness.center.beginDelivery(identifier)
    harness.clock.fireLate()
    await harness.settle()

    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// Retention belongs to the exact enabled occurrence, not its stable identifier or a
  /// previously completed due task. A disabled or retimed alert still withdraws it.
  @Test(arguments: [QueuedRefresh.disabled, .retimed])
  func aChangedRefreshAfterACompletedReportWithdrawsItsNativeRequest(
    _ refresh: QueuedRefresh
  ) async throws {
    let harness = Harness(
      now: Fixture.date(19, 0), settings: [.isha: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.isha, .atTime)
    harness.clock.now = Fixture.time(.isha).adding(seconds: 0.3)
    harness.clock.fireLate()
    await harness.settle()
    #expect(harness.pendingIdentifiers.contains(identifier))
    #expect(harness.audio.plays.count == 1)
    let pendingBeforeRefresh = Set(harness.pendingIdentifiers)
    harness.center.forgetCalls()

    let schedule: PrayerSchedule
    if refresh == .disabled {
      harness.preferences.setConfig(.off, for: .isha)
      schedule = Fixture.schedule()
    } else {
      schedule = Fixture.schedule(ishaAdjustment: -6)
    }
    await harness.update(schedule)

    let expectedRemoval = refresh == .disabled ? pendingBeforeRefresh : [identifier]
    #expect(harness.removedPendingIdentifiers == expectedRemoval)
    #expect(harness.removedPendingIdentifiers.contains(identifier))
    #expect(!harness.pendingIdentifiers.contains(identifier))
    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.count == 1)
  }

  nonisolated enum ChangedContent: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// `place` changes only the subtitle, and `timeZone` only the time in the body.
    case language, place, timeZone, sound, silentMode, authorization

    var testDescription: String { rawValue }
  }

  /// An unchanged identity and date cannot preserve content that the current settings
  /// changed, or preserve a pending request after authorization was revoked.
  @Test(arguments: ChangedContent.allCases)
  func aCompletedReportDoesNotRetainChangedNativeContent(_ change: ChangedContent) async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .system)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    harness.clock.now = Self.asr.time.adding(seconds: 0.3)
    harness.clock.fireLate()
    await harness.settle()
    #expect(harness.pendingIdentifiers.contains(identifier))
    let pendingBeforeRefresh = Set(harness.pendingIdentifiers)
    harness.center.forgetCalls()
    switch change {
    case .language: harness.preferences.appLanguage = .arabic
    case .place: harness.preferences.city = "Mina"
    case .timeZone: harness.preferences.storedTimeZone = "Asia/Dubai"
    case .sound: harness.preferences.setConfig(.alert(sound: .adhan2), for: .asr)
    case .silentMode: harness.preferences.silentMode = true
    case .authorization: harness.center.status = .denied
    }

    await harness.update()

    let expectedRemoval = change == .authorization ? pendingBeforeRefresh : [identifier]
    #expect(harness.removedPendingIdentifiers == expectedRemoval)
    #expect(harness.removedPendingIdentifiers.contains(identifier))
    #expect(!harness.pendingIdentifiers.contains(identifier))
    #expect(!harness.center.calls.contains(.add(identifier)))
    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.isEmpty)
  }

  /// A field of a notification's content that the scheduler compares.
  nonisolated enum ContentField: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case title, subtitle, body, sound, badge, threadIdentifier, categoryIdentifier, userInfo
    case interruptionLevel, relevanceScore, targetContentIdentifier, filterCriteria

    var testDescription: String { rawValue }

    /// Gives the field a value Salah doesn't ask for.
    func change(_ content: UNMutableNotificationContent) {
      switch self {
      case .title: content.title = "Another prayer"
      case .subtitle: content.subtitle = "Another place"
      case .body: content.body = "Another time"
      case .sound: content.sound = .default
      case .badge: content.badge = 1
      case .threadIdentifier: content.threadIdentifier = "another-thread"
      case .categoryIdentifier: content.categoryIdentifier = "another-category"
      case .userInfo: content.userInfo = ["prayer": "another"]
      case .interruptionLevel: content.interruptionLevel = .passive
      case .relevanceScore: content.relevanceScore = 1
      case .targetContentIdentifier: content.targetContentIdentifier = "another-window"
      case .filterCriteria: content.filterCriteria = "another-filter"
      }
    }
  }

  /// Whatever macOS changes in an alert it has accepted, a refresh doesn't withdraw the alert
  /// while macOS delivers it: what counts is that Salah would still ask for the same.
  ///
  /// Regression (https://github.com/salah-kit/Salah/issues/46): the refresh compared its alert
  /// with what macOS gave back, so the relevance scores that macOS doesn't keep withdrew it.
  @Test(arguments: ContentField.allCases)
  func whatMacOSChangesDoesNotWithdrawAReportedAlert(_ field: ContentField) async throws {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    harness.macOSChanges { field.change($0) }
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    let scheduled = try #require(harness.center.pendingRequest(identifier))
    harness.clock.now = Self.asr.time.adding(seconds: 0.3)
    harness.clock.fireLate()
    await harness.settle()
    harness.center.forgetCalls()

    await harness.update()

    #expect(harness.center.pendingRequest(identifier) === scheduled)
    #expect(harness.removedPendingIdentifiers.isEmpty)
    #expect(!harness.addedIdentifiers.contains(identifier))
    #expect(harness.center.posted.isEmpty)
  }

  /// Native retention of a previously on-time report expires under the same policy as a
  /// first late report: at-time and reminder grace, and a before-reminder's prayer bound.
  @Test(arguments: [
    WakeCase(name: "at-time grace bound", kind: .atTime, lateness: 300, played: true),
    WakeCase(name: "past at-time grace", kind: .atTime, lateness: 301, played: false),
    WakeCase(name: "reminder grace bound", kind: .after, offset: 5, lateness: 120, played: true),
    WakeCase(name: "past reminder grace", kind: .after, offset: 5, lateness: 121, played: false),
    WakeCase(name: "before prayer", kind: .before, offset: 1, lateness: 59, played: true),
    WakeCase(name: "at prayer", kind: .before, offset: 1, lateness: 60, played: false),
  ])
  func anOnTimeReportsRetentionExpiresWithItsCatchUpPolicy(_ testCase: WakeCase) async {
    let config: PrayerNotificationConfig
    let fireDate: Date
    switch testCase.kind {
    case .atTime:
      config = .alert(sound: .adhan2)
      fireDate = Self.asr.time
    case .before:
      config = .alert(false, before: testCase.offset, beforeSound: .adhan2)
      fireDate = Self.asr.time.adding(minutes: Double(-testCase.offset))
    case .after:
      config = .alert(false, after: testCase.offset, afterSound: .adhan2)
      fireDate = Self.asr.time.adding(minutes: Double(testCase.offset))
    }
    let harness = Harness(now: Fixture.date(15, 0), settings: [.asr: config], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, testCase.kind)
    harness.clock.now = fireDate.adding(seconds: 0.3)
    harness.clock.fireLate()
    await harness.settle()
    #expect(harness.pendingIdentifiers.contains(identifier))
    #expect(harness.audio.plays.count == 1)
    harness.center.forgetCalls()

    harness.clock.now = fireDate.adding(seconds: testCase.lateness)
    await harness.update()

    #expect(harness.pendingIdentifiers.contains(identifier) == testCase.played)
    #expect(harness.removedPendingIdentifiers.contains(identifier) == !testCase.played)
    #expect(!harness.center.calls.contains(.add(identifier)))
    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.count == 1)
  }

  /// A queued notification decision can outlive the installation that first owned it.
  /// The barrier models its existing suspension behind previous delivery work; an unchanged
  /// refresh retains native ownership, while a changed one withdraws it before continuing.
  nonisolated enum QueuedRefresh: String, Sendable, CustomTestStringConvertible {
    case unchanged, disabled, retimed

    var testDescription: String { rawValue }
  }

  @Test(arguments: [QueuedRefresh.unchanged, .disabled, .retimed])
  func aRefreshReconcilesADeliveryAlreadyWaiting(_ refresh: QueuedRefresh) async {
    let gate = ScheduledAddGate()
    let due = Fixture.time(.isha)
    let harness = Harness(
      now: Fixture.date(19, 0), settings: [.isha: .alert(sound: .adhan2)], othersOff: true,
      beforeDueDecision: { await gate.pause() })
    await harness.update()
    let identifier = Self.identifier(.isha, .atTime)
    #expect(harness.pendingIdentifiers.contains(identifier))
    harness.center.forgetCalls()
    harness.clock.now = due.adding(seconds: 0.3)
    harness.clock.fireLate()
    await gate.waitUntilPaused()
    let queued = harness.coordinator.delivery
    #expect(harness.pendingIdentifiers.contains(identifier))
    #expect(harness.audio.plays.map(\.request.context.event?.time) == [due])

    let schedule: PrayerSchedule
    switch refresh {
    case .unchanged:
      schedule = Fixture.schedule()
    case .disabled:
      harness.preferences.setConfig(.off, for: .isha)
      schedule = Fixture.schedule()
    case .retimed:
      // The replacement is beyond catch-up, so it cannot legitimately emit another due
      // alert or conceal resurrection of the old full occurrence in this regression.
      schedule = Fixture.schedule(ishaAdjustment: -6)
    }
    harness.coordinator.update(schedule: schedule)
    let installed = await harness.coordinator.installation?.value ?? nil
    #expect(installed?.verifiedAt == due.adding(seconds: 0.3))
    #expect(installed?.superseded == false)
    #expect(
      harness.center.calls.contains {
        if case .removePending(let identifiers) = $0 { return identifiers.contains(identifier) }
        return false
      } == (refresh != .unchanged))
    #expect(harness.pendingIdentifiers.contains(identifier) == (refresh == .unchanged))
    #expect(harness.center.delivered.isEmpty)
    #expect(harness.center.posted.isEmpty)

    await gate.release()
    await queued?.value
    await harness.settle()

    #expect(harness.center.posted.isEmpty)
    #expect(!harness.center.calls.contains(.add(identifier)))
    #expect(harness.clock.now == due.adding(seconds: 0.3))
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
    #expect(harness.audio.plays.map(\.request.context.event?.time) == [due])
  }

  /// A due alert waits for the latest installation, also when a refresh replaces the one it
  /// waits for. Here the first refresh leaves the alert to macOS, and the second one withdraws
  /// it, because its wording changed: Salah posts the new wording.
  @Test func aDueAlertWaitsForTheRefreshThatReplacesAnother() async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .system)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    harness.clock.now = Self.asr.time.adding(seconds: 0.3)
    let (center, coordinator, preferences) = (
      harness.center, harness.coordinator, harness.preferences
    )
    center.beforeCall = { [unowned center] call in
      guard call == .pendingRequests else { return }
      center.beforeCall = nil
      await MainActor.run {
        preferences.appLanguage = .arabic
        coordinator.update(schedule: Fixture.schedule())
      }
    }

    await harness.update()
    await harness.settle()

    #expect(!harness.pendingIdentifiers.contains(identifier))
    #expect(harness.center.posted.map(\.content.title) == ["العصر"])
  }

  nonisolated enum QueuedContentChange: String, Sendable, CustomTestStringConvertible {
    case language, sound, silentMode, languageAndSilentMode

    var testDescription: String { rawValue }
  }

  /// The occurrence remains enabled, but a refresh withdraws its obsolete native
  /// content while due work is queued. Fallback must use the latest wording and sound,
  /// not either the content snapshot or PlannedAlert captured before that wait.
  @Test(arguments: [
    QueuedContentChange.language, .sound, .silentMode, .languageAndSilentMode,
  ])
  func aQueuedReportUsesCurrentNotificationContent(_ change: QueuedContentChange) async throws {
    let gate = ScheduledAddGate()
    defer { Task { await gate.release() } }
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .system)], othersOff: true,
      beforeDueDecision: { await gate.pause() })
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    let original = try #require(harness.center.pendingRequest(identifier))
    #expect(original.content.title == "Asr")
    #expect(original.content.sound == .default)
    harness.clock.now = Self.asr.time.adding(seconds: 0.3)
    harness.clock.fireLate()
    await gate.waitUntilPaused()
    let queued = try #require(harness.coordinator.delivery)
    harness.center.forgetCalls()

    switch change {
    case .language: harness.preferences.appLanguage = .arabic
    case .sound: harness.preferences.setConfig(.alert(sound: .adhan2), for: .asr)
    case .silentMode: harness.preferences.silentMode = true
    case .languageAndSilentMode:
      harness.preferences.appLanguage = .arabic
      harness.preferences.silentMode = true
    }
    harness.coordinator.update(schedule: Fixture.schedule())
    let installed = try #require(await harness.coordinator.installation?.value)
    #expect(installed.verifiedAt == Self.asr.time.adding(seconds: 0.3))
    #expect(harness.removedPendingIdentifiers == [identifier])
    #expect(!harness.pendingIdentifiers.contains(identifier))
    #expect(harness.center.posted.isEmpty)
    let current = try #require(
      harness.coordinator.alertSchedule?.alerts.first { $0.event == Self.asr })
    #expect(current.fireDate == Self.asr.time)
    let expected = PrayerAlertContent(preferences: harness.preferences).make(current)

    await gate.release()
    await queued.value
    await harness.settle()

    let posted = try #require(harness.center.posted.first)
    #expect(harness.center.posted.count == 1)
    #expect(posted.identifier == identifier)
    #expect(posted.trigger == nil)
    #expect(posted.content.title == expected.title)
    #expect(posted.content.body == expected.body)
    #expect(posted.content.sound == (change == .language ? .default : nil))
    #expect(posted.content.threadIdentifier == expected.threadIdentifier)
    #expect(posted.content.threadIdentifier == "salah-prayers-2026-06-02")
    #expect(NSDictionary(dictionary: posted.content.userInfo).isEqual(to: expected.userInfo))
    if change == .language || change == .languageAndSilentMode {
      #expect(posted.content.title == "العصر")
      #expect(posted.content.body != original.content.body)
    } else {
      #expect(posted.content.body == original.content.body)
    }
    #expect(harness.center.calls.filter { $0 == .add(identifier) }.count == 1)
    #expect(harness.audio.plays.isEmpty)
  }

  /// Disabling an alert during an on-time refresh must not preserve its playback or
  /// future native requests just because an earlier installation accepted it.
  @Test func anOnTimeRefreshRespectsADisabledAlert() async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    harness.clock.now = Self.asr.time.adding(seconds: 0.3)
    harness.preferences.setConfig(.off, for: .asr)

    await harness.update()

    #expect(harness.center.pending.isEmpty)
    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.isEmpty)
  }

  /// A changed fire date is a new occurrence even though the notification ID is stable.
  @Test func aRetimedOccurrenceDoesNotInheritAnEarlierHandoff() async throws {
    let harness = Harness(
      now: Fixture.date(19, 0), settings: [.isha: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.isha, .atTime)
    let old = try #require(harness.center.pendingRequest(identifier))
    #expect(Self.fireDate(of: old) == Fixture.time(.isha))
    let newTime = Fixture.time(.isha).adding(minutes: -5)
    harness.clock.now = newTime.adding(seconds: 0.3)

    await harness.update(Fixture.schedule(ishaAdjustment: -5))

    #expect(harness.center.posted.map(\.identifier) == [identifier])
    #expect(harness.audio.plays.count == 1)
    #expect(harness.audio.plays.first?.request.context.event?.time == newTime)
  }

  /// A test launch's detached center (`-salah.debug.withoutSystemNotifications`) takes
  /// nothing and reports notifications denied: the plan confirms nothing, nothing is
  /// pending, and the alert still comes due and plays in the app.
  @Test func theDetachedCenterKeepsAlertsInTheApp() async throws {
    let scratch = ScratchDefaults()
    let preferences = Preferences.scratch(scratch, settings: [.asr: .alert(sound: .adhan2)])
    let clock = ManualAlertClock(Fixture.date(15, 0))
    let audio = RecordingAudioPlayer()
    let center = DetachedNotificationCenter()
    let coordinator = PrayerAlertCoordinator(
      preferences: preferences, center: center, audio: audio, clock: clock)
    coordinator.update(schedule: Fixture.schedule())
    let report = try #require(await coordinator.installation?.value)
    #expect(report.confirmed.isEmpty)
    #expect(try await center.pendingNotificationRequests().isEmpty)
    #expect(center.delegate === coordinator)

    clock.fire()
    await coordinator.delivery?.value
    #expect(audio.plays.first?.request.resource.url == Self.adhan2)
    #expect(await center.deliveredNotificationRecords().isEmpty)
  }

  /// The launch option picks the detached center, and only the option does.
  @Test func theLaunchOptionPicksTheDetachedCenter() {
    let scratch = ScratchDefaults()
    #expect(DebugOptions.notificationCenter(defaults: scratch.defaults) == nil)
    scratch.defaults.set(true, forKey: DebugOptions.withoutSystemNotificationsKey)
    #expect(
      DebugOptions.notificationCenter(defaults: scratch.defaults) is DetachedNotificationCenter)
  }

  /// With the du'a off, an adhan plays alone.
  @Test func playsNoDuaWhenItIsOff() async throws {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)],
      prepare: { $0.duaEnabled = false })
    await harness.update()
    await harness.fire()
    let adhan = try #require(harness.audio.plays.first)
    #expect(adhan.request.resource.url == Self.adhan2)
    #expect(adhan.followUp == nil)
  }

  /// A soft tone at prayer time isn't an adhan, so no du'a follows it.
  @Test func playsNoDuaAfterATone() async throws {
    let harness = Harness(now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .softTone)])
    await harness.update()
    await harness.fire()
    let tone = try #require(harness.audio.plays.first)
    #expect(tone.request.resource.url?.lastPathComponent == "Tone-Soft.m4a")
    #expect(tone.followUp == nil)
  }

  /// Among alerts due together the latest fire date wins: after a sleep that covers
  /// Maghrib's adhan and its 2-minute after-reminder, only the reminder's sound plays, with
  /// no du'a.
  @Test func playsTheLatestOfAlertsDueTogether() async throws {
    let harness = Harness(
      now: Fixture.date(18, 0),
      settings: [.maghrib: .alert(sound: .adhan, after: 2, afterSound: .adhan2)])
    await harness.update()
    harness.clock.now = Self.maghrib.time.adding(minutes: 3)
    harness.coordinator.resync()
    await harness.settle()

    #expect(harness.audio.plays.count == 1)
    let play = try #require(harness.audio.plays.first)
    #expect(play.request.resource.url == Self.adhan2)
    #expect(play.request.context.slot == .postReminder)
    #expect(play.request.context.prayerAlertOffsetMinutes == 2)
    #expect(play.followUp == nil)
  }

  /// At one instant an at-time alert beats a before-reminder: Isha's 90-minute reminder
  /// fires with Maghrib's adhan, and the adhan plays, with its du'a.
  @Test func atTimeAdhanBeatsABeforeReminderAtTheSameInstant() async throws {
    let isha = Fixture.event(.isha)
    try #require(isha.time.adding(minutes: -90) == Self.maghrib.time)
    let harness = Harness(
      now: Fixture.date(18, 0),
      settings: [
        .maghrib: .alert(sound: .adhan),
        .isha: .alert(sound: .adhan, before: 90, beforeSound: .adhan2),
      ])
    await harness.update()
    harness.center.dropPending(Self.identifier(.isha, .before))
    await harness.fire()

    // Both were handed to the system, even though the reminder has left pending.
    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.count == 1)
    let play = try #require(harness.audio.plays.first)
    #expect(play.request.resource.url == Self.adhan)
    #expect(
      play.request.context
        == AudioPlaybackContext(source: .prayerAlert, slot: .alert, event: Self.maghrib))
    #expect(play.followUp != nil)
  }

  /// The system's sound and no sound are never played by the app.
  @Test func playsNothingForTheSystemSoundOrNoSound() async {
    let harness = Harness(
      now: Fixture.date(15, 0),
      settings: [.asr: .alert(sound: .system), .maghrib: .alert(sound: .none)], othersOff: true)
    await harness.update()
    await harness.fire()
    #expect(Self.isNear(harness.clock.now, Self.asr.time.adding(seconds: 0.15)))
    await harness.fire()
    #expect(Self.isNear(harness.clock.now, Self.maghrib.time.adding(seconds: 0.15)))
    #expect(harness.audio.plays.isEmpty)
  }

  /// An occurrence already handled isn't played again by a resync or a replan.
  @Test func playsAnOccurrenceOnce() async {
    let harness = Harness(now: Fixture.date(15, 0))
    await harness.update()
    await harness.fire()
    #expect(harness.audio.plays.count == 1)
    harness.coordinator.resync()
    await harness.settle()
    await harness.update()
    #expect(harness.audio.plays.count == 1)
    #expect(harness.center.posted.isEmpty)
  }

  // MARK: - Sleep, wake and clock changes

  /// Plain data, because Swift Testing builds arguments outside the main actor.
  nonisolated struct WakeCase: Sendable, CustomTestStringConvertible {
    var name: String
    var kind: AlertKind
    /// The reminder's offset in minutes; ignored for the at-time alert.
    var offset: Int = 0
    /// Seconds after the fire date that the Mac wakes.
    var lateness: Double
    var played: Bool

    var testDescription: String { name }
  }

  /// After a wake (or a clock change), the app's `catchUp(schedule:)` catches up an
  /// alert within its grace, once: five minutes for an at-time alert, two for a reminder,
  /// and a before-reminder never once its prayer has begun. Only Asr's alert under test
  /// is on. Here macOS never begins to deliver the overdue request, so the coordinator
  /// withdraws it and posts the alert it catches up, once.
  ///
  /// Regression: the app caught up (`resync()`) before it replanned, so the posting
  /// skipped the alert as still pending, then the replan removed the request, and no
  /// banner showed at all.
  @Test(arguments: [
    WakeCase(name: "adhan 3 min late", kind: .atTime, lateness: 180, played: true),
    WakeCase(name: "adhan 5 min late", kind: .atTime, lateness: 300, played: true),
    WakeCase(name: "adhan 6 min late", kind: .atTime, lateness: 360, played: false),
    WakeCase(
      name: "after-reminder 2 min late", kind: .after, offset: 5, lateness: 120, played: true),
    WakeCase(
      name: "after-reminder 3 min late", kind: .after, offset: 5, lateness: 180, played: false),
    WakeCase(
      name: "before-reminder 20 s late, prayer not begun", kind: .before, offset: 1, lateness: 20,
      played: true),
    WakeCase(
      name: "before-reminder 90 s late, prayer begun", kind: .before, offset: 1, lateness: 90,
      played: false),
  ])
  func catchesUpAfterAWake(_ testCase: WakeCase) async {
    let config: PrayerNotificationConfig
    let fireDate: Date
    switch testCase.kind {
    case .atTime:
      config = .alert(sound: .adhan2)
      fireDate = Self.asr.time
    case .before:
      config = .alert(false, before: testCase.offset, beforeSound: .adhan2)
      fireDate = Self.asr.time.adding(minutes: Double(-testCase.offset))
    case .after:
      config = .alert(false, after: testCase.offset, afterSound: .adhan2)
      fireDate = Self.asr.time.adding(minutes: Double(testCase.offset))
    }
    let harness = Harness(now: Fixture.date(15, 0), settings: [.asr: config], othersOff: true)
    await harness.update()
    #expect(harness.coordinator.alertSchedule?.alerts.first?.fireDate == fireDate)

    let identifier = Self.identifier(.asr, testCase.kind)
    #expect(harness.pendingIdentifiers.contains(identifier))

    await harness.wake(at: fireDate.adding(seconds: testCase.lateness))
    #expect(harness.audio.plays.count == (testCase.played ? 1 : 0))
    #expect(harness.center.posted.map(\.identifier) == (testCase.played ? [identifier] : []))
    #expect(!harness.pendingIdentifiers.contains(identifier))
    // A second wake at once plays and posts nothing more.
    await harness.wake(at: fireDate.adding(seconds: testCase.lateness + 1))
    #expect(harness.audio.plays.count == (testCase.played ? 1 : 0))
    #expect(harness.center.posted.count == (testCase.played ? 1 : 0))
  }

  /// The engine's wake-up waits on a clock that counts time asleep, so at the end of a
  /// sleep it can report an overdue alert before the app sees the wake notification. The
  /// alert still gets one banner and one adhan when that report comes before the wake's
  /// `catchUp(schedule:)`, even if macOS never begins to deliver it, and its request is gone.
  /// (`catchesUpAfterAWake` covers the wake coming first.)
  ///
  /// Regression: the posting waited only for the installation from before the sleep, found
  /// the request still pending and skipped it, and the wake's replan then removed the
  /// request, whose time had passed. The adhan played, but no banner showed.
  @Test(arguments: [120.0, 1.5])
  func aWakeUpBeforeTheWakeNotificationStillPostsTheBanner(lateness: Double) async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    #expect(harness.pendingIdentifiers.contains(identifier))

    harness.clock.now = Self.asr.time.adding(seconds: lateness)
    harness.clock.fireLate()
    // Let the posting's task start before the wake arrives, as it does on a real Mac.
    for _ in 0..<10 { await Task.yield() }
    await harness.wake(at: harness.clock.now)
    await harness.settle()

    #expect(harness.center.posted.map(\.identifier) == [identifier])
    #expect(!harness.pendingIdentifiers.contains(identifier))
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// How macOS can deliver an overdue alert as the Mac wakes.
  nonisolated enum DeliveryAtTheWake: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// Before Salah looks for the first time.
    case atOnce
    /// A moment later, as a rule.
    case aLittleLater
    /// On a busy Mac.
    case muchLater

    /// How many pauses Salah makes until then.
    var pauses: Int {
      switch self {
      case .atOnce: 0
      case .aLittleLater: 3
      case .muchLater: longestMeasuredDelivery
      }
    }
    var testDescription: String { rawValue }
  }

  /// When the Mac wakes after an alert's time, macOS can deliver the alert just as Salah
  /// catches up. Salah leaves it to macOS, and plays the adhan at once. Once the person has
  /// cleared the alert, it doesn't come back.
  ///
  /// Regression: on its way, the alert is neither scheduled nor listed as delivered. Salah took
  /// it for a lost one and posted it too. macOS then dropped both: the adhan played, and no banner
  /// came.
  @Test(arguments: DeliveryAtTheWake.allCases)
  func anAlertMacOSDeliversAfterTheWakeIsNotPostedAgain(_ delivery: DeliveryAtTheWake) async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    harness.center.beginDelivery(identifier)
    if delivery == .atOnce { harness.center.finishDelivery(identifier) }
    harness.looks.during(1) {
      #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
    }
    harness.looks.during(delivery.pauses) { harness.center.finishDelivery(identifier) }
    harness.center.forgetCalls()

    await harness.wake(at: Self.asr.time.adding(seconds: 120))
    #expect(harness.center.delivered.map(\.identifier) == [identifier])
    harness.center.clearDelivered(identifier)
    await harness.wake(at: Self.asr.time.adding(seconds: 121))

    #expect(harness.looks.count == delivery.pauses)
    #expect(harness.center.posted.isEmpty)
    #expect(!harness.addedIdentifiers.contains(identifier))
    #expect(!harness.removedPendingIdentifiers.contains(identifier))
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// macOS can begin a little after Salah has caught up. Salah waits for it, and neither
  /// withdraws the alert nor posts it. Even when macOS begins at the last moment, it has the time
  /// it needs.
  @Test(arguments: [1, 5, pausesToWithdrawal], [3, longestMeasuredDelivery])
  func anAlertStillScheduledAtTheWakeIsLeftToMacOS(begins pause: Int, takes length: Int) async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    harness.looks.during(pause) { harness.center.beginDelivery(identifier) }
    harness.looks.during(pause + length) { harness.center.finishDelivery(identifier) }

    await harness.wake(at: Self.asr.time.adding(seconds: 120))

    #expect(harness.looks.count == pause + length)
    #expect(harness.center.delivered.map(\.identifier) == [identifier])
    #expect(harness.center.posted.isEmpty)
    #expect(!harness.removedPendingIdentifiers.contains(identifier))
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// macOS can begin with the alert at the very moment at which Salah gives up waiting for that and
  /// withdraws it. The alert still comes, because Salah doesn't post it right away.
  @Test(arguments: [true, false])
  func anAlertMacOSBeginsWithAsSalahWithdrawsItStillComes(duringTheLook: Bool) async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let (identifier, center) = (Self.identifier(.asr, .atTime), harness.center)
    let moment: FakeNotificationCenter.Call =
      duringTheLook ? .deliveredNotifications : .removePending([identifier])
    harness.looks.during(Self.pausesToWithdrawal) {
      center.beforeCall = { [unowned center] call in
        guard call == moment else { return }
        center.beforeCall = nil
        center.beginDelivery(identifier)
      }
    }
    harness.looks.during(Self.pausesToWithdrawal + Self.longestMeasuredDelivery) {
      center.finishDelivery(identifier)
    }

    await harness.wake(at: Self.asr.time.adding(seconds: 120))

    #expect(center.delivered.map(\.identifier) == [identifier])
    #expect(center.posted.isEmpty)
  }

  /// An alert that macOS doesn't deliver comes from Salah after `deliveryLimit`, whether macOS still
  /// has it scheduled or has lost it. A scheduled one is withdrawn after `withdrawalLimit`, and
  /// nothing else happens until then. The adhan doesn't wait.
  @Test(arguments: [true, false])
  func anAlertMacOSNeverDeliversIsPostedOnce(isStillScheduled: Bool) async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    if !isStillScheduled { harness.center.dropPending(identifier) }
    harness.center.forgetCalls()
    harness.looks.during(1) {
      #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
    }
    harness.looks.during(Self.pausesToWithdrawal) {
      #expect(harness.pendingIdentifiers.contains(identifier) == isStillScheduled)
    }
    harness.looks.during(Self.pausesToPosting) {
      #expect(!harness.pendingIdentifiers.contains(identifier))
      #expect(harness.center.posted.isEmpty)
    }

    await harness.wake(at: Self.asr.time.adding(seconds: 120))

    #expect(harness.looks.count == Self.pausesToPosting)
    #expect(harness.center.posted.map(\.identifier) == [identifier])
    #expect(harness.center.delivered.map(\.identifier) == [identifier])
    let handling = harness.center.calls.filter {
      $0 == .removePending([identifier]) || $0 == .add(identifier)
    }
    #expect(
      handling == (isStillScheduled ? [.removePending([identifier])] : []) + [.add(identifier)])
    #expect(harness.audio.plays.count == 1)
  }

  /// Of two overdue alerts, Salah posts only the one that macOS leaves. The other one is macOS's.
  @Test func onlyTheAlertMacOSLeavesIsPosted() async {
    let harness = Harness(
      now: Fixture.date(18, 0), settings: [.maghrib: .alert(sound: .adhan2, after: 1)],
      othersOff: true)
    await harness.update()
    let atTime = Self.identifier(.maghrib, .atTime)
    let after = Self.identifier(.maghrib, .after)
    harness.looks.during(2) { harness.center.beginDelivery(atTime) }
    harness.looks.during(Self.longestMeasuredDelivery) { harness.center.finishDelivery(atTime) }

    await harness.wake(at: Self.maghrib.time.adding(seconds: 120))

    #expect(harness.looks.count == Self.pausesToPosting)
    #expect(harness.center.posted.map(\.identifier) == [after])
    #expect(harness.center.delivered.map(\.identifier) == [atTime, after])
    #expect(!harness.removedPendingIdentifiers.contains(atTime))
  }

  /// What changes while Salah waits for macOS.
  nonisolated enum ChangeDuringTheWait: String, CaseIterable, Sendable, CustomTestStringConvertible
  {
    case nothing, disabled, language

    var testDescription: String { rawValue }
  }

  /// A refresh can land while Salah waits for macOS. An unchanged alert stays with macOS. One
  /// that's switched off is withdrawn and doesn't come back. One whose wording changed is
  /// withdrawn too, and Salah posts the new wording at its next look: it mustn't take the
  /// request it withdrew itself for one that macOS delivers.
  @Test(arguments: ChangeDuringTheWait.allCases)
  func aRefreshDuringTheWaitDecidesWhoDelivers(_ change: ChangeDuringTheWait) async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .system)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    harness.looks.during(2) {
      switch change {
      case .nothing: break
      case .disabled: harness.preferences.setConfig(.off, for: .asr)
      case .language: harness.preferences.appLanguage = .arabic
      }
      harness.coordinator.update(schedule: Fixture.schedule())
    }
    harness.looks.during(4) {
      harness.center.beginDelivery(identifier)
      harness.center.finishDelivery(identifier)
    }

    await harness.wake(at: Self.asr.time.adding(seconds: 120))

    #expect(harness.looks.count == (change == .nothing ? 4 : 2))
    #expect(harness.removedPendingIdentifiers.contains(identifier) == (change != .nothing))
    #expect(harness.center.posted.map(\.content.title) == (change == .language ? ["العصر"] : []))
  }

  /// A refresh can move an alert to a later time just as Salah is about to withdraw it. The request
  /// for the new time has the same identifier, and Salah leaves it alone.
  @Test func aRefreshJustBeforeTheWithdrawalKeepsTheNewTime() async throws {
    let harness = Harness(
      now: Fixture.date(19, 0), settings: [.isha: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.isha, .atTime)
    let (center, coordinator) = (harness.center, harness.coordinator)
    harness.looks.during(Self.pausesToWithdrawal) {
      center.beforeCall = { [unowned center] call in
        guard call == .deliveredNotifications else { return }
        center.beforeCall = nil
        await MainActor.run { coordinator.update(schedule: Fixture.schedule(ishaAdjustment: 5)) }
        _ = await coordinator.installation?.value
      }
    }

    await harness.wake(at: Fixture.time(.isha).adding(seconds: 120))

    #expect(harness.center.posted.isEmpty)
    let request = try #require(harness.center.pending.first { $0.identifier == identifier })
    #expect(Self.fireDate(of: request) == Fixture.time(.isha).adding(minutes: 5))
  }

  /// Quit Salah ends the wait: it withdraws the alert, and posts nothing. It doesn't wait for the
  /// pause before it withdraws, because macOS can stretch that, and the app gives Quit two seconds.
  /// It returns only when the report has ended, so that Salah sends nothing to macOS afterwards.
  @Test func quittingEndsTheWaitForMacOS() async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2, after: 1)],
      othersOff: true)
    await harness.update()
    var quit: Task<Void, Never>?
    var hasQuit = false
    // The reminder comes due meanwhile. Its report has nothing to wait for.
    harness.looks.during(1) {
      harness.clock.now = Self.asr.time.adding(seconds: 60.2)
      harness.clock.fireLate()
    }
    harness.looks.during(2) {
      quit = Task {
        await harness.coordinator.withdraw()
        hasQuit = true
      }
      await Self.wait { harness.center.pending.isEmpty }
      #expect(harness.center.pending.isEmpty)
      // Gives Quit the turns it would need to return without waiting for the report.
      for _ in 0..<20 where !hasQuit { try? await Task.sleep(for: .milliseconds(10)) }
      #expect(!hasQuit)
    }

    await harness.wake(at: Self.asr.time.adding(seconds: 58))
    await quit?.value

    #expect(harness.looks.count == 2)
    #expect(harness.center.posted.isEmpty)
    #expect(harness.center.pending.isEmpty)
  }

  /// macOS can set the clock just after a wake. The change keeps an alert that Salah has just
  /// reported out of the next plans. macOS still has it, though, so Salah neither withdraws it nor
  /// posts it. The same goes for a clock set forward past an alert, which macOS can announce more
  /// than once.
  ///
  /// Regression: Salah no longer knew then that macOS had the alert, withdrew its request and
  /// posted the alert, also while macOS was delivering it. macOS then dropped both.
  @Test(arguments: [true, false], [DeliveryStage.scheduled, .inNeitherList, .delivered])
  func aClockChangeLeavesAnOverdueAlertToMacOS(afterAWake: Bool, _ stage: DeliveryStage) async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    harness.center.forgetCalls()
    harness.looks.during(3) {
      harness.center.beginDelivery(identifier)
      harness.center.finishDelivery(identifier)
    }

    harness.clock.now = Self.asr.time.adding(seconds: 120)
    harness.coordinator.catchUp(schedule: Fixture.schedule(), afterClockChange: !afterAWake)
    stage.reach(identifier, in: harness.center)
    for _ in 1...2 {
      harness.coordinator.catchUp(schedule: Fixture.schedule(), afterClockChange: true)
    }
    await harness.settle()

    #expect(harness.center.posted.isEmpty)
    #expect(!harness.addedIdentifiers.contains(identifier))
    #expect(!harness.removedPendingIdentifiers.contains(identifier))
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// A clock change between an early report and the alert's time leaves the request with macOS:
  /// nobody has seen it yet.
  ///
  /// Regression: the request was withdrawn, and Salah had already left the alert to macOS, so
  /// nothing showed.
  @Test func aClockChangeAfterAnEarlyReportKeepsTheRequest() async {
    let harness = Harness(
      now: Self.asr.time.adding(seconds: -1), settings: [.asr: .alert(sound: .adhan2)],
      othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    #expect(harness.audio.plays.count == 1)
    harness.center.forgetCalls()

    harness.clock.now = Self.asr.time.adding(seconds: -0.5)
    harness.coordinator.catchUp(schedule: Fixture.schedule(), afterClockChange: true)
    await harness.settle()
    await harness.update()

    #expect(harness.pendingIdentifiers.contains(identifier))
    #expect(!harness.removedPendingIdentifiers.contains(identifier))
    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.count == 1)
  }

  /// Isha's time changes after its alert was delivered, and the alert for the new time gets lost.
  /// The earlier one under the same identifier doesn't count for it.
  @Test func anEarlierDeliveryDoesNotCountForAChangedTime() async {
    let harness = Harness(
      now: Fixture.date(19, 0), settings: [.isha: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.isha, .atTime)
    harness.clock.now = Fixture.time(.isha).adding(seconds: 0.3)
    harness.clock.fireLate()
    harness.center.beginDelivery(identifier)
    harness.center.finishDelivery(identifier)
    await harness.settle()
    let changed = Fixture.schedule(ishaAdjustment: 5)
    await harness.update(changed)
    #expect(harness.pendingIdentifiers.contains(identifier))
    harness.center.dropPending(identifier)

    harness.clock.now = Fixture.time(.isha).adding(minutes: 7)
    harness.coordinator.catchUp(schedule: changed)
    await harness.settle()

    #expect(harness.center.posted.map(\.identifier) == [identifier])
  }

  /// A new place can give a due alert another time that has passed as well, while macOS delivers the
  /// alert for the old one. Salah waits for that, and posts the alert for the new time only when
  /// that's the later one. It doesn't matter whether Salah reports the new time late.
  ///
  /// Regression: Salah posted it at once, and macOS then dropped both.
  @Test(arguments: [(120.0, -1), (120, 1), (1, -1), (60.4, 1)])
  func aNewTimeDuringTheDeliveryLosesNoAlert(lateness: Double, minutes: Int) async {
    let harness = Harness(
      now: Fixture.date(19, 0), settings: [.isha: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let (identifier, center) = (Self.identifier(.isha, .atTime), harness.center)
    center.beginDelivery(identifier)
    harness.looks.during(Self.longestMeasuredDelivery) { center.finishDelivery(identifier) }

    harness.clock.now = Fixture.time(.isha).adding(seconds: lateness)
    harness.coordinator.catchUp(schedule: Fixture.schedule())
    harness.coordinator.update(schedule: Fixture.schedule(ishaAdjustment: minutes))
    await harness.settle()

    #expect(center.delivered.map(\.identifier) == [identifier])
    #expect(center.posted.count == (minutes > 0 ? 1 : 0))
  }

  /// A new place can move a reminder while macOS still has it scheduled, before its time or, at a
  /// wake, after it. The reminder's text doesn't name the time. Salah withdraws the one for the old
  /// time all the same, and posts the reminder at once, also when a second refresh comes before.
  @Test(arguments: [(4.5, -1, 1), (6.5, 1, 1), (6.5, 1, 2)])
  func aMovedReminderThatMacOSStillHasComesOnce(
    minutesAfterIsha: Double, moved: Int, refreshes: Int
  ) async {
    let harness = Harness(
      now: Fixture.date(19, 0),
      settings: [.isha: .alert(false, after: 5, afterSound: .adhan2)], othersOff: true)
    await harness.update()
    let (identifier, center) = (Self.identifier(.isha, .after), harness.center)
    harness.looks.during(1) { center.beginDelivery(identifier) }
    harness.looks.during(3) { center.finishDelivery(identifier) }

    harness.clock.now = Fixture.time(.isha).adding(minutes: minutesAfterIsha)
    harness.coordinator.catchUp(schedule: Fixture.schedule())
    for _ in 1...refreshes {
      harness.coordinator.update(schedule: Fixture.schedule(ishaAdjustment: moved))
    }
    await harness.settle()

    #expect(harness.looks.count == 0)
    #expect(center.posted.map(\.identifier) == [identifier])
    #expect(!harness.pendingIdentifiers.contains(identifier))
  }

  /// Salah can post an alert itself, and a moment later a new place moves that alert to another time
  /// that has passed as well. macOS is still delivering Salah's post then. Salah waits for that, and
  /// doesn't post the alert again. Of two posts right after each other, macOS 27.3 showed neither in
  /// three of four tries.
  @Test func aNewTimeRightAfterSalahsOwnPostPostsNothingMore() async {
    let harness = Harness(
      now: Fixture.time(.isha).adding(seconds: 120), settings: [.isha: .alert(sound: .adhan2)],
      othersOff: true)
    let (identifier, center) = (Self.identifier(.isha, .atTime), harness.center)
    center.takesTimeToDeliver = true
    await harness.update()
    #expect(center.posted.count == 1)
    harness.looks.during(Self.longestMeasuredDelivery) { center.finishDelivery(identifier) }

    harness.clock.now = Fixture.time(.isha).adding(seconds: 121)
    await harness.update(Fixture.schedule(ishaAdjustment: 1))

    #expect(center.posted.count == 1)
    #expect(center.delivered.map(\.identifier) == [identifier])
  }

  /// The wait for macOS can outlast the alert's grace, and a refresh then withdraws the request.
  /// Salah still posts the alert, whose adhan it has played.
  @Test func anAlertCaughtUpAtTheLastMomentStillComes() async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    harness.looks.during(4) { harness.coordinator.update(schedule: Fixture.schedule()) }

    await harness.wake(at: Self.asr.time.adding(seconds: 299))

    #expect(harness.looks.count == 4)
    #expect(harness.center.posted.map(\.identifier) == [identifier])
    #expect(!harness.pendingIdentifiers.contains(identifier))
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// The Mac can sleep again while Salah waits for macOS, within seconds of a short wake. That time
  /// doesn't count. Long after the alert's time, Salah posts nothing, and leaves the alert to macOS.
  @Test(arguments: [60.0, 900.0])
  func aSleepDuringTheWaitDoesNotCount(sleeps duration: Double) async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    harness.looks.during(Self.pausesToWithdrawal - 1) {
      harness.clock.now = harness.clock.now.adding(seconds: duration)
    }

    await harness.wake(at: Self.asr.time.adding(seconds: 120))

    let isTooLate = duration == 900
    #expect(
      harness.looks.count == (isTooLate ? Self.pausesToWithdrawal - 1 : Self.pausesToPosting))
    #expect(harness.center.posted.map(\.identifier) == (isTooLate ? [] : [identifier]))
    #expect(harness.pendingIdentifiers.contains(identifier) == isTooLate)
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// The Mac can fall asleep just before Salah withdraws the alert too, and wake when it's too late
  /// for it. Salah leaves it to macOS then.
  @Test func aSleepJustBeforeTheWithdrawalLeavesTheAlertToMacOS() async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let (center, clock) = (harness.center, harness.clock)
    harness.looks.during(Self.pausesToWithdrawal) {
      center.beforeCall = { [unowned center] call in
        guard call == .deliveredNotifications else { return }
        center.beforeCall = nil
        await MainActor.run { clock.now = clock.now.adding(seconds: 900) }
      }
    }

    await harness.wake(at: Self.asr.time.adding(seconds: 120))

    #expect(harness.center.posted.isEmpty)
    #expect(harness.pendingIdentifiers.contains(Self.identifier(.asr, .atTime)))
  }

  /// macOS can stretch the pauses of an app in the background. They count with their real length.
  @Test func aStretchedPauseCountsInFull() async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    harness.looks.stretch = 5

    await harness.wake(at: Self.asr.time.adding(seconds: 120))

    #expect(harness.looks.count == Self.pausesToPosting / 5)
    #expect(harness.center.posted.map(\.identifier) == [Self.identifier(.asr, .atTime)])
  }

  /// A single pause can last longer than both limits, and macOS can begin with the alert just as
  /// Salah withdraws it after that. macOS still gets the time it needs.
  @Test func oneLongPauseLeavesMacOSItsTime() async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let (identifier, center, looks) = (
      Self.identifier(.asr, .atTime), harness.center, harness.looks
    )
    looks.stretch = 80
    looks.during(1) {
      looks.stretch = 1
      center.beforeCall = { [unowned center] call in
        guard call == .removePending([identifier]) else { return }
        center.beforeCall = nil
        center.beginDelivery(identifier)
      }
    }
    looks.during(1 + Self.longestMeasuredDelivery) { center.finishDelivery(identifier) }

    await harness.wake(at: Self.asr.time.adding(seconds: 60))

    #expect(center.delivered.map(\.identifier) == [identifier])
    #expect(center.posted.isEmpty)
  }

  /// The app's own pause returns its real length. That it leaves out the time in which the Mac
  /// sleeps, only a Mac that sleeps can show.
  @Test func thePauseReturnsItsLength() async {
    let length = await PrayerAlertCoordinator.pause(for: .milliseconds(20))
    #expect(length > .milliseconds(15))
  }

  /// The clock can be set back after Salah has reported an alert late, so that the alert's time lies
  /// ahead again. macOS still has the alert and delivers it at its time. Salah neither withdraws it
  /// nor posts it before.
  @Test(arguments: [-0.5, -1_200])
  func aClockSetBackAfterALateReportLeavesTheAlertToMacOS(to offset: Double) async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    harness.center.forgetCalls()
    harness.looks.during(2) {
      harness.clock.now = Self.asr.time.adding(seconds: offset)
      harness.coordinator.catchUp(schedule: Fixture.schedule(), afterClockChange: true)
    }

    await harness.wake(at: Self.asr.time.adding(seconds: 2))
    await harness.settle()

    #expect(harness.looks.count == 2)
    #expect(harness.pendingIdentifiers.contains(identifier))
    #expect(!harness.removedPendingIdentifiers.contains(identifier))
    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.count == 1)
  }

  /// Once Salah has withdrawn an alert, only Salah can bring it, even when the clock is set back
  /// meanwhile.
  @Test func aClockSetBackAfterTheWithdrawalLosesNoAlert() async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    harness.looks.during(Self.pausesToWithdrawal + 2) {
      harness.clock.now = Self.asr.time.adding(seconds: -1_200)
      harness.coordinator.catchUp(schedule: Fixture.schedule(), afterClockChange: true)
    }

    await harness.wake(at: Self.asr.time.adding(seconds: 2))
    await harness.settle()

    #expect(!harness.pendingIdentifiers.contains(identifier))
    #expect(harness.center.posted.map(\.identifier) == [identifier])
    #expect(harness.audio.plays.count == 1)
  }

  /// Two alerts can wait together, and the clock can be set back to between their times. The second
  /// one lies ahead again then, so Salah withdraws only the first one.
  @Test func anAlertThatIsAheadAgainIsNotWithdrawnWithAnother() async {
    let harness = Harness(
      now: Fixture.date(18, 0), settings: [.maghrib: .alert(sound: .adhan2, after: 1)],
      othersOff: true)
    await harness.update()
    harness.looks.during(Self.pausesToWithdrawal) {
      harness.clock.now = Self.maghrib.time.adding(seconds: 30)
      harness.coordinator.catchUp(schedule: Fixture.schedule(), afterClockChange: true)
    }

    await harness.wake(at: Self.maghrib.time.adding(seconds: 120))
    await harness.settle()

    #expect(harness.center.posted.map(\.identifier) == [Self.identifier(.maghrib, .atTime)])
    #expect(harness.pendingIdentifiers.contains(Self.identifier(.maghrib, .after)))
  }

  /// The clock can be set back while macOS delivers an alert that Salah hasn't reported yet. The
  /// alert lies ahead again then, and a refresh asks for it anew. That ends the running delivery,
  /// and the alert comes once, at its time.
  @Test(arguments: [true, false])
  func aClockSetBackDuringADeliveryBringsTheAlertOnce(macOSAnnouncesIt: Bool) async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    harness.clock.now = Self.asr.time.adding(seconds: 0.1)
    harness.center.beginDelivery(identifier)

    harness.clock.now = Self.asr.time.adding(seconds: -5)
    if macOSAnnouncesIt {
      harness.coordinator.catchUp(schedule: Fixture.schedule(), afterClockChange: true)
    } else {
      harness.coordinator.update(schedule: Fixture.schedule())
    }
    await harness.settle()
    harness.center.finishDelivery(identifier)

    #expect(harness.center.delivered.isEmpty)
    #expect(harness.pendingIdentifiers.contains(identifier))
    #expect(harness.center.posted.isEmpty)
  }

  /// A refresh can be planned just before an alert's time and installed just after it. macOS has the
  /// alert then, although the engine hasn't reported it yet. The time can come before Salah decides
  /// what stays with macOS, or only then, before the scheduler begins.
  ///
  /// Regression: Salah withdrew the request, or posted the alert as well.
  @Test(arguments: [0.01, -0.5])
  func aRefreshPlannedJustBeforeAnAlertLeavesItToMacOS(decidesAt offset: Double) async {
    let due = Self.asr.time
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    harness.clock.now = due.adding(seconds: -2)
    let (center, instant) = (harness.center, harness.clock.instant)
    center.forgetCalls()
    center.beforeCall = { [unowned center] call in
      guard call == .timeSensitiveSetting else { return }
      center.beforeCall = nil
      instant.value = due.addingTimeInterval(offset)
      instant.atSchedulerStart = due.addingTimeInterval(0.01)
    }

    harness.coordinator.update(schedule: Fixture.schedule())
    _ = await harness.coordinator.installation?.value
    harness.clock.now = due.adding(seconds: 0.2)
    harness.clock.fireLate()
    await harness.settle()

    let identifier = Self.identifier(.asr, .atTime)
    #expect(harness.pendingIdentifiers.contains(identifier))
    #expect(!harness.removedPendingIdentifiers.contains(identifier))
    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.count == 1)
  }

  /// Salah can start a moment before an alert's time, and macOS then takes the alert of an earlier
  /// launch off the scheduled ones while Salah reads them. Salah doesn't add it again.
  @Test(arguments: [1, 2])
  func aStartJustBeforeAnAlertDoesNotAddItAgain(takenAtRead number: Int) async {
    let due = Self.asr.time
    let earlier = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await earlier.update()
    let identifier = Self.identifier(.asr, .atTime)
    let harness = Harness(
      now: due.adding(seconds: -0.2), settings: [.asr: .alert(sound: .adhan2)], othersOff: true,
      pending: earlier.center.pending)
    let (center, instant) = (harness.center, harness.clock.instant)
    center.beforeCall = { [unowned center] call in
      guard call == .pendingRequests,
        center.calls.count(where: { $0 == .pendingRequests }) == number - 1
      else { return }
      instant.value = due.addingTimeInterval(0.03)
      center.beginDelivery(identifier)
    }
    harness.looks.during(2) { center.finishDelivery(identifier) }

    await harness.update()

    #expect(!harness.addedIdentifiers.contains(identifier))
    #expect(harness.center.posted.isEmpty)
  }

  /// macOS can also answer slowly while Salah starts, so that an alert's time comes before Salah has
  /// read what's scheduled. Salah doesn't add that one again either.
  @Test func aSlowStartBeforeAnAlertDoesNotAddItAgain() async {
    let due = Self.asr.time
    let earlier = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await earlier.update()
    let identifier = Self.identifier(.asr, .atTime)
    let harness = Harness(
      now: due.adding(seconds: -3), settings: [.asr: .alert(sound: .adhan2)], othersOff: true,
      pending: earlier.center.pending)
    let (center, instant) = (harness.center, harness.clock.instant)
    center.beforeCall = { [unowned center] call in
      // The second time, it's the scheduler that asks, before it reads.
      guard call == .authorizationStatus, center.calls.contains(.timeSensitiveSetting) else {
        return
      }
      center.beforeCall = nil
      instant.value = due.addingTimeInterval(0.03)
      center.beginDelivery(identifier)
    }
    harness.looks.during(Self.longestMeasuredDelivery) { center.finishDelivery(identifier) }

    await harness.update()
    harness.clock.fireLate()
    await harness.settle()

    #expect(!harness.addedIdentifiers.contains(identifier))
    #expect(center.posted.isEmpty)
    #expect(center.delivered.map(\.identifier) == [identifier])
  }

  /// In such a start, macOS may not have the alert at all, or only for another time. Nothing tells
  /// Salah so before the alert's time, and the report is on time. The alert comes all the same, also
  /// when Salah refreshes before the report.
  @Test(arguments: [nil, 5] as [Int?], [false, true])
  func aSlowStartBringsAnAlertThatMacOSDoesNotHave(
    leftForMinutesLater minutes: Int?, refreshes: Bool
  ) async {
    let due = Fixture.time(.isha)
    let earlier = Harness(
      now: Fixture.date(15, 0),
      settings: [(minutes == nil ? .asr : .isha): .alert(sound: .adhan2)], othersOff: true)
    await earlier.update(Fixture.schedule(ishaAdjustment: minutes ?? 0))
    let identifier = Self.identifier(.isha, .atTime)
    let harness = Harness(
      now: due.adding(seconds: -3), settings: [.isha: .alert(sound: .adhan2)], othersOff: true,
      pending: earlier.center.pending)
    let (center, instant) = (harness.center, harness.clock.instant)
    center.beforeCall = { [unowned center] call in
      guard call == .authorizationStatus, center.calls.contains(.timeSensitiveSetting) else {
        return
      }
      center.beforeCall = nil
      instant.value = due.addingTimeInterval(0.03)
    }

    await harness.update()
    if refreshes { await harness.update() }
    harness.clock.now = due.adding(seconds: 0.4)
    harness.clock.fireLate()
    await harness.settle()

    #expect(center.delivered.map(\.identifier) == [identifier])
    #expect(!harness.pendingIdentifiers.contains(identifier))
  }

  /// An earlier launch can leave an alert for another time, and macOS can reject the request for the
  /// new one. Then macOS has nothing for the new time, so Salah posts the alert.
  @Test func aRejectedRequestDoesNotCountForAnotherTime() async {
    let earlier = Harness(
      now: Fixture.date(19, 0), settings: [.isha: .alert(sound: .adhan2)], othersOff: true)
    await earlier.update(Fixture.schedule(ishaAdjustment: -5))
    let identifier = Self.identifier(.isha, .atTime)
    let harness = Harness(
      now: Fixture.date(19, 0), settings: [.isha: .alert(sound: .adhan2)], othersOff: true,
      pending: earlier.center.pending, rejectCalendarAdds: true)
    await harness.update()
    harness.center.beginDelivery(identifier)
    harness.center.finishDelivery(identifier)

    await harness.fire()

    #expect(harness.center.posted.map(\.identifier) == [identifier])
  }

  /// macOS can lose every alert, not only one. Two empty lists in a row say so, and then Salah posts
  /// an alert when it comes due.
  @Test func anAlertComesFromSalahWhenMacOSHasLostThemAll() async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    harness.center.afterCalendarAdd = { [unowned center = harness.center] added in
      center.dropPending(added)
    }
    await harness.update()
    #expect(harness.center.pending.isEmpty)

    await harness.fire()

    #expect(harness.center.posted.map(\.identifier) == [Self.identifier(.asr, .atTime)])
  }

  /// A reminder that announces a prayer isn't posted once the prayer has begun, even when that
  /// happens while Salah waits for macOS. When Salah sees that it won't be able to post the reminder
  /// any more, it doesn't withdraw it either: macOS may still bring it.
  @Test(arguments: [3.0, 20, 29])
  func aReminderIsNotPostedOnceItsPrayerHasBegun(wokenBefore seconds: Double) async {
    let harness = Harness(
      now: Fixture.date(15, 0),
      settings: [.asr: .alert(false, before: 1, beforeSound: .adhan2)], othersOff: true)
    await harness.update()

    await harness.wake(at: Self.asr.time.adding(seconds: -seconds))

    #expect(harness.clock.now >= Self.asr.time)
    #expect(harness.center.posted.isEmpty)
    #expect(harness.pendingIdentifiers.contains(Self.identifier(.asr, .before)))
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// Salah withdraws a reminder only with time to spare for posting it: its looks take time as well.
  /// Any later, the reminder stays with macOS.
  @Test(arguments: [(33.0, false), (37, true)])
  func aReminderIsWithdrawnOnlyWithTimeToSpare(wokenBefore seconds: Double, isPosted: Bool) async {
    let harness = Harness(
      now: Fixture.date(15, 0),
      settings: [.asr: .alert(false, before: 1, beforeSound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .before)

    await harness.wake(at: Self.asr.time.adding(seconds: -seconds))

    #expect(harness.center.posted.map(\.identifier) == (isPosted ? [identifier] : []))
    #expect(harness.pendingIdentifiers.contains(identifier) == !isPosted)
  }

  /// Salah can start just as macOS delivers an alert that an earlier launch scheduled, for
  /// instance after a restart of the Mac. As long as macOS has alerts from that launch, Salah waits
  /// as it does for a late one.
  @Test(arguments: [DeliveryStage.scheduled, .inNeitherList], [0.4, 120])
  func anAlertFromBeforeThisLaunchIsNotPostedTwice(
    _ stage: DeliveryStage, launchedAfter delay: Double
  ) async {
    let earlier = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await earlier.update()
    let identifier = Self.identifier(.asr, .atTime)
    let harness = Harness(
      now: Self.asr.time.adding(seconds: delay), settings: [.asr: .alert(sound: .adhan2)],
      othersOff: true, pending: earlier.center.pending)
    stage.reach(identifier, in: harness.center)
    harness.looks.during(4) {
      harness.center.beginDelivery(identifier)
      harness.center.finishDelivery(identifier)
    }

    await harness.update()

    #expect(harness.looks.count == 4)
    #expect(harness.center.posted.isEmpty)
    #expect(!harness.removedPendingIdentifiers.contains(identifier))
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// As Salah starts, its first read of the scheduled alerts can fail and give an empty list. Salah
  /// asks again before it takes macOS to have none: posting the alert could cancel its delivery.
  @Test func aFailedReadAtTheStartLeavesTheAlertToMacOS() async {
    let earlier = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await earlier.update()
    let identifier = Self.identifier(.asr, .atTime)
    let harness = Harness(
      now: Self.asr.time.adding(seconds: 0.4), settings: [.asr: .alert(sound: .adhan2)],
      othersOff: true, pending: earlier.center.pending)
    harness.center.beginDelivery(identifier)
    harness.center.failingReads = 1
    harness.looks.during(3) { harness.center.finishDelivery(identifier) }

    await harness.update()

    #expect(harness.center.posted.isEmpty)
    #expect(harness.center.delivered.map(\.identifier) == [identifier])
  }

  /// After Quit Salah, macOS has none of its alerts. When Salah starts again within an alert's
  /// grace, it posts the alert at once. Requests that aren't Salah's prayer alerts don't count.
  @Test func anAlertAfterQuitSalahIsPostedAtOnce() async {
    let harness = Harness(
      now: Self.asr.time.adding(seconds: 120), settings: [.asr: .alert(sound: .adhan2)],
      othersOff: true,
      pending: [
        Self.foreignRequest("another.app"), Self.foreignRequest("com.omarkhaled.salah.other"),
      ])

    await harness.update()

    #expect(harness.looks.count == 0)
    #expect(harness.center.posted.map(\.identifier) == [Self.identifier(.asr, .atTime)])
  }

  /// Switching Salah's notifications off takes its alerts from macOS, whatever the list of
  /// scheduled ones says meanwhile. Switched on again, a due alert comes from Salah.
  @Test func anAlertComesFromSalahOnceNotificationsAreOnAgain() async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    harness.center.status = .denied
    for identifier in harness.pendingIdentifiers { harness.center.dropPending(identifier) }
    await harness.update()
    harness.center.status = .authorized

    await harness.fire()

    #expect(harness.center.posted.map(\.identifier) == [Self.identifier(.asr, .atTime)])
  }

  /// Requests that no longer fit into the plan's 60 are withdrawn, whether macOS has accepted
  /// them or not: only what's due, or has been reported, stays.
  @Test func requestsBeyondTheBudgetAreWithdrawn() async {
    let harness = Harness(now: Fixture.date(13, 0))
    await harness.update()
    let before = Set(harness.pendingIdentifiers)
    #expect(before.count == 60)
    for prayer in [PrayerKind.fajr, .dhuhr, .asr, .maghrib, .isha] {
      harness.preferences.setConfig(.alert(before: 10, after: 5), for: prayer)
    }

    await harness.update()

    #expect(harness.pendingIdentifiers.count == 60)
    #expect(!before.subtracting(harness.pendingIdentifiers).isEmpty)
  }

  /// An alert can come due while the permission question is still open. It comes if the answer
  /// does within the alert's grace, and not hours later.
  @Test(arguments: [60.0, 10_800.0])
  func anAlertBehindThePermissionQuestionComesInTimeOrNotAtAll(answeredAfter delay: Double) async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true,
      status: .notDetermined)
    let (center, clock, due) = (harness.center, harness.clock, Self.asr.time)
    center.beforeCall = { [unowned center] call in
      guard call == .requestAuthorization else { return }
      center.beforeCall = nil
      await MainActor.run {
        clock.now = due.adding(seconds: 0.2)
        clock.fireLate()
        clock.now = due.adding(seconds: delay)
      }
    }

    await harness.update()

    let identifier = Self.identifier(.asr, .atTime)
    #expect(harness.center.posted.map(\.identifier) == (delay == 60 ? [identifier] : []))
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// What happens while Salah reads the Time Sensitive setting, just before it posts an alert.
  nonisolated enum LastMoment: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case nothing, quits, switchesTheAlertOff, changesTheLanguage

    var testDescription: String { rawValue }
  }

  /// A posted alert follows the last moment: nothing after Quit Salah or for an alert that's
  /// switched off, and the latest wording.
  @Test(arguments: LastMoment.allCases)
  func whatSalahPostsFollowsTheLastMoment(_ moment: LastMoment) async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .system)], othersOff: true,
      rejectCalendarAdds: true)
    await harness.update()
    let (center, coordinator, preferences) = (
      harness.center, harness.coordinator, harness.preferences
    )
    var quit: Task<Void, Never>?
    center.beforeCall = { [unowned center] call in
      guard call == .timeSensitiveSetting else { return }
      center.beforeCall = nil
      await MainActor.run {
        switch moment {
        case .nothing: break
        case .quits: quit = Task { await coordinator.withdraw() }
        case .switchesTheAlertOff:
          preferences.setConfig(.off, for: .asr)
          coordinator.update(schedule: Fixture.schedule())
        case .changesTheLanguage: preferences.appLanguage = .arabic
        }
      }
      // Lets Quit start.
      for _ in 0..<10 { await Task.yield() }
    }

    await harness.fire()
    await quit?.value

    let titles: [String] =
      switch moment {
      case .nothing: ["Asr"]
      case .quits, .switchesTheAlertOff: []
      case .changesTheLanguage: ["العصر"]
      }
    #expect(harness.center.posted.map(\.content.title) == titles)
  }

  /// While Salah waits for macOS with one alert, another can come due that only Salah can post:
  /// here a reminder that macOS has lost. It comes on time.
  @Test func aWaitForMacOSHoldsUpNoOtherAlert() async {
    let harness = Harness(
      now: Fixture.date(18, 0),
      settings: [.maghrib: .alert(sound: .adhan2), .isha: .alert(false, before: 88)],
      othersOff: true)
    let reminder = Self.identifier(.isha, .before)
    harness.center.afterCalendarAdd = { [unowned center = harness.center] added in
      if added == reminder { center.dropPending(reminder) }
    }
    await harness.update()
    let due = Fixture.time(.isha).adding(minutes: -88)
    harness.looks.during(1) {
      harness.clock.now = due.adding(seconds: 0.2)
      harness.clock.fireLate()
      await Self.wait { !harness.center.posted.isEmpty }
      #expect(harness.center.posted.map(\.identifier) == [reminder])
    }

    // Too early for the reminder: Salah reports an alert up to 1.5 seconds before its time.
    await harness.wake(at: due.adding(seconds: -2))

    #expect(harness.looks.count == Self.pausesToPosting)
    #expect(
      harness.center.posted.map(\.identifier) == [reminder, Self.identifier(.maghrib, .atTime)])
  }

  /// A late report with no wake after it, as the minute timer's `resync()` makes after the
  /// alert's timer was held up, replans. If macOS never begins to deliver the alert, Salah
  /// posts the banner itself.
  @Test func aLateReportWithoutAWakePostsTheBanner() async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)

    harness.clock.now = Self.asr.time.adding(seconds: 120)
    harness.coordinator.resync()
    await harness.settle()

    #expect(harness.center.posted.map(\.identifier) == [identifier])
    #expect(!harness.pendingIdentifiers.contains(identifier))
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// A report within `onTimeReportDelay` of the fire date is on time: no replan, and the
  /// request stays pending for the system to deliver, so the app posts nothing.
  @Test func anOnTimeReportLeavesTheRequestToTheSystem() async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)

    harness.clock.now = Self.asr.time.adding(seconds: 0.9)
    harness.clock.fireLate()
    await harness.settle()

    #expect(harness.center.posted.isEmpty)
    #expect(harness.pendingIdentifiers.contains(identifier))
    #expect(harness.looks.count == 0)
    #expect(harness.audio.plays.map(\.request.resource.url) == [Self.adhan2])
  }

  /// A clock set back past an alert that already fired doesn't request it again, so the
  /// system doesn't deliver it twice; the next day's alert stays planned.
  ///
  /// Regression: the plan came from the schedule alone, so the fired alert, in the future
  /// again, was requested anew.
  @Test func aClockSetBackDoesntRequestAFiredAlertAgain() async {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let today = Self.identifier(.asr, .atTime)
    await harness.fire()
    #expect(harness.audio.plays.count == 1)
    // The system delivered it.
    harness.center.dropPending(today)

    await harness.wake(at: Self.asr.time.adding(minutes: -20))
    #expect(!harness.pendingIdentifiers.contains(today))
    #expect(harness.pendingIdentifiers.contains(Self.identifier(.asr, .atTime, dayOffset: 1)))
    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.count == 1)
  }

  // MARK: - Reminders beyond the plan

  /// With every kind on for every prayer, the plan leaves out reminders beyond its two-day
  /// window; the engine still reports one when it comes due, on time or late, and the
  /// coordinator posts it at once and plays its sound.
  @Test(arguments: [1.0, 30])
  func remindersThePlanLeavesOutStillComeDue(lateness: Double) async throws {
    let everything = PrayerNotificationConfig.alert(
      sound: .adhan, before: 10, beforeSound: .adhan2, after: 5, afterSound: .system)
    let settings = Dictionary(uniqueKeysWithValues: PrayerKind.allCases.map { ($0, everything) })
    let harness = Harness(now: Fixture.date(13, 0), settings: settings)
    let report = try #require(await harness.update())

    let reminder = try #require(
      harness.coordinator.alertSchedule?.alerts.first {
        $0.id.requestIdentifier(prefix: PrayerAlertCoordinator.identifierPrefix)
          == Self.identifier(.asr, .before, dayOffset: 3)
      })
    #expect(harness.center.pending.count == 60)
    #expect(!harness.pendingIdentifiers.contains(Self.identifier(.asr, .before, dayOffset: 3)))
    #expect(!report.confirmed.contains(reminder.occurrenceID))

    harness.clock.now = reminder.fireDate.adding(seconds: lateness)
    harness.coordinator.resync()
    await harness.settle()
    let posted = try #require(harness.center.posted.first)
    #expect(harness.looks.count == 0, "macOS never had it, so there's nothing to wait for")
    #expect(harness.center.posted.count == 1)
    #expect(posted.identifier == Self.identifier(.asr, .before, dayOffset: 3))
    #expect(posted.trigger == nil)
    let play = try #require(harness.audio.plays.first)
    #expect(harness.audio.plays.count == 1)
    #expect(play.request.resource.url == Self.adhan2)
    #expect(play.request.context.slot == .preReminder)
    #expect(play.request.context.event == Fixture.event(.asr, dayOffset: 3))
  }

  // MARK: - Changed times

  /// When Isha's time changes, its request keeps its identifier with the new trigger: it's
  /// added again, replacing the old one, without being removed first.
  @Test func changedTimesKeepTheirIdentifiers() async throws {
    let harness = Harness(now: Fixture.date(13, 0))
    await harness.update()
    let isha = Self.identifier(.isha, .atTime)
    let identifiers = harness.pendingIdentifiers
    let old = try #require(harness.center.pendingRequest(isha))
    #expect(Self.fireDate(of: old) == Fixture.time(.isha))

    harness.center.forgetCalls()
    await harness.update(Fixture.schedule(ishaAdjustment: 5))
    let new = try #require(harness.center.pendingRequest(isha))
    #expect(Self.fireDate(of: new) == Fixture.time(.isha).adding(minutes: 5))
    #expect(Set(harness.pendingIdentifiers) == Set(identifiers))
    let calls = harness.center.calls
    #expect(calls.contains(.add(isha)))
    #expect(
      !calls.contains {
        if case .removePending(let removed) = $0 { return removed.contains(isha) }
        return false
      })
    // Asr didn't change, so its request wasn't touched.
    #expect(!calls.contains(.add(Self.identifier(.asr, .atTime))))
  }

  // MARK: - The delegate

  /// The coordinator makes itself the delegate of the center it holds.
  @Test func becomesTheCentersDelegate() {
    let harness = Harness(now: Fixture.date(13, 0))
    #expect(harness.center.delegate === harness.coordinator)
  }

  /// Only Salah's prayer alerts count as its own: a tap on another notification is
  /// ignored. (`UNNotification` and `UNNotificationResponse` can't be built in a test,
  /// so the delegate methods themselves aren't driven here.)
  @Test func recognizesOnlyItsOwnPrayerAlerts() {
    #expect(PrayerAlertCoordinator.isPrayerAlert(Self.identifier(.asr, .atTime)))
    #expect(PrayerAlertCoordinator.isPrayerAlert(Self.identifier(.fajr, .after, dayOffset: 5)))
    #expect(
      !PrayerAlertCoordinator.isPrayerAlert("com.omarkhaled.salah.other/2026-06-02/asr/atTime")
    )
    #expect(!PrayerAlertCoordinator.isPrayerAlert("com.example.prayers/2026-06-02/asr/atTime"))
    #expect(
      !PrayerAlertCoordinator.isPrayerAlert("com.omarkhaled.salah.prayers/2026-06-02/asr"))
    #expect(!PrayerAlertCoordinator.isPrayerAlert("salah.prayer.asr.prayerTime.1780400100"))
    #expect(!PrayerAlertCoordinator.isPrayerAlert(""))
  }

  /// Tapping a prayer alert while nothing plays opens Today, and stops nothing; the
  /// notification leaves Notification Center.
  @Test func tappingAnAlertWhileNothingPlaysOpensToday() async {
    let harness = Harness(now: Fixture.date(13, 0))
    harness.audio.isPlaying = false
    let identifier = Self.identifier(.maghrib, .atTime)

    await harness.coordinator.didTapAlert(identifier)

    #expect(harness.todayOpenCount == 1)
    #expect(harness.audio.stopCount == 0)
    #expect(harness.center.calls.contains(.removeDelivered([identifier])))
  }

  /// Tapping a prayer alert while its adhan plays stops it, and doesn't open the window.
  @Test func tappingAnAlertWhileItsAdhanPlaysStopsIt() async {
    let harness = Harness(now: Fixture.date(13, 0))
    harness.audio.isPlaying = true
    let identifier = Self.identifier(.maghrib, .atTime)

    await harness.coordinator.didTapAlert(identifier)

    #expect(harness.audio.stopCount == 1)
    #expect(harness.todayOpenCount == 0)
    #expect(harness.center.calls.contains(.removeDelivered([identifier])))
  }

  /// After Quit Salah, a tap neither opens the window nor reaches the center.
  @Test func tappingAnAlertAfterQuitSalahDoesNothing() async {
    let harness = Harness(now: Fixture.date(13, 0))
    await harness.coordinator.withdraw()
    harness.center.forgetCalls()

    await harness.coordinator.didTapAlert(Self.identifier(.maghrib, .atTime))

    #expect(harness.todayOpenCount == 0)
    #expect(harness.audio.stopCount == 0)
    #expect(harness.center.calls.isEmpty)
  }

  /// The app's player counts as playing for every sound it plays, and not while idle.
  @Test func theAppsPlayerPlaysWhileItsStateIsPlaying() {
    let player = AudioPlaybackController()
    #expect(!player.isPlaying)
    player.state = .playing(
      AudioPlaybackContext(source: .prayerAlert, slot: .alert, event: Self.asr))
    #expect(player.isPlaying)
    player.state = .playing(AudioPlaybackContext(source: .dua, slot: .alert, event: Self.asr))
    #expect(player.isPlaying)
    player.state = .idle
    #expect(!player.isPlaying)
  }

  /// The bodies are looked up in the app's locale when Salah ships its language, digits
  /// included, and in English otherwise, so an unshipped system language doesn't give
  /// the English fallback its plural rules ("1 minutes").
  @Test func bodiesFallBackToEnglishForALanguageSalahDoesntShip() {
    let arabic = AppLanguage.arabic.locale
    #expect(PrayerAlertContent.bodyLocale(for: arabic) == arabic)
    let canadianFrench = Locale(identifier: "fr-CA")
    #expect(PrayerAlertContent.bodyLocale(for: canadianFrench) == canadianFrench)
    #expect(PrayerAlertContent.bodyLocale(for: Locale(identifier: "zh-Hans-CN")).identifier == "en")
    #expect(PrayerAlertContent.bodyLocale(for: Locale(identifier: "ja")).identifier == "en")
  }

  // MARK: - The fake center

  /// The fake holds its delegate weakly, as the real center does.
  @Test func fakeCenterHoldsItsDelegateWeakly() {
    let center = FakeNotificationCenter()
    var delegate: DelegateProbe? = DelegateProbe()
    center.delegate = delegate
    #expect(center.delegate != nil)
    delegate = nil
    #expect(center.delegate == nil)
  }

  /// Adding a request whose identifier is pending replaces it; a request without a
  /// trigger is delivered at once, dated at the shared instant, and never pending.
  @Test func fakeCenterReplacesAndDeliversAsTheRealOneDoes() async throws {
    let time = TestInstant(Fixture.date(13, 0))
    let center = FakeNotificationCenter(time: time)
    let first = UNMutableNotificationContent()
    first.title = "first"
    let second = UNMutableNotificationContent()
    second.title = "second"
    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)
    try await center.add(UNNotificationRequest(identifier: "a", content: first, trigger: trigger))
    try await center.add(UNNotificationRequest(identifier: "a", content: second, trigger: trigger))
    #expect(center.pending.map(\.content.title) == ["second"])

    try await center.add(UNNotificationRequest(identifier: "b", content: first, trigger: nil))
    #expect(center.pending.map(\.identifier) == ["a"])
    #expect(center.posted.map(\.identifier) == ["b"])
    #expect(center.delivered == [DeliveredNotificationRecord(identifier: "b", date: time.value)])
  }

  /// What macOS keeps of a request: no relevance score, no target content identifier, and Time
  /// Sensitive only for an app that may send it. `kept` says how much of that is measured.
  @Test(arguments: [UNNotificationSetting.enabled, .disabled, .notSupported])
  func fakeCenterKeepsWhatMacOSKeeps(timeSensitive: UNNotificationSetting) async throws {
    let center = FakeNotificationCenter(timeSensitive: timeSensitive)
    let asked: [(level: UNNotificationInterruptionLevel, kept: UNNotificationInterruptionLevel)] = [
      (.passive, .passive), (.active, .active),
      (.timeSensitive, timeSensitive == .enabled ? .timeSensitive : .active),
      (.critical, .active),
    ]
    for (level, kept) in asked {
      for score in [0, 0.5, 0.7, 1] {
        let content = UNMutableNotificationContent()
        content.title = "Fajr"
        content.interruptionLevel = level
        content.relevanceScore = score
        content.targetContentIdentifier = "today"
        content.filterCriteria = "prayers"
        content.badge = 3
        try await center.add(
          UNNotificationRequest(
            identifier: "a", content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)))
        let found = try #require(center.pendingRequest("a")).content
        #expect(found.interruptionLevel == kept)
        #expect(found.relevanceScore == 0)
        #expect(found.targetContentIdentifier == nil)
        #expect(found.title == "Fajr")
        #expect(found.filterCriteria == "prayers")
        #expect(found.badge == 3)
      }
    }
  }

  /// A request whose time has passed is delivered at once, dated now, as macOS does.
  @Test func fakeCenterDeliversAPastRequestAtOnce() async throws {
    let time = TestInstant(Fixture.date(13, 0))
    let center = FakeNotificationCenter(time: time)
    for (identifier, minute) in [("past", -1.0), ("now", 0), ("ahead", 1)] {
      var components = Fixture.calendar.dateComponents(
        [.year, .month, .day, .hour, .minute, .second], from: time.value.adding(minutes: minute))
      components.calendar = Fixture.calendar
      components.timeZone = Fixture.timeZone
      try await center.add(
        UNNotificationRequest(
          identifier: identifier, content: UNMutableNotificationContent(),
          trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)))
    }
    #expect(center.pending.map(\.identifier) == ["ahead"])
    #expect(
      center.delivered
        == ["past", "now"].map { DeliveredNotificationRecord(identifier: $0, date: time.value) })
  }

  /// A notification that's posted while one with its identifier is on its way cancels both, as on
  /// macOS 27.3. Before and after that, one of them is listed.
  @Test(arguments: DeliveryStage.allCases)
  func fakeCenterDropsBothWhenOneIsPostedDuringTheOthersDelivery(_ stage: DeliveryStage)
    async throws
  {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let (identifier, center) = (Self.identifier(.asr, .atTime), harness.center)
    stage.reach(identifier, in: center)

    try await center.add(
      UNNotificationRequest(
        identifier: identifier, content: UNMutableNotificationContent(), trigger: nil))
    center.finishDelivery(identifier)

    #expect(center.pendingRequest(identifier) == nil)
    #expect(center.delivered.map(\.identifier) == (stage == .inNeitherList ? [] : [identifier]))
  }

  /// Adding a request for a later time cancels a running delivery too, and then comes at its time.
  /// Withdrawing the request doesn't stop the delivery.
  @Test(arguments: [true, false])
  func fakeCenterCancelsADeliveryForALaterRequestOnly(adds: Bool) async throws {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true)
    await harness.update()
    let (identifier, center) = (Self.identifier(.asr, .atTime), harness.center)
    let request = try #require(center.pendingRequest(identifier))
    center.beginDelivery(identifier)

    if adds {
      try await center.add(request)
    } else {
      await center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }
    center.finishDelivery(identifier)

    #expect(center.delivered.map(\.identifier) == (adds ? [] : [identifier]))
    #expect((center.pendingRequest(identifier) != nil) == adds)
  }

  // MARK: - Confirmation

  /// Salah asks only for what macOS keeps, so macOS gives every scheduled alert back as it
  /// was asked for: all of them are confirmed, and the next refresh adds and removes
  /// nothing. That holds with Time Sensitive on, switched off in System Settings, and not
  /// supported.
  ///
  /// Regression (https://github.com/salah-kit/Salah/issues/43): with Time Sensitive on,
  /// Salah asked for relevance scores, which macOS doesn't keep. None of its 60 alerts was
  /// ever confirmed, and every refresh added all of them again.
  @Test(arguments: [UNNotificationSetting.enabled, .disabled, .notSupported])
  func macOSConfirmsEveryAlertAndTheNextRefreshAddsNothing(
    timeSensitive: UNNotificationSetting
  ) async throws {
    let harness = Harness(
      now: Fixture.date(13, 0),
      settings: [
        .maghrib: .alert(before: 10, beforeSound: .system, after: 5, afterSound: .adhan2),
        .isha: .alert(sound: .none),
      ],
      timeSensitive: timeSensitive)
    let first = try #require(await harness.update())
    #expect(first.confirmed.count == 60)
    #expect(first.failures.isEmpty)
    for request in harness.center.pending {
      let breaksThrough = timeSensitive == .enabled && request.identifier.hasSuffix("/atTime")
      #expect(request.content.interruptionLevel == (breaksThrough ? .timeSensitive : .active))
    }

    harness.center.forgetCalls()
    let second = try #require(await harness.update())
    #expect(second.confirmed.count == 60)
    #expect(second.failures.isEmpty)
    #expect(harness.addedIdentifiers.isEmpty)
    #expect(harness.removedPendingIdentifiers.isEmpty)
  }

  /// Switching Time Sensitive off or on in System Settings changes the level of the at-time
  /// alerts. The next refresh replaces those once and leaves the reminders alone.
  @Test func switchingTimeSensitiveReplacesTheAtTimeAlertsOnce() async throws {
    let harness = Harness(
      now: Fixture.date(13, 0), settings: [.maghrib: .alert(before: 10, after: 5)])
    await harness.update()
    let atTime = Set(harness.pendingIdentifiers.filter { $0.hasSuffix("/atTime") })
    #expect(atTime.count < harness.pendingIdentifiers.count)

    for setting in [UNNotificationSetting.disabled, .enabled] {
      harness.center.timeSensitive = setting
      harness.center.forgetCalls()
      let report = try #require(await harness.update())
      #expect(report.failures.isEmpty)
      #expect(Set(harness.addedIdentifiers) == atTime)
      #expect(harness.removedPendingIdentifiers.isEmpty)

      harness.center.forgetCalls()
      await harness.update()
      #expect(harness.addedIdentifiers.isEmpty)
    }
  }

  /// A refresh can see Time Sensitive switched while macOS delivers an alert that Salah has
  /// already handled. Only the level differs from what Salah would ask for now, so the
  /// request stays: withdrawing it would lose the alert.
  @Test(arguments: [UNNotificationSetting.enabled, .disabled])
  func switchingTimeSensitiveKeepsTheAlertBeingDelivered(
    timeSensitive: UNNotificationSetting
  ) async throws {
    let harness = Harness(
      now: Fixture.date(15, 0), settings: [.asr: .alert(sound: .adhan2)], othersOff: true,
      timeSensitive: timeSensitive)
    await harness.update()
    let identifier = Self.identifier(.asr, .atTime)
    let original = try #require(harness.center.pendingRequest(identifier))
    harness.clock.now = Self.asr.time.adding(seconds: 0.3)
    harness.clock.fireLate()
    await harness.settle()
    harness.center.forgetCalls()

    harness.center.timeSensitive = timeSensitive == .enabled ? .disabled : .enabled
    await harness.update()

    #expect(harness.center.pendingRequest(identifier) === original)
    #expect(!harness.removedPendingIdentifiers.contains(identifier))
    #expect(!harness.addedIdentifiers.contains(identifier))
    #expect(harness.center.posted.isEmpty)
    #expect(harness.audio.plays.count == 1)
  }

  /// When macOS gives back scheduled alerts changed, the log says how many, and names the field,
  /// so that one look finds the cause.
  @Test(arguments: ContentField.allCases)
  func theLogNamesTheFieldMacOSChanges(_ field: ContentField) async throws {
    let harness = Harness(now: Fixture.date(13, 0))
    harness.macOSChanges { field.change($0) }

    let report = try #require(await harness.update())

    #expect(report.confirmed.isEmpty)
    #expect(
      harness.coordinator.unconfirmed
        == UnconfirmedAlerts(count: 60, total: 60, changed: [field.rawValue], missing: 0))
    #expect(
      harness.coordinator.unconfirmed?.description
        == "60 of 60 scheduled alerts aren't confirmed: changed=\(field) missing=0")
  }

  /// The same when macOS changes the trigger, or doesn't list an alert it accepted.
  @Test func theLogNamesAChangedTriggerAndMissingAlerts() async {
    let harness = Harness(now: Fixture.date(13, 0))
    let (asr, isha) = (Self.identifier(.asr, .atTime), Self.identifier(.isha, .atTime))
    harness.center.afterCalendarAdd = { [unowned center = harness.center] added in
      if added == asr { center.dropPending(asr) }
      if added == isha {
        center.changePending(
          isha, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)
        ) { $0.badge = 1 }
      }
    }

    await harness.update()

    #expect(
      harness.coordinator.unconfirmed?.description
        == "2 of 60 scheduled alerts aren't confirmed: changed=badge,trigger missing=1")
  }

  /// The log names what macOS changes in the requests it has now, not in those a refresh replaced.
  @Test func theLogFollowsTheLatestRequests() async {
    let harness = Harness(now: Fixture.date(13, 0))
    harness.macOSChanges { $0.body = "Changed" }
    await harness.update()
    #expect(harness.coordinator.unconfirmed?.changed == ["body"])

    harness.macOSChanges { $0.title = "Changed" }
    await harness.update()

    #expect(harness.coordinator.unconfirmed?.changed == ["title"])
  }

  /// The log has nothing to say when macOS confirms every alert, when notifications aren't
  /// allowed, and when macOS turns an alert away, which has a line of its own. It's silent again
  /// once macOS confirms the alerts.
  @Test func theLogIsSilentWithoutUnconfirmedAlerts() async throws {
    let confirmed = Harness(now: Fixture.date(13, 0))
    await confirmed.update()
    #expect(confirmed.coordinator.unconfirmed == nil)

    let denied = Harness(now: Fixture.date(13, 0), status: .denied)
    let report = try #require(await denied.update())
    #expect(report.failures.count == 60)
    #expect(denied.coordinator.unconfirmed == nil)

    let rejected = Harness(now: Fixture.date(13, 0), rejectCalendarAdds: true)
    await rejected.update()
    #expect(rejected.coordinator.unconfirmed == nil)

    let recovering = Harness(now: Fixture.date(13, 0))
    recovering.macOSChanges { $0.subtitle = "" }
    await recovering.update()
    #expect(recovering.coordinator.unconfirmed != nil)
    recovering.center.afterCalendarAdd = nil
    await recovering.update()
    #expect(recovering.coordinator.unconfirmed == nil)
  }

  /// A delegate that does nothing, for the fake center's weak reference.
  nonisolated final class DelegateProbe: NSObject, UNUserNotificationCenterDelegate {}
}
