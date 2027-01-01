import Foundation
import SalahCalculation
import SalahCore
import SalahTimes
import SalahWidgets

/// One widget entry: when it starts and what it shows.
nonisolated struct SalahWidgetEntry: Sendable {
  /// What an entry shows.
  enum Content: Sendable {
    /// No settings in the App Group yet: the app hasn't run. The face follows the
    /// device's language, the only one known.
    case setupNeeded
    /// The schedule at the entry's date: the living schedule, the Stop control while
    /// something plays, or the unavailable face when the schedule knows nothing.
    case schedule(SalahDisplay)
    /// The timeline ran out before WidgetKit asked for a new one: the times need
    /// refreshing, so no countdown shows.
    case expired(SalahSettings)
  }

  var date: Date
  var content: Content
  /// The moment an example entry's timers stand still at; `nil` for a live entry, whose
  /// timers run. The widget gallery's sample shows one fixed moment whenever it's drawn.
  var stillAt: Date?

  init(date: Date, content: Content, stillAt: Date? = nil) {
    self.date = date
    self.content = content
    self.stillAt = stillAt
  }
}

/// The widget's timeline, as plain values a test can inspect: a pure function of the
/// settings, what's playing and the moment, run by the extension's provider and by the
/// tests with a fixed clock.
nonisolated struct SalahWidgetTimeline: Sendable {
  /// When to ask for the next timeline.
  enum Reload: Equatable, Sendable {
    /// Only when the app asks, after it saves its first settings.
    case never
    /// At this date.
    case after(Date)
  }

  /// Salah's static countdown cadence: an entry every minute within 15 minutes of each
  /// prayer (its imminent and count-up windows), and every five minutes elsewhere.
  static let strategy = RefreshStrategy.steps(
    fine: .seconds(60), coarse: .seconds(5 * 60), window: .seconds(15 * 60))

  /// WidgetKit archives the entries for every installed size before publishing a
  /// replacement. Bound that work so an interactive refresh reaches the display
  /// promptly; the builder ends at the first omitted change and reloads halfway.
  static let entryLimit = 48

  /// What a timeline shows when, and how many entries it may hold.
  ///
  /// WidgetKit draws every entry of every placed size before it shows the first: up to four times
  /// each on the Home Screen, twelve on the Lock Screen and two dozen on the watch, one after
  /// another in one process. iOS records an extension that keeps a processor busy for 16 seconds
  /// out of 20. So the entry count is both what a person waits for after adding a widget or
  /// changing a setting and what the battery pays for.
  ///
  /// The system also reloads when it sees fit, which can be hours after it was asked, and at night
  /// perhaps not at all. So a timeline has two parts. The first shows every change of the face, and
  /// the system is asked for the next timeline where it ends. The tail after it has one entry for
  /// each event that begins and each new day, so the name, the time, the countdown and the list
  /// stay right for at least nine hours more, and until nine in the morning where the system was
  /// asked at five in the afternoon or later. It leaves out a prayer's approach, the count-up after
  /// it and the sun's steps. Only in the far north, where several events can follow each other
  /// within a few hours, is a tail sometimes shorter.
  ///
  /// The cadences here are the only ones: a face picks the one that matches what it shows, and
  /// can't raise its limit.
  struct Cadence: Equatable, Sendable {
    /// How long a timeline shows every change.
    enum Detail: Equatable, Sendable {
      /// To its end: the timeline has no tail, and reloads halfway.
      case throughout
      /// Until this many events have begun and given way to the next countdown, or the schedule no
      /// longer knows what comes next. Where the tail would otherwise be too short for a night, it
      /// ends an event earlier, or before the next event, with the count-up that runs now. The
      /// sun's steps end it where the entries left are just enough for the tail.
      case events(Int)
    }

    let strategy: RefreshStrategy
    /// Which changes of the schedule's state the face shows.
    let policy: StatePolicy
    /// Whether the face lists the day, which turns over at midnight.
    let listsDay: Bool
    let detail: Detail
    /// The longest the face stands still in the detailed part while the sun is up, for a face
    /// that draws the sun's place; `nil` for a face that moves by itself.
    let sunStandsStill: Duration?
    let entryLimit: Int

    private init(
      strategy: RefreshStrategy = .stateChanges, policy: StatePolicy = SalahDisplay.policy,
      listsDay: Bool, detail: Detail, sunStandsStill: Duration? = nil, entryLimit: Int
    ) {
      self.strategy = strategy
      self.policy = policy
      self.listsDay = listsDay
      self.detail = detail
      self.sunStandsStill = sunStandsStill
      self.entryLimit = entryLimit
    }

    /// For the Mac's faces, which draw a bar or the sun's place on its arc for one moment: the
    /// countdown cadence, up to `SalahWidgetTimeline.entryLimit` entries.
    static let steps = Cadence(
      strategy: SalahWidgetTimeline.strategy, listsDay: true, detail: .throughout,
      entryLimit: SalahWidgetTimeline.entryLimit)

    /// For the small, medium and large faces: an entry where a prayer comes near, starts or has
    /// started, and where the listed day turns over.
    static let homeScreen = Cadence(listsDay: true, detail: .events(2), entryLimit: 12)

    /// For the faces of the Lock Screen and the watch, which show one prayer, and neither its
    /// approach nor the day: an entry where a prayer starts and where its count-up ends.
    static let accessory = Cadence(
      policy: StatePolicy(approaching: .zero, justStarted: SalahDisplay.policy.justStarted),
      listsDay: false, detail: .events(2), entryLimit: 8)

    /// For the watch's rectangle, which also sits in the Smart Stack. It looks the same while a
    /// prayer comes near, but the Smart Stack raises it then, and learns it from an entry.
    static let smartStack = Cadence(listsDay: false, detail: .events(2), entryLimit: 10)

    /// For the iPad's extra-large face, whose sun stands still between entries. In half an hour
    /// it moves about its own width.
    static let sunArc = Cadence(
      listsDay: true, detail: .events(2), sunStandsStill: .seconds(30 * 60), entryLimit: 18)
  }

  /// The entries, in date order.
  var entries: [SalahWidgetEntry]
  /// When to ask for the next timeline.
  var reload: Reload
  /// SalahWidgets' timeline the entries came from; `nil` while the widget waits for setup
  /// or when the timeline couldn't be planned.
  var planned: PrayerTimeline?
  /// The cadence the entries were planned at, which also bounds them once playback is applied.
  var cadence: Cadence = .steps

  /// The timeline from `now`.
  ///
  /// Without settings, one setup entry and no reload until the app saves its settings.
  /// With settings, the extension builds its own schedule and SalahWidgets' timeline
  /// over the default 48-hour horizon at `cadence`, capped at its entry limit: an entry
  /// wherever the state changes, the cadence's steps between them, and an expired entry where
  /// the archive ends. The reload comes by the time the cadence's tail begins, or halfway without
  /// one.
  /// What's playing shows in the entries while it can still be playing.
  static func make(
    settings: SalahSettings?, playback: SalahPlayback?, now: Date, cadence: Cadence = .steps
  ) -> SalahWidgetTimeline {
    guard let settings else {
      return SalahWidgetTimeline(
        entries: [SalahWidgetEntry(date: now, content: .setupNeeded)], reload: .never,
        planned: nil, cadence: cadence)
    }
    let schedule = settings.schedule
    let zone = settings.location.timeZone
    var days: [CivilDay: PrayerDayAvailability] = [:]
    func display(at date: Date, state: ScheduleState) -> SalahDisplay {
      let civilDay = CivilDay(containing: date, in: zone)
      let day = days[civilDay] ?? schedule.day(civilDay)
      days[civilDay] = day
      // Only an entry after Isha, with tomorrow's Fajr in focus, lists the next day.
      var display = SalahDisplay(date: date, settings: settings, day: day, state: state)
      if display.focusIsTomorrow {
        display.nextDay = SalahDisplay.day(after: day, in: schedule, zone: zone)
      }
      return display
    }

    let planned: PrayerTimeline
    do {
      planned = try cadence.plan(schedule, from: now)
    } catch {
      // Only an invalid horizon or strategy fails; show that the times need refreshing
      // until the app reloads the widget, as SalahWidgets' own WidgetKit timeline does.
      return SalahWidgetTimeline(
        entries: [SalahWidgetEntry(date: now, content: .expired(settings))], reload: .never,
        planned: nil, cadence: cadence)
    }

    var entries: [SalahWidgetEntry] = []
    for entry in planned.entries {
      switch entry.state {
      case .expired:
        entries.append(SalahWidgetEntry(date: entry.date, content: .expired(settings)))
      case .schedule(let state):
        entries.append(
          SalahWidgetEntry(
            date: entry.date, content: .schedule(display(at: entry.date, state: state))))
      }
    }
    return SalahWidgetTimeline(
      entries: entries, reload: .after(planned.reloadDate), planned: planned, cadence: cadence
    ).applyingPlayback(playback)
  }

  /// Plan the normal schedule before reading the transient playback value. A Stop
  /// or Quit during planning must not publish the playback captured before it.
  /// The injectable planner observes that ordering without WidgetKit or a clock wait.
  static func makeForPublication(
    settings: SalahSettings?, now: Date, loadPlayback: () -> SalahPlayback?,
    planSchedule: (SalahSettings?, Date) -> SalahWidgetTimeline = {
      SalahWidgetTimeline.make(settings: $0, playback: nil, now: $1)
    }
  ) -> SalahWidgetTimeline {
    let timeline = planSchedule(settings, now)
    guard timeline.planned != nil else { return timeline }
    return timeline.applyingPlayback(loadPlayback())
  }

  /// Applies playback to a complete normal plan. The Stop face shows no countdown: its
  /// title, subtitle and tone stay identical for one playback.
  /// Keep only its first entry, then resume the original schedule at the exact
  /// playback bound. Never derive a cleared plan from an already compacted one.
  private func applyingPlayback(_ playback: SalahPlayback?) -> SalahWidgetTimeline {
    guard var planned, let first = entries.first,
      case .schedule(var firstDisplay) = first.content,
      let playback = playback?.playing(at: first.date)
    else { return self }
    let settings = firstDisplay.settings
    let end = playback.alertDate.addingTimeInterval(SalahPlayback.longestPlay)
    firstDisplay.playback = playback
    var published = [SalahWidgetEntry(date: first.date, content: .schedule(firstDisplay))]
    published += entries.filter { $0.date >= end }
    // If validity ends first, its expired entry must still end the Stop face.
    if end >= planned.validUntil {
      published = [published[0], entries[entries.count - 1]]
    } else if !published.contains(where: { $0.date == end }) {
      published.insert(
        SalahWidgetEntry(
          date: end,
          content: .schedule(
            SalahDisplay(date: end, settings: settings, schedule: settings.schedule))), at: 1)
    }
    // An expiry between cadence dates can add one entry when there were no
    // duplicate Stop entries to remove. End at the first omitted change rather
    // than exceeding the archive bound or hiding a missing schedule update.
    let entryLimit = cadence.entryLimit
    if published.count > entryLimit {
      let cutoff = published[entryLimit - 1].date
      published =
        Array(published.prefix(entryLimit - 1))
        + [SalahWidgetEntry(date: cutoff, content: .expired(settings))]
      planned.validUntil = cutoff
      planned.reloadDate = min(
        planned.reloadDate,
        first.date.addingTimeInterval(cutoff.timeIntervalSince(first.date) / 2))
    }
    planned.entries = published.compactMap { entry in
      switch entry.content {
      case .schedule(let display):
        PrayerTimeline.Entry(date: entry.date, state: .schedule(display.state))
      case .expired:
        PrayerTimeline.Entry(date: entry.date, state: .expired(knownThrough: entry.date))
      case .setupNeeded:
        nil
      }
    }
    return SalahWidgetTimeline(
      entries: published, reload: .after(planned.reloadDate), planned: planned, cadence: cadence)
  }
}

