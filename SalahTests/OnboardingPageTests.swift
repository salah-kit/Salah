import AppKit
import CoreText
import SalahCalculation
import SalahCore
import SalahTimes
import SalahUI
import SwiftUI
import Testing

/// What the welcome's pages say, and that they fit their window, in every language.
@MainActor
@Suite("Onboarding pages")
struct OnboardingPageTests {
  init() { TestEnvironment.configure() }

  private let scratch = ScratchDefaults()

  private func makeSession(
    _ language: AppLanguage, usesCurrentLocation: Bool = true, answersNotifications: Bool = true
  ) -> OnboardingSession {
    .answered(
      Preferences(defaults: scratch.defaults), language: language,
      usesCurrentLocation: usesCurrentLocation, answersNotifications: answersNotifications)
  }

  /// The size `view` takes, as in the welcome's window.
  private func size(_ view: some View, in language: AppLanguage) -> NSSize {
    // The Welcome page shows the running app's icon.
    _ = NSApplication.shared
    return NSHostingController(
      rootView: view.environment(\.locale, language.locale)
        .environment(\.layoutDirection, language.locale.preferredLayoutDirection)
    ).view.fittingSize
  }

  // MARK: - Fit

  /// The window keeps its size from page to page, and fits the smallest screen macOS offers:
  /// 640 pt, less the menu bar and the title bar.
  @Test func theWindowFitsEveryLanguage() async {
    for language in AppLanguage.concreteCases {
      let session = makeSession(language)
      let first = size(OnboardingView(session: session), in: language)
      #expect(first.width == 480, "\(language)")
      #expect(first.height <= 560, "\(language)")
      while session.flow.page != .ready {
        await session.goOn()
        #expect(
          size(OnboardingView(session: session), in: language) == first,
          "\(language) \(session.flow.page)")
      }
    }
  }

  /// The window is centered before it shows, so it has to have its full height by then.
  @Test func theWindowOpensAtItsFullHeight() throws {
    _ = NSApplication.shared
    let session = makeSession(.english, usesCurrentLocation: false)
    let window = AppLanguageScope.with(.english) { OnboardingPresenter.makeWindow(for: session) }
    window.center()
    let centered = window.frame
    window.layoutIfNeeded()
    #expect(window.frame == centered)
  }

  /// The second click of a double-click, and Return held down, would press Continue again on
  /// a page that nobody has read yet.
  @Test func aRepeatedPressIsToldFromANewOne() throws {
    func click(_ count: Int) throws -> NSEvent {
      try #require(
        NSEvent.mouseEvent(
          with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 100,
          windowNumber: 0, context: nil, eventNumber: 0, clickCount: count, pressure: 0))
    }
    func returnKey(isHeld: Bool) throws -> NSEvent {
      try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 100, windowNumber: 0,
          context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: isHeld,
          keyCode: 36))
    }
    #expect(try !click(1).isRepeatedPress(at: 100))
    #expect(try click(2).isRepeatedPress(at: 100))
    #expect(try !returnKey(isHeld: false).isRepeatedPress(at: 100))
    #expect(try returnKey(isHeld: true).isRepeatedPress(at: 100))
    // VoiceOver presses later, and the app's last event is still the double-click.
    #expect(try !click(2).isRepeatedPress(at: 110))
  }

  /// The window takes its height from the page, and never the other way round. Each step is
  /// done after a few passes of macOS's layout. A window and a page that size each other
  /// take many more. In the running app they never stopped where the page's height ended on
  /// half a point, in Arabic, Bengali and Persian, and macOS ended Salah.
  @Test func theWindowSettlesAtOnceInEveryLanguage() async throws {
    _ = NSApplication.shared
    let passes = LayoutPasses()
    defer { passes.stop() }
    for language in AppLanguage.concreteCases {
      // Each language starts without a place, not with the last one's.
      let scratch = ScratchDefaults()
      defer { withExtendedLifetime(scratch) {} }
      let session = OnboardingSession.answered(
        Preferences(defaults: scratch.defaults), language: language, usesCurrentLocation: false)
      let window = AppLanguageScope.with(language) { OnboardingPresenter.makeWindow(for: session) }
      // Layout passes only run for a window that's shown, so it's there and can't be seen.
      window.alphaValue = 0
      window.ignoresMouseEvents = true
      window.center()
      let centered = window.frame
      passes.watch(window)
      defer { window.orderOut(nil) }
      window.orderFrontRegardless()
      await passes.settle { passes.count > 0 }
      #expect((1...4).contains(passes.count), "\(language) appears after \(passes.count) passes")
      #expect(window.frame == centered, "\(language)")
      while session.flow.page != .ready {
        passes.reset()
        await session.goOn()
        await passes.settle { passes.count > 0 }
        #expect(
          (1...4).contains(passes.count),
          "\(language) \(session.flow.page): \(passes.count) passes")
      }
      for words in [20, 0, 20] {
        let before = try height(of: window)
        passes.reset()
        session.preferences.updateLocation(
          latitude: 1, longitude: 1, city: "City", state: "State", country: "GB",
          countryName: "A" + String(repeating: " Long Name", count: words),
          timeZone: "Europe/London")
        try await passes.settle {
          let height = try height(of: window)
          return try height != before && height == neededHeight(of: window)
        }
        #expect(
          (1...4).contains(passes.count), "\(language), \(words) words: \(passes.count) passes")
        #expect(try height(of: window) != before, "\(language), \(words) words")
        #expect(try height(of: window) == neededHeight(of: window), "\(language), \(words) words")
        #expect(window.frame.maxY == centered.maxY, "\(language), \(words) words")
      }
    }
  }

  /// macOS may find the place while the welcome is open. A country whose name makes the
  /// Calculation page taller makes the window taller too.
  @Test func theWindowGrowsWithItsPage() async throws {
    _ = NSApplication.shared
    let session = makeSession(.english, usesCurrentLocation: false)
    let window = AppLanguageScope.with(.english) { OnboardingPresenter.makeWindow(for: session) }
    while session.flow.page != .calculation { await session.goOn() }
    let before = try height(of: window)
    session.preferences.updateLocation(
      latitude: 1, longitude: 1, city: "City", state: "State", country: "GB",
      countryName: String(repeating: "A Long Name ", count: 20), timeZone: "Europe/London")
    for _ in 0..<50 where try height(of: window) == before {
      window.layoutIfNeeded()
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(try height(of: window) > before)
    #expect(try height(of: window) == neededHeight(of: window))
  }

  private func height(of window: NSWindow) throws -> CGFloat {
    try #require(window.contentView).frame.height
  }

  /// What the page needs at the window's width, title bar included, in whole points.
  private func neededHeight(of window: NSWindow) throws -> CGFloat {
    let content = try #require(window.contentViewController as? any HostedContent)
    return content.sizeThatFits(in: NSSize(width: 480, height: 0)).height.rounded(.up)
  }

  /// Welcome's pickers and the buttons need no more width than the window has for them,
  /// also with Not Now beside Back and Continue.
  @Test func theControlsFitEveryLanguage() async {
    for language in AppLanguage.concreteCases {
      let session = makeSession(
        language, usesCurrentLocation: false, answersNotifications: false)
      #expect(
        size(WelcomeChoices(session: session).fixedSize(), in: language).width <= 400,
        "\(language) pickers")
      await session.goOn()
      await session.goOn()
      #expect(session.requestFailed)
      #expect(
        size(OnboardingButtons(session: session).fixedSize(), in: language).width <= 400,
        "\(language) buttons")
      session.skipNotifications()
      await session.goOn()
      await session.goOn()
      #expect(session.flow.page == .ready)
      #expect(
        size(OnboardingButtons(session: session).fixedSize(), in: language).width <= 400,
        "\(language) last buttons")
    }
  }

  /// macOS writes white on the chosen segment, in every appearance.
  @Test func theChosenSegmentKeepsItsTextReadable() {
    let white = ThemeColor(red: 1, green: 1, blue: 1)
    for (isDark, increased) in PaletteContrastTests.appearances {
      let segment = WelcomeChoices.selectedSegment(isDark: isDark, increasedContrast: increased)
      #expect(
        ThemeColor.contrastRatio(white, segment) >= 4.5, "dark=\(isDark) increased=\(increased)")
    }
  }

  // MARK: - Direction

  /// The first words a reader meets on a line, from the right in a right-to-left language.
  private func firstWords(_ sentence: String, rightToLeft: Bool) throws -> String {
    let style = NSMutableParagraphStyle()
    // As SwiftUI lays text out: the first strong letter gives the direction.
    style.baseWritingDirection = .natural
    let line = CTLineCreateWithAttributedString(
      NSAttributedString(
        string: sentence,
        attributes: [.font: NSFont.systemFont(ofSize: 13), .paragraphStyle: style]))
    // The runs as they stand, from left to right, without the direction mark's own.
    let runs = (CTLineGetGlyphRuns(line) as! [CTRun]).map { run in
      let range = CTRunGetStringRange(run)
      return (sentence as NSString).substring(
        with: NSRange(location: range.location, length: range.length))
    }.filter { $0.contains(where: \.isLetter) }
    return try #require(rightToLeft ? runs.last : runs.first)
  }

  /// Persian and Urdu write Salah's name in Latin letters. A sentence that starts with it
  /// still starts at the right.
  @Test(arguments: ["fa", "ur"])
  func aSentenceThatStartsWithSalahReadsFromTheRight(_ code: String) throws {
    let language = try #require(AppLanguage.concreteCases.first { $0.languageCode == code })
    for key in ["onboarding.welcome.message", "onboarding.notifications.title"] {
      let sentence = localizedString(dynamicKey: key, locale: language.locale)
      try #require(sentence.hasPrefix("Salah"), "\(key)")
      #expect(
        try firstWords(sentence.directed(in: language.locale), rightToLeft: true).contains("Salah"),
        "\(key)")
      #expect(
        try !firstWords(sentence, rightToLeft: true).contains("Salah"),
        "\(key) would start at the left without the mark")
    }
  }

  @Test func aLeftToRightSentenceIsLeftAlone() {
    let locale = AppLanguage.english.locale
    #expect("Salah shows today’s prayers".directed(in: locale) == "Salah shows today’s prayers")
  }

  // MARK: - Words

  /// Reminders points to the Notifications pane by the name Settings gives it.
  @Test func remindersNamesTheNotificationsPane() {
    for language in AppLanguage.concreteCases {
      let sentence = localizedString("onboarding.reminders.settings", locale: language.locale)
      let pane = localizedString("settings.tab.notifications", locale: language.locale)
      #expect(sentence.contains(pane), "\(language): \(sentence)")
    }
  }

  /// Ready names the next prayer, its time and the time until then, from the last minute to
  /// the hours before.
  @Test func readyNamesTheNextPrayer() async throws {
    for language in AppLanguage.concreteCases {
      let session = makeSession(language)
      await session.goOn()
      let asr = Fixture.time(.asr)
      for minutes in [0.5, 1, 2, 3, 11, 59, 60, 61, 136] {
        let display = try #require(session.display(at: asr.addingTimeInterval(-minutes * 60)))
        let next = try #require(display.prayerState?.nextPrayer)
        let sentence = OnboardingPage.nextPrayer(next, in: display)
        let label = Comment(rawValue: "\(language) \(minutes): \(sentence)")
        #expect(next.kind == .asr, label)
        #expect(sentence.contains(display.name(of: next)), label)
        #expect(sentence.contains(display.timeText(of: next)), label)
        #expect(
          sentence.contains(
            MenuDuration.until(max(60, minutes * 60), locale: language.locale)), label)
        #expect(!sentence.contains("%"), label)
      }
    }
  }

  @Test func readyInEnglish() async throws {
    let session = makeSession(.english)
    await session.goOn()
    func sentence(
      _ hour: Int, _ minute: Int, _ second: Int = 0, spoken: Bool = false
    ) throws -> String {
      let display = try #require(session.display(at: Fixture.date(hour, minute, second)))
      let next = try #require(display.prayerState?.nextPrayer)
      return OnboardingPage.nextPrayer(next, in: display, spoken: spoken)
        .filter { !$0.unicodeScalars.contains { $0.properties.isBidiControl } }
        .replacing("\u{202F}", with: " ")
    }
    #expect(try sentence(13, 19) == "Next prayer: Asr at 3:35 PM, in 2:16.")
    #expect(try sentence(15, 34, 30) == "Next prayer: Asr at 3:35 PM, in 1 min.")
    #expect(try sentence(23, 0) == "Next prayer: Fajr at 4:11 AM, in 5:11.")
    #expect(
      try sentence(13, 19, spoken: true)
        == "Next prayer: Asr at 3:35 PM, in 2 hours, 16 minutes.")
  }

  /// Calculation says which method Salah suggests and for where, as far as it knows.
  @Test func calculationNamesTheSuggestion() {
    for language in AppLanguage.concreteCases {
      let locale = language.locale
      let method = localizedString(
        dynamicKey: MethodPreference.ummAlQura.titleKey, locale: locale)
      let country = CalculationMethodText.message(
        suggested: .ummAlQura, country: "Saudi Arabia", locale: locale)
      #expect(country.contains(method) && country.contains("Saudi Arabia"), "\(language)")
      let place = CalculationMethodText.message(suggested: .ummAlQura, country: "", locale: locale)
      #expect(place.contains(method), "\(language)")
      let noPlace = CalculationMethodText.message(suggested: nil, country: "SA", locale: locale)
      #expect(!noPlace.contains(method), "\(language)")
      #expect(![country, place, noPlace].contains { $0.contains("%") }, "\(language)")
    }
  }

  /// A method's detail is what Salah calculates with.
  @Test func aMethodsDetailNamesItsAngles() {
    func detail(
      _ method: MethodPreference, _ language: AppLanguage = .english, spoken: Bool = false
    ) -> String {
      CalculationMethodText.detail(
        method.method!.parameters, spoken: spoken, locale: language.locale
      )
      .filter { !$0.unicodeScalars.contains { $0.properties.isBidiControl } }
    }
    #expect(detail(.muslimWorldLeague) == "Fajr 18°, Isha 17°")
    #expect(detail(.ummAlQura) == "Fajr 18.5°, Isha 90 min after Maghrib")
    #expect(detail(.ummAlQura, spoken: true) == "Fajr 18.5°, Isha 90 minutes after Maghrib")
    for language in AppLanguage.concreteCases {
      for method in MethodPreference.allCases where method.method != nil {
        #expect(!detail(method, language).contains("%"), "\(language) \(method)")
        #expect(!detail(method, language).isEmpty, "\(language) \(method)")
      }
    }
  }
}

