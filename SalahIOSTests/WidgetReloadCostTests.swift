import Foundation
import SalahCalculation
import SalahCore
import SalahTimes
import SalahUI
import SalahWidgets
import SwiftUI
import Testing
import WidgetKit

/// What one reload of Salah's widget costs.
///
/// Every size is one widget kind, so WidgetKit reloads all the placed ones together: one
/// process draws every entry of every size, several times over, before it finishes. iOS records
/// an extension that keeps a processor busy for 16 seconds out of 20, and a phone's efficiency
/// cores draw about a third as fast as its others. What Salah controls is how many entries that
/// work is multiplied by.
@Suite("iOS widget reload cost")
struct WidgetReloadCostTests {
  /// The most times iOS 27 drew one entry of each size: light and dark, in full color and tinted,
  /// on the Home Screen; dimmed or not, locked or not, and in full color and vibrant on the Lock
  /// Screen, which draws the inline size at two widths.
  nonisolated static let drawingsPerEntry: [WidgetFamily: Int] = [
    .systemSmall: 4, .systemMedium: 4, .systemLarge: 4, .systemExtraLarge: 4,
    .accessoryInline: 12, .accessoryCircular: 8, .accessoryRectangular: 8,
  ]

  /// The most drawings one reload may take with every size placed. One costs 80 million
  /// instructions on average, and an iPhone 13's efficiency cores manage 42 billion in the
  /// 16 seconds iOS allows. This leaves a sixth of them for everything else.
  nonisolated static let drawingBudget = 440

  nonisolated static let places: [PrayerLocation] = [
    ("Cairo", 30.0444, 31.2357, "Africa/Cairo", "EG"),
    ("London", 51.5074, -0.1278, "Europe/London", "GB"),
    ("Jakarta", -6.2088, 106.8456, "Asia/Jakarta", "ID"),
  ].map { name, latitude, longitude, zone, country in
    PrayerLocation(
      latitude: latitude, longitude: longitude, timeZone: TimeZone(identifier: zone) ?? .gmt,
      countryCode: country, name: name)
  }

  nonisolated static func settings(at place: PrayerLocation) throws -> SalahSettings {
    var preferences = IOSPreferences()
    preferences.location = place
    return try #require(preferences.mirror)
  }

  /// Moments through a day of June and a day of December, before and after every prayer.
  nonisolated static let moments: [Date] = [1_780_272_000, 1_796_860_800].flatMap { start in
    stride(from: 0, to: 86_400, by: 97 * 60).map {
      Date(timeIntervalSince1970: TimeInterval(start + $0))
    }
  }

  /// The entries each size plans at one moment, multiplied by how often WidgetKit draws them.
  static func drawings(settings: SalahSettings?, session: IOSPlaybackSession?, now: Date) -> Int {
    var planned: [(cadence: SalahWidgetTimeline.Cadence, entries: Int)] = []
    return drawingsPerEntry.reduce(0) { total, size in
      let cadence = IOSPrayerWidgetProvider.cadence(for: size.key)
      if let known = planned.first(where: { $0.cadence == cadence }) {
        return total + known.entries * size.value
      }
      let entries = IOSSurfaceTimeline.make(
        settings: settings, session: session, now: now, cadence: cadence
      ).entries.count
      planned.append((cadence, entries))
      return total + entries * size.value
    }
  }

