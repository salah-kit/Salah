import Foundation
import SalahCore
import SalahUI
import SalahWidgets
import SwiftUI
import Testing
import WidgetKit

@Suite("The watch's complications")
@MainActor
struct WatchComplicationTests {
  init() { WatchTestResources.use() }

  @Test func askForTheIPhoneUntilItSendsPreferences() {
    let timeline = SalahWidgetTimeline.make(
      settings: nil, playback: nil, now: WatchFixtures.date("2026-10-12T12:19:00Z"))
    #expect(timeline.reload == .never)
    guard case .setupNeeded = timeline.entries.first?.content else {
      Issue.record("Expected the setup entry")
      return
    }
    #expect(
      WatchComplicationCopy.setUp(locale: Locale(identifier: "en"))
        == "Set up Salah on your iPhone")
    #expect(
      WatchComplicationCopy.setUp(locale: AppLanguage.arabic.locale)
        == "أكمل إعداد تطبيق صلاة على iPhone")
  }

  @Test func countDownFromTheWatchsOwnSchedule() throws {
    let settings = try #require(WatchFixtures.preferences().mirror)
    let now = WatchFixtures.date("2026-10-12T12:19:00Z")
    let timeline = SalahWidgetTimeline.make(settings: settings, playback: nil, now: now)
    guard case .schedule(let display)? = timeline.entries.first?.content else {
      Issue.record("Expected a schedule entry")
      return
    }
    #expect(display.focus?.event.kind == .asr)
    #expect(timeline.entries.count > 1)
    guard case .after(let reload) = timeline.reload else {
      Issue.record("Expected a reload date")
      return
    }
    #expect(reload > now)
  }

  /// Every fifth day of a year, at a time of day that moves through all of them.
  private static let moments: [Date] = stride(from: 0, to: 365, by: 5).map { day in
    let seconds: Int = day * 86_400 + (day * 12_929) % 86_400
    return WatchFixtures.date("2026-10-12T00:00:00Z").addingTimeInterval(TimeInterval(seconds))
  }

  nonisolated private static let families: [WidgetFamily] = [
    .accessoryInline, .accessoryCircular, .accessoryRectangular, .accessoryCorner,
  ]

  /// watchOS draws every entry of the rectangular size 24 times, and stops a reload that takes
  /// longer than 30 seconds: the complication then keeps its old times. Only the rectangle sits in
  /// the Smart Stack, so only it pays for the entries that say when a prayer comes near.
  @Test(arguments: families)
  func aReloadStaysInsideItsBudget(family: WidgetFamily) throws {
    let settings = try #require(WatchFixtures.preferences().mirror)
    let timelines = Self.moments.map {
      WatchComplicationProvider.timeline(for: family, settings: settings, now: $0)
    }
    let most = try #require(timelines.map { $0.entries.count * 24 }.max())
    #expect(most <= (family == .accessoryRectangular ? 240 : 192))
    let entries = timelines.flatMap(\.entries)
    #expect(
      entries.contains { ($0.relevance?.score ?? 0) > 1 && !Self.isCountUp($0) }
        == (family == .accessoryRectangular))
    #expect(entries.contains(where: Self.isCountUp), "Every size counts up after a prayer")
  }

  private static func isCountUp(_ entry: SalahWidgetEntry) -> Bool {
    guard case .schedule(let display) = entry.content else { return false }
    return display.focus?.isCountUp == true
  }

  /// watchOS reloads when it sees fit, and a night can pass without it. The complication still
  /// names the prayer that really comes next.
  @Test(arguments: families)
  func staysRightThroughANightWithoutAReload(family: WidgetFamily) throws {
    let settings = try #require(WatchFixtures.preferences().mirror)
    for now in Self.moments {
      let timeline = WatchComplicationProvider.timeline(for: family, settings: settings, now: now)
      let end = try #require(timeline.planned).validUntil
      #expect(end.timeIntervalSince(now) >= 12 * 3_600, "\(now)")
      guard case .after(let reload) = timeline.reload else {
        Issue.record("Expected a reload date")
        return
      }
      #expect(reload > now && end.timeIntervalSince(reload) >= 9 * 3_600, "\(now)")
      for (index, entry) in timeline.entries.dropLast().enumerated() {
        guard case .schedule(let display) = entry.content else {
          Issue.record("Only the last entry is the expired one")
          return
        }
        let next = try #require(display.prayerState?.next)
        #expect(next.time >= timeline.entries[index + 1].date, "\(now)")
      }
    }
  }

  /// The Smart Stack raises the complication around each prayer.
  @Test func rankHigherAroundAPrayer() throws {
    let preferences = WatchFixtures.preferences()
    func relevance(_ text: String) -> Float? {
      SalahWidgetEntry(
        date: WatchFixtures.date(text),
        content: .schedule(WatchFixtures.display(at: text, preferences: preferences))
      ).relevance?.score
    }
    #expect(relevance("2026-10-12T12:19:00Z") == 1)
    #expect(relevance("2026-10-12T17:05:00Z") == 100)
    #expect(relevance("2026-10-12T17:20:00Z") == 100)
    #expect(SalahWidgetEntry(date: .now, content: .setupNeeded).relevance == nil)
  }

  /// The system fills the ring and the bar by itself, from the previous prayer to the next. On a
  /// face that stands still they do, too.
  @Test func measureProgressFromThePreviousPrayer() throws {
    let atDhuhr = WatchFixtures.display(at: "2026-10-12T11:47:00Z")
    let halfway = WatchFixtures.display(at: "2026-10-12T13:12:00Z")
    let prayers = try #require(halfway.prayerState)
    let span = try #require(prayers.previous).time...(try #require(prayers.next).time)
    #expect(IOSAccessoryProgress(of: halfway, pause: nil) == .running(span))
    func share(_ display: SalahDisplay) -> Double? {
      guard case .still(let share) = IOSAccessoryProgress(of: display, pause: display.date)
      else { return nil }
      return share
    }
    #expect(try #require(share(atDhuhr)) < 0.01)
    #expect(abs(try #require(share(halfway)) - 0.5) < 0.01)
  }

  /// Between two entries only the system moves a live face. So one drawn for a later entry looks the
  /// same, and wouldn't if its ring or bar stood at the entry's moment. Both lie in the past, where
  /// the countdowns have ended.
  @Test(arguments: [WidgetFamily.accessoryCircular, .accessoryRectangular])
  func aLiveFaceDoesNotWaitForItsNextEntry(family: WidgetFamily) throws {
    let entry = WatchFixtures.display(at: "2026-10-12T12:19:00Z")
    let later = WatchFixtures.display(at: "2026-10-12T13:19:00Z")
    try #require(later.focus == entry.focus && later.prayerState?.isApproaching == false)
    func picture(_ display: SalahDisplay, pause: Date?) throws -> CFData? {
      let renderer = ImageRenderer(
        content: WatchAccessoryFace(
          display: display, focus: try #require(display.focus), family: family
        )
        .environment(\.salahTimerPause, pause).frame(width: 184, height: 80))
      return try #require(renderer.cgImage).dataProvider?.data
    }
    #expect(try picture(entry, pause: nil) == picture(later, pause: nil))
    #expect(try picture(entry, pause: entry.date) != picture(later, pause: later.date))
  }

  /// The corner says whether a prayer comes in five minutes or came five minutes ago, and which one.
  /// The name comes last, because a line that's too long loses its end.
  @Test(arguments: [
    ("2026-10-12T14:32:00Z", AppLanguage.english, "5m Asr"),
    ("2026-10-12T14:42:00Z", .english, "\u{2066}+5m\u{2069} Asr"),
    ("2026-10-12T14:32:00Z", .arabic, "٥د العصر"),
    ("2026-10-12T14:42:00Z", .arabic, "\u{2066}+٥د\u{2069} العصر"),
  ])
  func theCornerTellsTheTimeAndThenThePrayer(
    at date: String, language: AppLanguage, expected: String
  ) throws {
    let display = WatchFixtures.display(
      at: date, preferences: WatchFixtures.preferences(language: language))
    let focus = try #require(display.focus)
    func picture(_ text: Text) throws -> CFData? {
      let renderer = ImageRenderer(
        content: text.font(.body).foregroundStyle(.black).environment(\.locale, display.locale)
          .frame(width: 184, height: 40).background(.white))
      return try #require(renderer.cgImage).dataProvider?.data
    }
    #expect(
      try picture(WatchComplicationCopy.corner(display: display, focus: focus, pause: display.date))
        == picture(Text(verbatim: expected).monospacedDigit()))
    // On a watch the time runs by itself, whichever entry it's drawn for.
    let later = SalahDisplay(
      date: display.date.addingTimeInterval(60), settings: display.settings,
      schedule: display.settings.schedule)
    #expect(
      try picture(WatchComplicationCopy.corner(display: display, focus: focus))
        == picture(WatchComplicationCopy.corner(display: later, focus: #require(later.focus))))
  }

  /// Each family draws, in the watch's language, at a fixed moment.
  @Test(arguments: [
    WidgetFamily.accessoryInline, .accessoryCircular, .accessoryRectangular, .accessoryCorner,
  ])
  func drawEveryFamily(_ family: WidgetFamily) throws {
    for language in [AppLanguage.english, .arabic] {
      let display = WatchFixtures.display(
        at: "2026-10-12T12:19:00Z", preferences: WatchFixtures.preferences(language: language))
      let focus = try #require(display.focus)
      let view = WatchAccessoryFace(display: display, focus: focus, family: family)
        .environment(\.salahTimerPause, display.date)
        .frame(width: 184, height: 80)
      let renderer = ImageRenderer(content: view)
      renderer.scale = 2
      let image = try #require(renderer.cgImage)
      #expect(image.width > 0 && image.height > 0)
    }
  }

  /// What the extension hands to watchOS is also what it notes, for each size.
  @Test(arguments: families)
  func everySizeNotesWhenItsEntriesEnd(family: WidgetFamily) throws {
    let suite = "com.omarkhaled.salah.watchOS.unit." + UUID().uuidString
    defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    let settings = SharedValue<SalahSettings>(
      appGroup: suite, key: "settings", reloadTimelines: { _ in })
    try settings.save(WatchFixtures.preferences().mirror)
    let runOut = SalahWidgetRunOut(value: SharedValue(appGroup: suite, key: "runsOut"))
    let provider = WatchComplicationProvider(settings: settings, runOut: runOut)
    let end = try #require(provider.timeline(for: family).entries.last).date
    #expect(end > .now.addingTimeInterval(8 * 3_600))
    #expect(!runOut.claim(at: end.addingTimeInterval(-1)))
    #expect(runOut.claim(at: end))
  }

  /// The complication itself, in the size a test gets it in, takes Salah's language and direction.
  @Test func theComplicationFollowsSalahOnAnyWatch() throws {
    func picture(_ language: AppLanguage, on watch: String) throws -> CGImage {
      let display = WatchFixtures.display(
        at: "2026-10-12T12:19:00Z", preferences: WatchFixtures.preferences(language: language))
      let locale = Locale(identifier: watch)
      let direction: LayoutDirection =
        locale.language.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight
      let renderer = ImageRenderer(
        content: WatchComplicationView(
          entry: SalahWidgetEntry(date: display.date, content: .schedule(display))
        )
        .frame(width: 184, height: 80)
        .environment(\.salahTimerPause, display.date)
        .environment(\.locale, locale).environment(\.layoutDirection, direction))
      return try #require(renderer.cgImage)
    }
    let arabic = try picture(.arabic, on: "ar_EG").dataProvider?.data
    #expect(try picture(.arabic, on: "en_US").dataProvider?.data == arabic)
    let english = try picture(.english, on: "en_US").dataProvider?.data
    #expect(try picture(.english, on: "ar_EG").dataProvider?.data == english)
    #expect(arabic != english)
  }

  /// Every complication follows the language chosen in Salah, whatever the watch is set to: the
  /// picture is the one with that language forced on all of it, with the timers standing still and
  /// running. Only the bar that runs by itself knows the watch's direction: the system fills it that
  /// way, and the face mirrors it. "ar_AE" writes other digits than Salah's Arabic.
  @Test(arguments: AppLanguage.allCases.filter { $0 != .system })
  func followSalahsLanguageOnAnyWatch(language: AppLanguage) throws {
    let display = WatchFixtures.display(
      at: "2026-10-12T12:19:00Z", preferences: WatchFixtures.preferences(language: language))
    let focus = try #require(display.focus)
    let locale = display.settings.locale
    func direction(_ locale: Locale) -> LayoutDirection {
      locale.language.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight
    }
    func picture(_ view: some View, on watch: Locale) throws -> CGImage {
      let renderer = ImageRenderer(
        content: view.frame(width: 184, height: 80)
          .environment(\.locale, watch).environment(\.layoutDirection, direction(watch)))
      return try #require(renderer.cgImage)
    }
    for family in Self.families {
      for pause in [display.date, nil] {
        let face = WatchAccessoryFace(display: display, focus: focus, family: family)
          .environment(\.salahTimerPause, pause)
        let expected = try LayoutDirection.allCases.map {
          try picture(face.environment(\.hostLayoutDirection, $0), on: locale).dataProvider?.data
        }
        for watch in ["en_US", "ar_EG", "ar_AE", "fr_FR", "ur_PK", "bn_BD"]
          .map(Locale.init(identifier:))
        {
          let drawn = try picture(face.modifier(WidgetLanguage(chosen: locale)), on: watch)
          #expect(
            drawn.dataProvider?.data == expected[direction(watch) == .leftToRight ? 0 : 1],
            "\(family) in \(language.rawValue) on \(watch.identifier)")
        }
      }
    }
  }
}