nonisolated extension SalahWidgetTimeline.Cadence {
  /// The entries the sun's steps leave for the tail: where it begins, six events or new days, and
  /// the one that says the times need updating.
  private static let tailAfterSteps = 8

  /// The timeline from `now`: every change until the detail ends, then the tail.
  func plan(
    _ schedule: PrayerSchedule, from now: Date
  ) throws(RefreshPlanError) -> PrayerTimeline {
    let planned = try PrayerTimelineBuilder(
      schedule: schedule, policy: policy, strategy: strategy, includeDayBoundaries: listsDay,
      limit: entryLimit
    ).timeline(from: now)
    guard case .events(let count) = detail else { return planned }
    var whole = planned
    for events in stride(from: count, through: 0, by: -1) {
      guard let end = detailEnd(of: planned, after: events) else { continue }
      whole = try adding(tailFrom: end, to: planned, of: schedule)
      let leastEnd = Self.leastEnd(after: whole.reloadDate, in: schedule.location.timeZone)
      if whole.validUntil >= leastEnd { break }
    }
    return whole
  }

  /// How long the tail should last at least, when the timeline asks for its reload at `reload`:
  /// nine hours, and from five in the afternoon on until nine in the morning. The system can be
  /// hours late, and when that takes it into the night, it may reload nothing before the morning.
  private static func leastEnd(after reload: Date, in zone: TimeZone) -> Date {
    let enough = reload.addingTimeInterval(9 * 3_600)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    guard calendar.component(.hour, from: reload) >= 17,
      let morning = calendar.nextDate(
        after: reload, matching: DateComponents(hour: 9), matchingPolicy: .nextTime)
    else { return enough }
    return max(enough, morning)
  }

  /// `planned` with the tail in place of everything from `end` on, or from where the sun's steps
  /// leave it just enough entries.
  private func adding(
    tailFrom end: Date, to planned: PrayerTimeline, of schedule: PrayerSchedule
  ) throws(RefreshPlanError) -> PrayerTimeline {
    var planned = planned
    var end = end
    var entries = planned.entries.filter { $0.date < end }
    if let sunStandsStill {
      entries = filled(entries, until: end, atMost: sunStandsStill, in: schedule)
      var most = entryLimit - Self.tailAfterSteps
      if entries.count > most {
        // The tail says neither "Now" nor that a prayer comes near, so it doesn't begin there.
        while most > 1, entries[most].isNearAPrayer { most -= 1 }
        end = entries[most].date
        entries.removeSubrange(most...)
      }
    }
    // An event that begins goes straight to the countdown to the next one.
    let tail = try PrayerTimelineBuilder(
      schedule: schedule, policy: StatePolicy(approaching: .zero, justStarted: .fixed(.zero)),
      includeDayBoundaries: listsDay, limit: entryLimit - entries.count
    ).timeline(from: end)
    planned.entries = entries + tail.entries
    planned.validUntil = tail.validUntil
    planned.reloadDate = end
    return planned
  }

  /// Where the detail ends at the latest: where `count` events have begun and given way to the next
  /// countdown, or before that where the schedule stops knowing what comes next, as in a June
  /// without Isha. `nil` when the entries end first.
  ///
  /// With a `count` of zero that's the next entry that isn't a count-up: the end of one that runs
  /// now, or else, for a size that shows it, where the next prayer comes near.
  ///
  /// In the far north, sunrise can come so soon after Fajr that it begins during Fajr's count-up,
  /// so more than `count` may have begun by then.
  private func detailEnd(of planned: PrayerTimeline, after count: Int) -> Date? {
    var begun = 0
    for (before, entry) in zip(planned.entries, planned.entries.dropFirst().dropLast()) {
      guard let prayers = entry.prayers else {
        // A night without known times goes on past midnight.
        if before.prayers != nil { return entry.date }
        continue
      }
      if prayers.previous?.time == entry.date { begun += 1 }
      if begun >= count, prayers.justStarted == nil { return entry.date }
    }
    return nil
  }

  /// `entries` with the stretches longer than `longest` divided evenly, where the sun is up: from
  /// Fajr to Isha. Without known times a face draws no sun.
  private func filled(
    _ entries: [PrayerTimeline.Entry], until end: Date, atMost longest: Duration,
    in schedule: PrayerSchedule
  ) -> [PrayerTimeline.Entry] {
    let longest = TimeInterval(longest.components.seconds)
    var filled: [PrayerTimeline.Entry] = []
    for (index, entry) in entries.enumerated() {
      filled.append(entry)
      guard let next = entry.prayers?.next, next.kind != .fajr else { continue }
      let change = index + 1 < entries.count ? entries[index + 1].date : end
      let stretch = change.timeIntervalSince(entry.date)
      let parts = Int((stretch / longest).rounded(.up))
      for part in 1..<max(1, parts) {
        let date = entry.date.addingTimeInterval(stretch * Double(part) / Double(parts))
        filled.append(
          PrayerTimeline.Entry(
            date: date,
            state: .schedule(
              schedule.state(
                at: date, through: date.addingTimeInterval(SalahDisplay.lookahead), policy: policy)
            )))
      }
    }
    return filled
  }
}