private protocol HostedContent { @MainActor func sizeThatFits(in size: CGSize) -> CGSize }
extension NSHostingController: HostedContent {}

/// Counts how often macOS updates the constraints of one window.
@MainActor
private final class LayoutPasses {
  private typealias Update = @convention(c) (AnyObject, Selector) -> Void
  private let method: Method
  private let original: IMP
  private weak var window: NSWindow?
  private(set) var count = 0

  init() {
    let selector = #selector(NSWindow.updateConstraintsIfNeeded)
    method = class_getInstanceMethod(NSWindow.self, selector)!
    original = method_getImplementation(method)
    let update = unsafeBitCast(original, to: Update.self)
    let counting: @convention(block) (AnyObject) -> Void = { [weak self] window in
      MainActor.assumeIsolated { if let self, window === self.window { self.count += 1 } }
      update(window, selector)
    }
    method_setImplementation(method, imp_implementationWithBlock(counting))
  }

  func stop() { method_setImplementation(method, original) }

  func watch(_ window: NSWindow) {
    self.window = window
    count = 0
  }

  func reset() { count = 0 }

  /// Returns once `isReady`, which a busy Mac may take seconds for, and no pass has come for
  /// a moment.
  func settle(once isReady: () throws -> Bool) async rethrows {
    let deadline = ContinuousClock.now + .seconds(10)
    while try !isReady(), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }
    var last = -1
    for _ in 0..<100 where last != count {
      last = count
      try? await Task.sleep(for: .milliseconds(40))
    }
  }
}