  @Test(arguments: places)
  func aReloadOfEverySizeStaysInsideItsBudget(place: PrayerLocation) throws {
    let settings = try Self.settings(at: place)
    let most = try #require(
      Self.moments.map { Self.drawings(settings: settings, session: nil, now: $0) }.max())
    #expect(most <= Self.drawingBudget)
  }

  /// The Stop face, and the schedule after it, cost no more than the schedule alone.
  @Test(arguments: [90, IOSPlaybackSession.maximumDuration])
  func aReloadWhilePlayingStaysInsideItsBudget(duration: TimeInterval) throws {
    let settings = try Self.settings(at: Self.places[0])
    let costs = try Self.moments.map { now in
      let focus = try #require(
        SalahDisplay(date: now, settings: settings, schedule: settings.schedule).focus)
      let session = IOSPlaybackSession(
        playback: SalahPlayback(event: focus.event, slot: .alert), startedAt: now,
        duration: duration)
      return Self.drawings(settings: settings, session: session, now: now)
    }
    let most = try #require(costs.max())
    #expect(most <= Self.drawingBudget)
  }

  /// Before setup there's one entry, however many sizes are placed.
  @Test func theSetupFaceIsOneEntry() {
    #expect(
      Self.drawings(settings: nil, session: nil, now: Self.moments[0])
        == Self.drawingsPerEntry.values.reduce(0, +))
  }

  /// Everything the app publishes besides the coordinates, and whether a face shows it.
  nonisolated enum Change: String, CaseIterable, Sendable {
    case place, timeZone, calculation, language, deviceLanguage, appearance, sky, silentMode
    case hijriDate, alert, jumuahAlert

    var isShown: Bool { self != .alert && self != .jumuahAlert }

    func apply(to settings: inout SalahSettings) {
      switch self {
      case .place: settings.location.name = "Giza"
      case .timeZone: settings.location.timeZone = .gmt
      case .calculation: settings.calculation.parameters.madhab = .hanafi
      case .language: settings.language = .arabic
      case .deviceLanguage: settings.preferredLanguageIdentifier = "fr"
      case .appearance: settings.appearance = .dark
      case .sky: settings.followsTimeOfDay.toggle()
      case .silentMode: settings.silentMode.toggle()
      case .hijriDate: settings.hijriOffset += 1
      case .alert: settings.alerts[.asr] = PrayerAlerts(alert: true, beforeMinutes: 25)
      case .jumuahAlert: settings.jumuahAlerts = PrayerAlerts(alert: true, beforeMinutes: 25)
      }
    }
  }

  /// A reload draws every placed size again, so a change that no face shows asks for none.
  @Test(arguments: Change.allCases) @MainActor
  func aChangeReloadsTheWidgetWhereAFaceShowsIt(change: Change) throws {
    let widget = PlacedWidget()
    var settings = try Self.settings(at: Self.places[0])
    widget.published = settings
    change.apply(to: &settings)
    try #require(widget.published != settings)
    try IOSWidgetPublisher(system: widget.system).publish(settings, at: Self.moments[0])
    #expect(widget.published == settings)
    #expect(widget.reloads == (change.isShown ? 1 : 0))
  }

  /// A location fix never lands on the same coordinates twice, and the times are whole minutes. So
  /// a move counts when it changes a time, however short it is, and otherwise it doesn't.
  @Test(arguments: places) @MainActor
  func aMoveReloadsTheWidgetWhenItChangesATime(place: PrayerLocation) throws {
    let start = try Self.settings(at: place)
    // 30 August, when some of these moves change nothing before the day after tomorrow.
    let now = Date(timeIntervalSince1970: 1_788_048_000)
    let times = try Self.times(start, from: now)
    var outcomes: Set<Bool> = []
    for step in 1...40 {
      let widget = PlacedWidget()
      widget.published = start
      var moved = start
      // About 200 meters, and a third of a second, with each step.
      moved.location.longitude += Double(step) * 0.002
      try IOSWidgetPublisher(system: widget.system).publish(moved, at: now)
      #expect(widget.published == moved)
      let changesATime = try Self.times(moved, from: now) != times
      #expect(widget.reloads == (changesATime ? 1 : 0), "Step \(step)")
      outcomes.insert(changesATime)
    }
    #expect(outcomes == [false, true])
  }

  /// What the faces can list before the next timeline: three days of times, as they write them.
  private static func times(_ settings: SalahSettings, from now: Date) throws -> [[String]] {
    try (0..<3).map { day in
      let display = SalahDisplay(
        date: now.addingTimeInterval(Double(day) * 86_400), settings: settings,
        schedule: settings.schedule)
      return try #require(display.listedDay).events.map(display.timeText(of:))
    }
  }
}