nonisolated extension PrayerTimeline.Entry {
  /// The prayers around this entry; `nil` where the schedule knows none, and in the last entry.
  fileprivate var prayers: PrayerState? {
    guard case .schedule(let state) = state else { return nil }
    return state.prayerState
  }

  /// Whether a prayer comes near or has just started.
  fileprivate var isNearAPrayer: Bool {
    prayers?.isApproaching == true || prayers?.justStarted != nil
  }
}

/// When each placed size of the widget runs out of entries, unless it reloads before.
///
/// A size that has run out can only ask the person to open Salah, and opening it changes no
/// setting that would reload a widget. So the extension notes the date with every timeline, and
/// the app looks here when it opens.
///
/// The extension plans a timeline before the system draws it, and a reload the system stops leaves
/// the timeline before it on the screen. So each size keeps the dates of its last two.
nonisolated struct SalahWidgetRunOut: Sendable {
  private static let writing = NSLock()
  /// Where a claim is noted, beside the sizes.
  private static let claimed = "claimed"

  var value = SharedValue<[String: [Date]]>(
    appGroup: SalahWidgetConstants.appGroupID, key: SalahWidgetConstants.runsOutKey)

  /// Notes the date for a size, or that it waits for setup and has none.
  func record(_ timeline: SalahWidgetTimeline, for size: String) {
    // The system may ask for several sizes at once, and for one of them twice.
    Self.writing.withLock {
      var dates = value.load() ?? [:]
      let noted = dates[size] ?? []
      guard let end = timeline.runsOut else {
        dates[size] = nil
        _ = try? value.save(dates)
        return
      }
      guard noted.last != end else { return }
      dates[size] = noted.suffix(1) + [end]
      _ = try? value.save(dates)
    }
  }

  /// Whether a size has run out, for the caller to reload the widget.
  ///
  /// Saying so forgets every size. The reload makes each placed one note its date again. One
  /// that's no longer on a screen doesn't, so it causes two reloads too many and not one every
  /// time Salah opens.
  ///
  /// The system can stop that reload as well, and then the size goes on asking the person to open
  /// Salah. So a later claim says so once more. Not within 20 seconds, when someone opens Salah
  /// twice in a row: the system counts what two reloads cost together.
  func claim(at now: Date = .now) -> Bool {
    var dates = value.load() ?? [:]
    let claimed = dates.removeValue(forKey: Self.claimed)?.last
    if dates.values.joined().contains(where: { $0 <= now }) {
      _ = try? value.save([Self.claimed: [now]])
      return true
    }
    guard let claimed, now.timeIntervalSince(claimed) >= 20 else { return false }
    _ = try? value.save(dates)
    return true
  }
}

nonisolated extension SalahWidgetTimeline {
  /// The date of the entry that says the times need updating.
  var runsOut: Date? {
    guard let last = entries.last, case .expired = last.content else { return nil }
    return last.date
  }
}

nonisolated extension SalahSettings {
  /// Settings for the widget gallery and placeholders: Makkah with Salah's default
  /// calculation, in the device's language.
  static var sample: SalahSettings {
    var parameters = CalculationMethod.ummAlQura.parameters
    parameters.highLatitudeRule = .middleOfTheNight
    let zone = TimeZone(identifier: "Asia/Riyadh") ?? TimeZone(secondsFromGMT: 3 * 3_600) ?? .gmt
    return SalahSettings(
      location: PrayerLocation(
        latitude: 21.4167, longitude: 39.8167, timeZone: zone, countryCode: "SA",
        name: "Makkah"),
      calculation: CalculationSettings(parameters: parameters), language: .system,
      appearance: .system, followsTimeOfDay: true, silentMode: false, hijriOffset: 0,
      alerts: Dictionary(
        uniqueKeysWithValues: PrayerKind.allCases.map { ($0, PrayerAlerts(alert: $0.isPrayer)) }),
      jumuahAlerts: nil)
  }
}
