import Foundation
import SalahCore
import SalahUI
import SwiftUI
import Testing
import UIKit
import WidgetKit

/// A person can choose another language in Salah than their device's. Every text on a widget then
/// follows Salah: its words, digits, dates and direction, on the screen and in VoiceOver.
@Suite("The widget's language")
@MainActor
struct WidgetLanguageTests {
  nonisolated static let languages = AppLanguage.allCases.filter { $0 != .system }

  /// A device in the same language, one in English, and two in Arabic: "ar_AE" writes Latin digits
  /// where Salah's Arabic doesn't.
  nonisolated static func devices(for language: AppLanguage) -> [Locale] {
    let own = language.locale.language.languageCode?.identifier ?? "en"
    let region = ["ar": "SA", "bn": "BD", "en": "GB", "fa": "IR", "ms": "MY", "ur": "PK"][own]
    return ["\(own)_\(region ?? own.uppercased())", "en_US", "ar_EG", "ar_AE"]
      .map(Locale.init(identifier:))
  }

  init() { AppResources.bundle = Bundle(for: LanguageResourceProbe.self) }

  /// The device's locale stands in for Salah's only where nobody can tell: a countdown's digits
  /// and its spoken words are the same, whichever region the device is set to. (Canadian French
  /// only puts another kind of space between them.)
  @Test(arguments: languages)
  func theDeviceStandsInOnlyWhereItWritesAlike(language: AppLanguage) {
    let chosen = language.locale
    for device in Locale.availableIdentifiers.map(Locale.init(identifier:)) {
      let live = chosen.forLiveText(onDevice: device)
      guard live != chosen else { continue }
      #expect(live == device)
      #expect(live.language.characterDirection == chosen.language.characterDirection)
      for duration in [0, 61, 8_160, 49_500].map(Duration.seconds) {
        let clock = Duration.TimeFormatStyle(pattern: .hourMinuteSecond)
        #expect(clock.locale(live).format(duration) == clock.locale(chosen).format(duration))
        let spoken = Duration.UnitsFormatStyle(
          allowedUnits: [.hours, .minutes, .seconds], width: .wide)
        let words = [live, chosen].map {
          spoken.locale($0).format(duration).split(whereSeparator: \.isWhitespace)
        }
        #expect(words[0] == words[1], "\(device.identifier)")
      }
    }
  }

  @Test func aDeviceThatWritesAnotherWayDoesNotStandIn() {
    let arabic = AppLanguage.arabic.locale
    for device in ["ar_AE", "ar_MA", "fa_IR", "en_US"].map(Locale.init(identifier:)) {
      #expect(arabic.forLiveText(onDevice: device) == arabic, "\(device.identifier)")
    }
    let egypt = Locale(identifier: "ar_EG")
    #expect(arabic.forLiveText(onDevice: egypt) == egypt)
    let english = Locale(identifier: "en_EG")
    #expect(AppLanguage.english.locale.forLiveText(onDevice: english) == english)
  }