/// What the widget shows while iOS doesn't reload it. It reloads when it sees fit, and at night
/// or in Low Power Mode that can be hours after it was asked. These plan thousands of timelines,
/// so they run beside each other.
@Suite("iOS widget without a reload")
nonisolated struct WidgetWithoutReloadTests {
  /// What a size shows, and how long it's promised to stay right by itself. It's written down here
  /// and not read from the size's cadence, which would agree with anything.
  struct Promise: Sendable {
    let family: WidgetFamily
    let hours: Double
    /// The day's date and times, which turn over at midnight.
    let listsDay: Bool
    /// The last minutes before a prayer.
    let showsApproach: Bool

    var cadence: SalahWidgetTimeline.Cadence {
      IOSPrayerWidgetProvider.cadence(for: family)
    }
    /// Every size counts up after a prayer.
    var policy: StatePolicy {
      StatePolicy(
        approaching: showsApproach ? SalahDisplay.policy.approaching : .zero,
        justStarted: SalahDisplay.policy.justStarted)
    }
  }

  static let promises = [
    Promise(family: .systemSmall, hours: 15, listsDay: true, showsApproach: true),
    Promise(family: .systemExtraLarge, hours: 14, listsDay: true, showsApproach: true),
    Promise(family: .accessoryRectangular, hours: 12, listsDay: false, showsApproach: false),
  ]

  /// Every fifth day of a year, at a time of day that moves through all of them.
  static let moments: [Date] = stride(from: 0, to: 365, by: 5).map { day in
    let seconds: Int = 1_780_272_000 + day * 86_400 + (day * 12_929) % 86_400
    return Date(timeIntervalSince1970: TimeInterval(seconds))
  }

  @Test func sizesThatShowTheSameKeepTheSamePromise() {
    for (family, like) in [
      (WidgetFamily.systemMedium, WidgetFamily.systemSmall), (.systemLarge, .systemSmall),
      (.accessoryInline, .accessoryRectangular), (.accessoryCircular, .accessoryRectangular),
    ] {
      #expect(
        IOSPrayerWidgetProvider.cadence(for: family) == IOSPrayerWidgetProvider.cadence(for: like))
    }
  }

  @Test(arguments: WidgetReloadCostTests.places)
  func everySizeStaysRightThroughTheNight(place: PrayerLocation) throws {
    let settings = try WidgetReloadCostTests.settings(at: place)
    let schedule = settings.schedule
    for promise in Self.promises {
      let (family, cadence) = (promise.family, promise.cadence)
      for now in Self.moments {
        let timeline = SalahWidgetTimeline.make(
          settings: settings, playback: nil, now: now, cadence: cadence)
        let end = try #require(timeline.planned).validUntil
        #expect(end.timeIntervalSince(now) >= promise.hours * 3_600, "\(family) at \(now)")
        guard case .after(let reload) = timeline.reload else {
          Issue.record("A timeline without a reload date")
          return
        }
        #expect(end.timeIntervalSince(reload) >= 9 * 3_600, "\(family) at \(now)")
        #expect(timeline.entries.count <= cadence.entryLimit)
        // Whenever someone looks, the newest entry names the prayer that really comes next.
        let shown = timeline.entries.compactMap { entry -> (date: Date, next: PrayerEvent?)? in
          guard case .schedule(let display) = entry.content else { return nil }
          return (entry.date, display.prayerState?.next)
        }
        #expect(shown.count == timeline.entries.count - 1, "Only the last entry is the expired one")
        for (index, entry) in shown.enumerated() {
          let until = index + 1 < shown.count ? shown[index + 1].date : end
          let next = try #require(entry.next)
          #expect(next.time >= until, "\(family) at \(now) still shows \(next.kind) after it began")
          let fresh = schedule.state(
            at: entry.date, through: entry.date.addingTimeInterval(SalahDisplay.lookahead),
            policy: promise.policy)
          #expect(fresh.prayerState?.next == next, "\(family) at \(entry.date)")
        }
        guard promise.listsDay else { continue }
        // The day turns over at midnight too, also where the timeline no longer shows every
        // change.
        for (index, entry) in timeline.entries.dropLast().enumerated() {
          guard case .schedule(let display) = entry.content else { continue }
          let last = timeline.entries[index + 1].date.addingTimeInterval(-1)
          #expect(
            display.listedDay?.day == CivilDay(containing: last, in: place.timeZone),
            "\(family) at \(last), from \(now)")
        }
      }
    }
  }

  /// Until the reload it asks for, a face shows everything: the approach, "Now" and the count-up.
  /// The simpler tail begins there.
  @Test(arguments: WidgetReloadCostTests.places)
  func everyChangeShowsUntilTheReload(place: PrayerLocation) throws {
    let settings = try WidgetReloadCostTests.settings(at: place)
    for promise in Self.promises {
      let cadence = promise.cadence
      for now in Self.moments {
        let timeline = SalahWidgetTimeline.make(
          settings: settings, playback: nil, now: now, cadence: cadence)
        guard case .after(let reload) = timeline.reload else {
          Issue.record("A timeline without a reload date")
          return
        }
        let detailed = try PrayerTimelineBuilder(
          schedule: settings.schedule, policy: promise.policy,
          includeDayBoundaries: promise.listsDay
        ).timeline(from: now).entries
        for change in detailed where change.date < reload {
          let entry = try #require(
            timeline.entries.first { $0.date == change.date },
            "\(promise.family) misses \(change.date)")
          guard case .schedule(let display) = entry.content,
            case .schedule(let state) = change.state
          else {
            Issue.record("A timeline that ends before its reload")
            return
          }
          #expect(display.prayerState?.justStarted == state.prayerState?.justStarted)
          #expect(display.prayerState?.isApproaching == state.prayerState?.isApproaching)
        }
        // So it never begins at a prayer, which it would only count past.
        let first = settings.schedule.state(
          at: reload, through: reload.addingTimeInterval(SalahDisplay.lookahead),
          policy: promise.policy
        ).prayerState
        #expect(
          first?.justStarted == nil && first?.isApproaching == false,
          "\(promise.family) from \(now) asks at \(reload)")
      }
    }
  }

  /// In Luleå, sunrise follows Fajr within a quarter of an hour for three weeks of June. It begins
  /// while the face still counts up from Fajr, and the tail follows all the same.
  @Test func theTailComesAfterEventsCloseTogether() throws {
    let lulea = PrayerLocation(
      latitude: 65.58, longitude: 22.15,
      timeZone: try #require(TimeZone(identifier: "Europe/Stockholm")), countryCode: "SE",
      name: "Luleå")
    let settings = try WidgetReloadCostTests.settings(at: lulea)
    let now = Date(timeIntervalSince1970: 1_781_182_860)  // 11 June 2026, 3:01 PM there
    for promise in Self.promises {
      let timeline = SalahWidgetTimeline.make(
        settings: settings, playback: nil, now: now, cadence: promise.cadence)
      guard case .after(let reload) = timeline.reload else {
        Issue.record("A timeline without a reload date")
        return
      }
      let tail = timeline.entries.filter { $0.date >= reload }
      #expect(tail.first?.date == reload, "\(promise.family) reloads where its tail begins")
      for entry in tail.dropLast() {
        guard case .schedule(let display) = entry.content else { continue }
        let prayers = try #require(display.prayerState)
        #expect(prayers.justStarted == nil && !prayers.isApproaching, "\(entry.date)")
      }
    }
  }

  /// A new setting reloads the widget at any hour of the day, and the timelines that follow last
  /// through a night in which iOS reloads nothing from nine to nine. They also do when the reload
  /// before that night comes four hours late, and falls into it only for this reason.
  ///
  /// Afternoons where the sun sets late are the hardest: everything after it has to fit as well, and
  /// for Hanafis Asr is an hour later. An adhan, or someone who opens Salah, reloads the widget right
  /// after a prayer began, and then the count-up takes an entry too. Vigo lies so far west in its
  /// time zone that some of its tails would end between eight and nine.
  @Test(arguments: [
    WidgetReloadCostTests.places[1],
    place("Madrid", 40.4168, -3.7038, "Europe/Madrid", "ES"),
    place("Paris", 48.8566, 2.3522, "Europe/Paris", "FR"),
    place("Vigo", 42.2406, -8.7207, "Europe/Madrid", "ES"),
  ])
  func anExtraReloadLastsUntilTheMorning(place: PrayerLocation) throws {
    var settings = try WidgetReloadCostTests.settings(at: place)
    settings.calculation.parameters.madhab = .hanafi
    let schedule = settings.schedule
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = place.timeZone
    let morning = DateComponents(hour: 9, minute: 0, second: 0)
    for promise in Self.promises {
      for month in 1...12 {
        let day = CivilDay(year: 2026, month: month, day: 18)
        let prayers = try #require(schedule.day(day).day).events.filter(\.kind.isPrayer)
        let starts =
          stride(from: 9, through: 21, by: 2).map {
            day.start(in: place.timeZone).addingTimeInterval($0 * 3_600)
          } + prayers.map { $0.time.addingTimeInterval(5 * 60) }
        // Two reloads in one afternoon often ask for the same one in the evening.
        var seen: Set<Date> = []
        for start in starts {
          var now = start
          while seen.insert(now).inserted {
            let timeline = try promise.cadence.plan(schedule, from: now)
            try #require(timeline.reloadDate > now)
            for hoursLate in [0.0, 4] {
              var next = timeline.reloadDate.addingTimeInterval(hoursLate * 3_600)
              if !(9..<21).contains(calendar.component(.hour, from: next)) {
                next = try #require(
                  calendar.nextDate(after: next, matching: morning, matchingPolicy: .nextTime))
              }
              #expect(next <= timeline.validUntil, "\(promise.family) made at \(now)")
            }
            now = timeline.reloadDate
            guard (9..<21).contains(calendar.component(.hour, from: now)) else { break }
          }
        }
      }
    }
  }

  /// In some Junes the sky never gets dark enough for Isha and Fajr, and without an adjustment the
  /// schedule doesn't know them, nor what comes next from Maghrib to sunrise. In Tromsø the sun
  /// doesn't set either, and it knows only the time between Dhuhr and Asr. The widget still asks for
  /// a few reloads a day, each later than now. Where a face has no times to show, it gets no entry
  /// but for a new day.
  @Test func aDayWithoutIshaAndFajrTakesFewReloads() throws {
    for place in [
      WidgetReloadCostTests.places[1],
      Self.place("Tromsø", 69.6492, 18.9553, "Europe/Oslo", "NO"),
    ] {
      var settings = try WidgetReloadCostTests.settings(at: place)
      settings.calculation.parameters.highLatitudeRule = .disabled
      for promise in Self.promises {
        let start = CivilDay(year: 2026, month: 6, day: 18).start(in: place.timeZone)
        var now = start
        var reloads = 0
        while now < start.addingTimeInterval(3 * 86_400) {
          let timeline = try promise.cadence.plan(settings.schedule, from: now)
          try #require(timeline.reloadDate > now)
          #expect(timeline.validUntil > timeline.reloadDate)
          for (before, entry) in zip(timeline.entries, timeline.entries.dropFirst().dropLast())
          where !Self.knowsTimes(before) && !Self.knowsTimes(entry) {
            let midnight = CivilDay(containing: entry.date, in: place.timeZone)
              .start(in: place.timeZone)
            #expect(entry.date == midnight, "\(promise.family) from \(now)")
          }
          now = timeline.reloadDate
          reloads += 1
        }
        #expect(
          reloads <= 3 * (promise.family == .systemExtraLarge ? 5 : 2) + 1, "\(promise.family)")
      }
    }
  }

  /// That night in London: a face asks for the next timeline when it stops knowing what comes next.
  /// From then on it asks only once it knows times again, because midnight changes nothing.
  @Test func aNightWithoutKnownTimesTakesOneReload() throws {
    var settings = try WidgetReloadCostTests.settings(at: WidgetReloadCostTests.places[1])
    settings.calculation.parameters.highLatitudeRule = .disabled
    let schedule = settings.schedule
    let today = CivilDay(year: 2026, month: 6, day: 18)
    let maghrib = try #require(schedule.day(today).day?.events.last)
    let sunrise = try #require(schedule.day(today.adding(days: 1)).day?.events.first)
    try #require(maghrib.kind == .maghrib && sunrise.kind == .sunrise)
    for promise in Self.promises {
      let evening = try promise.cadence.plan(
        schedule, from: maghrib.time.addingTimeInterval(-3_600))
      #expect(evening.reloadDate == maghrib.time, "\(promise.family)")
      let night = try promise.cadence.plan(schedule, from: maghrib.time)
      #expect(night.reloadDate > sunrise.time, "\(promise.family)")
    }
  }

  private static func knowsTimes(_ entry: PrayerTimeline.Entry) -> Bool {
    guard case .schedule(let state) = entry.state else { return false }
    return state.prayerState != nil
  }

  static func place(
    _ name: String, _ latitude: Double, _ longitude: Double, _ zone: String, _ country: String
  ) -> PrayerLocation {
    PrayerLocation(
      latitude: latitude, longitude: longitude, timeZone: TimeZone(identifier: zone) ?? .gmt,
      countryCode: country, name: name)
  }

  /// Three days from every other month, first with reloads that come when they're asked for, then
  /// with an iPhone that reloads nothing from nine in the evening to nine in the morning. Each
  /// timeline lasts until the next one comes, and a day takes few of them: each draws every placed
  /// size again.
  @Test(arguments: WidgetReloadCostTests.places, [false, true])
  func aTimelineLastsUntilTheNextOne(place: PrayerLocation, isQuietAtNight: Bool) throws {
    let settings = try WidgetReloadCostTests.settings(at: place)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = place.timeZone
    let morning = DateComponents(hour: 9, minute: 0, second: 0)
    for promise in Self.promises {
      let (family, cadence) = (promise.family, promise.cadence)
      var reloads = 0
      for start in stride(from: 0, to: 72, by: 12).map({ Self.moments[$0] }) {
        var now = start
        while now < start.addingTimeInterval(3 * 86_400) {
          let timeline = SalahWidgetTimeline.make(
            settings: settings, playback: nil, now: now, cadence: cadence)
          guard case .after(var reload) = timeline.reload, reload > now else {
            Issue.record("A timeline without a later reload date")
            return
          }
          if isQuietAtNight, !(9..<21).contains(calendar.component(.hour, from: reload)) {
            reload = try #require(
              calendar.nextDate(after: reload, matching: morning, matchingPolicy: .nextTime))
          }
          let end = try #require(timeline.planned).validUntil
          #expect(reload < end, "\(family) from \(now) has run out before \(reload)")
          now = reload
          reloads += 1
        }
      }
      #expect(reloads <= 18 * (family == .systemExtraLarge ? 5 : 4), "\(family)")
    }
  }
}