  /// Every face on each device looks like the one with Salah's language forced on all of it, with
  /// the timers standing still and running. Only a bar that runs by itself knows the device's
  /// direction: the system fills it that way, and the face mirrors it.
  @Test(arguments: languages)
  func everyFaceFollowsSalahOnAnyDevice(language: AppLanguage) throws {
    let display = try Self.display(language)
    let locale = display.settings.locale
    for (name, face, size) in try Self.faces(language) {
      for pause in [display.date, nil] {
        let face = face.environment(\.salahTimerPause, pause)
        var expected: [LayoutDirection: Data] = [:]
        for host in LayoutDirection.allCases {
          expected[host] = try Self.picture(
            face.environment(\.hostLayoutDirection, host), size: size, device: locale)
        }
        for device in Self.devices(for: language) {
          let drawn = try Self.picture(
            face.modifier(WidgetLanguage(chosen: locale)), size: size, device: device)
          #expect(
            drawn == expected[Self.direction(device)],
            "\(name) on \(device.identifier), still \(pause != nil)")
        }
      }
    }
  }

  /// The widget itself, in the size a test gets it in: every kind of entry takes Salah's language
  /// and direction, and so do the messages that stand in for the times.
  @Test(arguments: languages)
  func theWidgetFollowsSalahOnAnyDevice(language: AppLanguage) throws {
    func pictures(_ language: AppLanguage, device: Locale) throws -> [Data] {
      let display = try Self.display(language)
      var unknown = display
      unknown.state = .unavailable(display.state.coverage, changesAt: nil)
      let size = CGSize(width: 350, height: 164)
      return try [.schedule(display), .schedule(unknown), .expired(display.settings)].map {
        (content: SalahWidgetEntry.Content) in
        try Self.picture(
          IOSPrayerWidgetView(
            entry: SalahWidgetEntry(date: display.date, content: content, stillAt: display.date)),
          size: size, device: device)
      }
    }
    let device = Locale(identifier: "en_US")
    let expected = try pictures(language, device: language.locale)
    for other in Self.devices(for: language) {
      #expect(try pictures(language, device: other) == expected, "\(other.identifier)")
    }
    let another: AppLanguage = language == .english ? .arabic : .english
    for (one, two) in zip(expected, try pictures(another, device: device)) {
      #expect(one != two, "The picture shows its language")
    }
  }

  /// The system fills a running bar in the device's direction. So a face learns both directions,
  /// its language's and the device's, and mirrors the bar where they differ.
  @Test func aFaceLearnsBothDirections() throws {
    for (language, device, face, host) in [
      (AppLanguage.arabic, "en_US", LayoutDirection.rightToLeft, LayoutDirection.leftToRight),
      (.english, "ar_EG", .leftToRight, .rightToLeft),
      (.arabic, "ar_EG", .rightToLeft, .rightToLeft),
    ] {
      var seen: [EnvironmentValues] = []
      _ = try Self.picture(
        Surroundings { seen.append($0) }.modifier(WidgetLanguage(chosen: language.locale)),
        size: CGSize(width: 10, height: 10), device: Locale(identifier: device))
      let values = try #require(seen.last)
      #expect(values.layoutDirection == face && values.hostLayoutDirection == host)
      #expect(values.deviceLocale == Locale(identifier: device))
      #expect(
        IOSRunningProgress.isMirrored(face: face, host: host) == (face != host), "\(device)")
    }
  }

  /// Text that's drawn but never read keeps the device's locale, which SwiftUI draws twice as fast,
  /// and everything else on the face has Salah's.
  @Test func writtenOutTextKeepsTheDevicesLocale() throws {
    let (arabic, device) = (AppLanguage.arabic.locale, Locale(identifier: "en_US"))
    var seen: [Locale] = []
    _ = try Self.picture(
      VStack {
        Surroundings { seen.append($0.locale) }
        Surroundings { seen.append($0.locale) }.writtenOut()
      }
      .modifier(WidgetLanguage(chosen: arabic)),
      size: CGSize(width: 10, height: 10), device: device)
    #expect(Set(seen) == [arabic, device])
  }

  private struct Surroundings: View {
    let note: (EnvironmentValues) -> Void
    @Environment(\.self) private var values

    var body: some View {
      note(values)
      return Color.clear
    }
  }

  /// The ring and the bar fill by themselves from the previous prayer to the next. Where the
  /// countdown stands still, as in the gallery, so do they.
  @Test func theProgressRunsByItselfOnALiveFace() throws {
    let display = try Self.display(.english)
    let prayers = try #require(display.prayerState)
    let span = try #require(prayers.previous).time...(try #require(prayers.next).time)
    #expect(IOSAccessoryProgress(of: display, pause: nil) == .running(span))
    let passed =
      display.date.timeIntervalSince(span.lowerBound)
      / span.upperBound.timeIntervalSince(span.lowerBound)
    #expect(IOSAccessoryProgress(of: display, pause: display.date) == .still(passed))
    #expect(passed > 0.1 && passed < 0.9)
  }

  /// Between two entries only the system moves a live face. So one drawn for a later entry looks the
  /// same, and wouldn't if its ring or bar stood at the entry's moment. Both lie in the past, where
  /// the countdowns have ended.
  @Test(arguments: [WidgetFamily.accessoryCircular, .accessoryRectangular])
  func aLiveFaceDoesNotWaitForItsNextEntry(family: WidgetFamily) throws {
    let entry = try Self.display(.english)
    let later = SalahDisplay(
      date: entry.date.addingTimeInterval(3_600), settings: entry.settings,
      schedule: entry.settings.schedule)
    try #require(later.focus == entry.focus && later.prayerState?.isApproaching == false)
    func picture(_ display: SalahDisplay, pause: Date?) throws -> Data {
      try Self.picture(
        IOSAccessoryFace(display: display, family: family).environment(\.salahTimerPause, pause),
        size: CGSize(width: 160, height: 72), device: Locale(identifier: "en_US"))
    }
    #expect(try picture(entry, pause: nil) == picture(later, pause: nil))
    #expect(try picture(entry, pause: entry.date) != picture(later, pause: later.date))
  }

  /// The Live Activity and the Dynamic Island get their language through the activity's state.
  @Test(arguments: languages)
  func theActivityFollowsSalahOnAnyDevice(language: AppLanguage) throws {
    let display = try Self.display(language)
    let state = try #require(SalahActivityAttributes.ContentState(display: display))
    let faces: [(name: String, face: AnyView, size: CGSize)] = [
      ("card", AnyView(IOSActivityCard(state: state)), CGSize(width: 360, height: 130)),
      (
        "island",
        AnyView(
          IOSActivityCompactTrailing(state: state, isLimitedInWidth: false)
            .modifier(IOSActivityEnvironment(state: state))), CGSize(width: 60, height: 36)
      ),
    ]
    for (name, face, size) in faces {
      for pause in [display.date, nil] {
        let face = face.environment(\.salahTimerPause, pause)
        for device in Self.devices(for: language) {
          // The bar that fills by itself also follows the device's direction.
          #expect(
            try Self.picture(face, size: size, device: device)
              == Self.picture(
                face, size: size, device: display.locale, direction: Self.direction(device)),
            "\(name) on \(device.identifier), still \(pause != nil)")
        }
      }
    }
  }

  /// The rectangle's three lines fit the smallest iPhone's at every text size, the ones for
  /// accessibility included: the countdown always keeps its full height.
  @Test(arguments: languages)
  func theRectangleFitsTheSmallestIPhoneAtEveryTextSize(language: AppLanguage) throws {
    let smallest = CGSize(width: 153, height: 68)
    for display in [try Self.display(language), try Self.started(language)] {
      for textSize in DynamicTypeSize.allCases {
        let face = IOSAccessoryFace(display: display, family: .accessoryRectangular)
          .environment(\.dynamicTypeSize, textSize).environment(\.locale, language.locale)
        let height = UIHostingController(rootView: face).sizeThatFits(in: smallest).height
        #expect(height < smallest.height + 1, "\(textSize)")
      }
    }
  }

  /// The pictures above would also be equal if they never depended on a locale.
  @Test func aFaceLooksDifferentInAnotherLanguage() throws {
    for (arabic, english) in zip(try Self.faces(.arabic), try Self.faces(.english)) {
      #expect(
        try Self.picture(
          arabic.face.modifier(WidgetLanguage(chosen: AppLanguage.arabic.locale)),
          size: arabic.size, device: Locale(identifier: "en_US"))
          != Self.picture(
            english.face.modifier(WidgetLanguage(chosen: AppLanguage.english.locale)),
            size: english.size, device: Locale(identifier: "en_US")), "\(arabic.name)")
    }
  }

  /// Friday 5 June 2026, 1:19 PM in Makkah: Jumu'ah has passed and Asr comes next.
  private static func display(_ language: AppLanguage) throws -> SalahDisplay {
    var preferences = IOSPreferences()
    let zone = try #require(TimeZone(identifier: "Asia/Riyadh"))
    preferences.location = PrayerLocation(
      latitude: 21.4225, longitude: 39.8262, timeZone: zone, countryCode: "SA", name: "Makkah")
    preferences.language = language
    let settings = try #require(preferences.mirror)
    let now = CivilDay(year: 2026, month: 6, day: 5).start(in: zone)
      .addingTimeInterval(13 * 3_600 + 19 * 60)
    return SalahDisplay(date: now, settings: settings, schedule: settings.schedule)
  }

  /// Four minutes after Asr that day, when the faces count up.
  private static func started(_ language: AppLanguage) throws -> SalahDisplay {
    let display = try display(language)
    let asr = try #require(display.focus).event.time
    return SalahDisplay(
      date: asr.addingTimeInterval(4 * 60), settings: display.settings,
      schedule: display.settings.schedule)
  }

  /// Every size's schedule, the count-up after a prayer, and each text that runs by itself, with
  /// what VoiceOver reads.
  private static func faces(
    _ language: AppLanguage
  ) throws -> [(name: String, face: AnyView, size: CGSize)] {
    [("next", try display(language)), ("now", try started(language))].flatMap { name, display in
      var faces: [(name: String, face: AnyView, size: CGSize)] = [
        (.small, CGSize(width: 164, height: 164)), (.medium, CGSize(width: 350, height: 164)),
        (.large, CGSize(width: 350, height: 365)), (.extraLarge, CGSize(width: 715, height: 342)),
      ].map { (size: SalahWidgetSize, dimensions: CGSize) in
        ("\(name) \(size)", AnyView(WidgetContentView(display: display, size: size)), dimensions)
      }
      faces += [
        (.accessoryCircular, CGSize(width: 72, height: 72)),
        (.accessoryRectangular, CGSize(width: 160, height: 72)),
        (.accessoryInline, CGSize(width: 260, height: 36)),
      ].map { (family: WidgetFamily, dimensions: CGSize) in
        (
          "\(name) \(family)", AnyView(IOSAccessoryFace(display: display, family: family)),
          dimensions
        )
      }
      faces.append(
        ("\(name) spoken", AnyView(Spoken(display: display)), CGSize(width: 500, height: 60)))
      return faces
    }
  }

  private struct Spoken: View {
    let display: SalahDisplay
    @Environment(\.salahTimerPause) private var pause

    var body: some View {
      VStack {
        IOSAccessoryCopy.accessibilityLabel(display: display, pause: pause)
        if let focus = display.focus {
          IOSAccessoryCopy.clockText(display: display, focus: focus, pause: pause)
        }
      }
    }
  }

  private static func direction(_ locale: Locale) -> LayoutDirection {
    locale.language.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight
  }

  private static func picture(
    _ view: some View, size: CGSize, device: Locale, direction: LayoutDirection? = nil
  ) throws -> Data {
    let renderer = ImageRenderer(
      content:
        view
        .frame(width: size.width, height: size.height)
        .background(.white)
        .environment(\.locale, device)
        .environment(\.layoutDirection, direction ?? Self.direction(device)))
    renderer.scale = 1
    return try #require(renderer.uiImage?.pngData())
  }
}

private final class LanguageResourceProbe: NSObject {}
