import AppKit
import SalahCore
import SalahUI
import SwiftUI
import Testing
import UserNotifications

/// What the Mac app gives VoiceOver, checked without VoiceOver: every screen, in each state
/// that changes what it says, is hosted in a window that's never shown, in English and in
/// Arabic, and its accessibility tree is read.
///
/// The rules are about kinds of elements, not about the elements there are today, so they
/// hold for a control that's added later. A kind they don't know fails too, until `kinds`
/// says what it has to tell. Nothing else is let through but the elements in `allowances`,
/// each with its reason, and an allowance that nothing needs any more fails.
///
/// What these tests can't tell, and why:
/// - The menu bar item. Its words are `MenuBarItem.accessibilityLabel`, which
///   `MenuBarItemTests` checks.
/// - The results of a city search, which only MapKit makes, and the buttons for a login item
///   that macOS wants approved: text and titled buttons.
/// - Widgets on the desktop, which another process draws. Their faces are read here.
/// - Menus, the About panel, and the panels for a file or a permission: macOS makes them.
/// - Custom actions and custom content, which no screen has.
/// - How it sounds. `VoiceOverSpeechUITests` records what VoiceOver says, and whether that
///   sounds natural takes a listener.
@Suite("Spoken interface", .serialized)
struct SpokenInterfaceTests {
  init() { TestEnvironment.configure() }

  // MARK: - The rules

  enum Rule: String, CaseIterable, CustomTestStringConvertible {
    case everyKindIsKnown
    case noKeyIsReadForItsText
    case everyControlAndPictureHasAName
    case noSymbolsOwnNameIsRead
    case everySliderAndStepperSaysItsValueInWords
    case noDurationIsReadAsDigits
    case noUnitIsShortened
    case noMinusSignIsLeftToTheVoice
    case everyStopSaysSomething

    var testDescription: String { rawValue }

    /// Whether `element` breaks the rule on `screen`.
    func isBroken(by element: SpokenElement, on screen: Screen) -> Bool {
      let kind = SpokenInterfaceTests.kind(of: element)
      // The clock times may have the digits and the one-letter day periods nothing else may.
      let text = screen.times.reduce(element.everything) {
        $0.replacingOccurrences(of: $1, with: " ")
      }
      let saysNothing = !element.text.contains { $0.isLetter || $0.isNumber }
      switch self {
      case .everyKindIsKnown:
        return kind == nil
      case .noKeyIsReadForItsText:
        // A key that the String Catalog doesn't have, or a picture's name: "salah.asr". A key
        // that takes an argument fails here too, as the tests can't look it up.
        return text.contains(SpokenTree.key)
      case .everyControlAndPictureHasAName:
        return [.control, .adjustable, .picture].contains(kind) && element.name.isEmpty
      case .noSymbolsOwnNameIsRead:
        // In a button, a heading or a text too: "Clear Night Isha".
        let words = SpokenInterfaceTests.words(of: text)
        return kind != .macOS
          && SpokenInterfaceTests.symbolNames[screen.language, default: []].contains {
            words.contains($0)
          }
      case .everySliderAndStepperSaysItsValueInWords:
        // "50" or "-5" says neither what it counts nor, aloud, its sign.
        return kind == .adjustable
          && !element.value.contains { $0.isLetter || "%٪".contains($0) }
      case .noDurationIsReadAsDigits:
        // "2:16" is spoken "two sixteen".
        return text.contains(/\d:\d\d/)
      case .noUnitIsShortened:
        // "10m" is spoken "ten meters", and "١٠ د" isn't spoken as minutes. Most voices know
        // "min", but not all, and the English one doesn't say "one minute" for "1 min".
        return Self.hasSingleLetterUnit(text) || text.contains(/\d\s*(?:hr|min|sec)s?\b/)
      case .noMinusSignIsLeftToTheVoice:
        // "-5 minutes" is spoken "five minutes".
        return text.contains(/(^|[^\p{L}\p{N}])(−|-\p{N})/)
      case .everyStopSaysSomething:
        // A group can leave its words to what's in it.
        return kind == .container
          ? saysNothing && !element.holdsOthers : kind != nil && kind != .macOS && saysNothing
      }
    }

    private static func hasSingleLetterUnit(_ text: String) -> Bool {
      let text = Array(text)
      return text.indices.contains { index in
        guard text[index].isNumber else { return false }
        let rest = text[(index + 1)...].drop { $0.isWhitespace }
        return rest.first?.isLetter == true && rest.dropFirst().first?.isLetter != true
      }
    }
  }

  /// What the elements of a kind have to tell.
  enum Kind: Equatable {
    /// Words alone.
    case text
    /// A name, and its state.
    case control
    /// A name, and its value in words: VoiceOver says the number of the others, or how far
    /// through its range it is.
    case adjustable
    /// A name, or it's hidden.
    case picture
    /// Nothing: it holds other elements.
    case container
    /// Nothing of ours: macOS makes it and VoiceOver names it.
    case macOS
  }

  /// The kinds of elements the Mac app has, by role, or by role and subrole where the role
  /// alone doesn't tell.
  private static let kinds: [String: Kind] = [
    "AXStaticText": .text, "AXHeading": .text,
    "AXButton": .control, "AXCheckBox": .control, "AXPopUpButton": .control,
    "AXTextField": .control, "AXRadioGroup": .control, "AXRadioButton": .control,
    "AXSlider": .adjustable, "AXIncrementor": .adjustable,
    "AXImage": .picture,
    "AXGroup": .container, "AXScrollArea": .container, "AXSplitGroup": .container,
    "AXOutline": .container, "AXRow": .container, "AXCell": .container,
    // The parts of a stepper, a slider, a scroll bar and a split view, a list's column beside
    // its rows, and the spinner.
    "AXButton/AXIncrementArrow": .macOS, "AXButton/AXDecrementArrow": .macOS,
    "AXButton/AXIncrementPage": .macOS, "AXButton/AXDecrementPage": .macOS,
    "AXValueIndicator": .macOS, "AXScrollBar": .macOS, "AXSplitter": .macOS,
    "AXColumn": .macOS, "AXBusyIndicator": .macOS,
  ]

  private static func kind(of element: SpokenElement) -> Kind? {
    kinds["\(element.role)/\(element.subrole ?? "")"] ?? kinds[element.role]
  }

  /// The one element of a screen that may break a rule, and why.
  struct Allowance: @unchecked Sendable {
    let rule: Rule
    let screen: String
    var languages: [AppLanguage] = [.english, .arabic]
    /// Its identifier, or all its text.
    let element: Regex<Substring>
    let reason: String

    func covers(_ element: SpokenElement, on screen: Screen) -> Bool {
      screen.name == self.screen && languages.contains(screen.language)
        && [element.identifier, element.text].contains { $0.wholeMatch(of: self.element) != nil }
    }
  }

  private static let allowances = [
    Allowance(
      rule: .noUnitIsShortened, screen: "Adjustments", languages: [.english],
      element: /Isha 120 min after .*/,
      reason: "A whole sentence, whose “120 min” the voices say as minutes.")
  ]

  @Test(arguments: Rule.allCases) func everyScreenKeeps(_ rule: Rule) {
    var screens: [String: [String]] = [:]
    for screen in Self.screens {
      for element in screen.elements where rule.isBroken(by: element, on: screen) {
        let isAllowed = Self.allowances.contains {
          $0.rule == rule && $0.covers(element, on: screen)
        }
        if !isAllowed { screens["\(element)", default: []].append("\(screen)") }
      }
    }
    for (element, screens) in screens.sorted(by: { $0.key < $1.key }) {
      Issue.record("\(element) in \(screens.joined(separator: "; "))")
    }
  }

  /// Each screen is read to its end. A tree that stays empty, or stops half way, would keep
  /// every rule.
  @Test func everyScreenIsReadToItsEnd() {
    for screen in Self.screens {
      #expect(screen.missing.isEmpty, "\(screen) doesn't say \(screen.missing)")
    }
  }

  /// VoiceOver moves through a screen that's laid out from right to left as it does from left
  /// to right, from the leading side. AppKit sorts what's in a scroll view or in a segmented
  /// control from left to right in either, so the order has to come from a group of SwiftUI's
  /// or from the control.
  @Test func everyScreenKeepsItsOrderFromRightToLeft() {
    let leftToRight = Self.screens.filter { $0.language == .english }
    let rightToLeft = Self.screens(in: .english, direction: .rightToLeft)
    #expect(leftToRight.map(\.name) == rightToLeft.map(\.name))
    for (screen, mirrored) in zip(leftToRight, rightToLeft) {
      // A widget's timer may reach its next minute between the two readings.
      func stops(_ screen: Screen) -> [String] {
        screen.elements.filter { ![.container, .macOS].contains(Self.kind(of: $0)) }
          .map { screen.timer.contains($0.text) ? "the timer" : "\($0)" }
      }
      let (expected, actual) = (stops(screen), stops(mirrored))
      let first = zip(expected, actual).first { $0 != $1 }.map { "\($1) instead of \($0)" }
      #expect(expected == actual, "\(screen.name): \(first ?? "more or fewer stops")")
    }
  }

  /// An allowance covers one element in each language: not none, once it's fixed, and not a
  /// second one that comes later.
  @Test func everyAllowanceCoversOneElement() {
    for allowance in Self.allowances {
      for language in allowance.languages {
        let covered = Self.screens.filter { $0.language == language }.flatMap { screen in
          screen.elements.filter {
            allowance.covers($0, on: screen) && allowance.rule.isBroken(by: $0, on: screen)
          }
        }
        #expect(covered.count == 1, "\(allowance.rule) in \(allowance.screen): \(covered)")
      }
    }
  }

  /// The names macOS gives the symbols the app's sources name, in each language, such as
  /// "Clear Night" for moon.stars: what VoiceOver says for a picture or a button without words
  /// of its own. The names the app has in its own texts are left out, such as "Stop".
  private static let symbolNames: [AppLanguage: [String]] = {
    var symbols: Set<String> = []
    for folder in ["Salah", "Shared"] {
      let directory = BaselineStore.repositoryRoot.appending(path: folder)
        .resolvingSymlinksInPath()
      let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
      for case let file as URL in files! where file.pathExtension == "swift" {
        let source = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        for literal in source.matches(of: /"([a-z][a-z0-9.]*)"/) {
          let name = String(literal.1)
          if NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil {
            symbols.insert(name)
          }
        }
      }
    }
    let pictures = VStack {
      ForEach(symbols.sorted(), id: \.self) { Image(systemName: $0) }
    }
    var names: [AppLanguage: [String]] = [:]
    for language in [AppLanguage.english, .arabic] {
      let own = catalogTexts(in: language).map { words(of: $0) }
      names[language] = Set(
        SpokenTree.elements(of: pictures, in: language.locale).map { words(of: $0.name) }
      ).filter { name in name != "  " && !own.contains { $0.contains(name) } }.sorted()
    }
    return names
  }()

  /// The app's texts in `language`, each plural form on its own.
  private static func catalogTexts(in language: AppLanguage) -> [String] {
    func texts(in entry: Any) -> [String] {
      guard let entry = entry as? [String: Any] else { return [] }
      return (entry["value"] as? String).map { [$0] } ?? entry.values.flatMap(texts(in:))
    }
    let file = BaselineStore.repositoryRoot.appending(path: "Salah/Resources/Localizable.xcstrings")
    let catalog = (try? Data(contentsOf: file)).flatMap {
      try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
    }
    let code = language.locale.language.languageCode?.identifier ?? ""
    return (catalog?["strings"] as? [String: [String: Any]] ?? [:]).values.flatMap {
      texts(in: ($0["localizations"] as? [String: Any])?[code] ?? [:])
    }
  }

  /// The words of `text` in lowercase, with a space around each, so that one is found whole.
  private static func words(of text: String) -> String {
    let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
    return " \(words.joined(separator: " ")) "
  }

  /// The rules find the faults they're there for. Each of these was in the app once, except the
  /// kinds no screen has yet.
  @Test func theRulesFindWhatTheyAreFor() {
    let english = Screen(name: "", language: .english, times: ["3:35 PM"])
    let arabic = Screen(name: "", language: .arabic, times: ["٣:٣٥ م"])
    func element(_ role: String, _ name: String = "", _ value: String = "") -> SpokenElement {
      SpokenElement(role: role, identifier: "", name: name, value: value)
    }
    func text(_ text: String) -> SpokenElement { element("AXStaticText", "", text) }
    var hinted = element("AXButton", "Alert for Asr", "on")
    hinted.help = "10m before"

    let faults: [(Rule, SpokenElement, Screen)] = [
      (.everyKindIsKnown, element("AXLevelIndicator", "Volume", "3"), english),
      (.everyKindIsKnown, element(""), english),
      (.noKeyIsReadForItsText, text("menu.duration.minutes 10"), english),
      (.noKeyIsReadForItsText, element("AXImage", "salah.asr"), arabic),
      (.everyControlAndPictureHasAName, element("AXPopUpButton", "", "Countdown"), english),
      (.noSymbolsOwnNameIsRead, element("AXImage", "Clear Night"), english),
      (.noSymbolsOwnNameIsRead, text("Clear Night Isha"), english),
      (.noSymbolsOwnNameIsRead, element("AXHeading", "ليلة صافية"), arabic),
      (.everySliderAndStepperSaysItsValueInWords, element("AXIncrementor", "Fajr", "-5"), english),
      (.noDurationIsReadAsDigits, text("in 2:16"), english),
      (.noDurationIsReadAsDigits, text("بعد ٢:١٦"), arabic),
      (.noUnitIsShortened, text("10m before"), english),
      (.noUnitIsShortened, text("1 hr ago"), english),
      (.noUnitIsShortened, text("قبل ١٠ د"), arabic),
      (.noUnitIsShortened, hinted, english),
      (.noMinusSignIsLeftToTheVoice, text("-5 min"), english),
      (.noMinusSignIsLeftToTheVoice, text("− ٣ أيام"), arabic),
      (.everyStopSaysSomething, text("—"), english),
      (.everyStopSaysSomething, element("AXHeading"), english),
      (.everyStopSaysSomething, element("AXGroup"), english),
    ]
    for (rule, element, screen) in faults {
      #expect(rule.isBroken(by: element, on: screen), "\(rule): \(element)")
    }
    #expect(Set(faults.map(\.0)) == Set(Rule.allCases))

    var group = element("AXGroup")
    group.holdsOthers = true
    let fine = [
      text("Begins at 3:35 PM"), text("in 2 hours, 16 minutes"), text("1 hour ago"),
      text("10-12 June"), element("AXIncrementor", "Fajr", "minus 5 minutes"),
      element("AXSlider", "مستوى الصوت", "٥٠٪"), element("AXButton", "Alert for Asr", "on"),
      element("AXButton", "Stop"), group,
    ]
    for element in fine {
      for rule in Rule.allCases {
        #expect(!rule.isBroken(by: element, on: english), "\(rule): \(element)")
      }
    }
  }

  // MARK: - What the screens say

  /// The sidebar tells which pane is selected.
  @Test func theSidebarSaysWhichPaneIsSelected() throws {
    let host = ScreenHost(language: .english)
    for pane in WindowPane.allCases {
      host.readSidebar(selecting: pane)
      // A row, then what's in it.
      let elements = try #require(host.screens.last).elements
      let selected = elements.indices.filter {
        elements[$0].role == "AXRow" && elements[$0].isSelected
      }
      #expect(selected.count == 1)
      let text = selected.first.flatMap { row in
        elements[row...].first { $0.role == "AXStaticText" }?.text
      }
      #expect(text == localizedString(dynamicKey: pane.titleKey, locale: host.language.locale))
    }
  }

  /// Today reads the card of the next prayer, then the day's prayers row by row, then the note
  /// on the menu bar with its button last, as it's seen from the leading side: on the right in
  /// Arabic.
  @Test(arguments: [AppLanguage.english, .arabic])
  func todayReadsTheNextPrayerThenTheDaysPrayers(_ language: AppLanguage) throws {
    let today = try Self.screen("Today, idle", in: language)
    let note = [
      "settings.general.menubar", "today.keepsRunning.title", "today.keepsRunning.detail",
      "menu.quit",
    ]
    let parts = today.elements.compactMap { element -> String? in
      if element.role == "AXButton", element.identifier == "bell.fill" { return "alert" }
      if element.identifier.hasPrefix("menu.") {
        return element.identifier.replacing(/^menu\./, with: "")
      }
      return note.first {
        element.text
          == localizedString(dynamicKey: $0, locale: language.locale)
          .withoutDirectionMarks
      }
    }
    #expect(
      parts == [
        "header", "hero.name", "hero.time", "hero.duration", "hero.footer",
        "row.fajr.passed.name", "row.fajr.passed.time", "alert",
        "row.sunrise.passed.name", "row.sunrise.passed.time",
        "row.dhuhr.passed.name", "row.dhuhr.passed.detail", "row.dhuhr.passed.time", "alert",
        "row.asr.next.name", "row.asr.next.detail", "row.asr.next.time", "alert",
        "row.maghrib.upcoming.name", "row.maghrib.upcoming.time", "alert",
        "row.isha.upcoming.name", "row.isha.upcoming.time", "alert",
      ] + note)
  }

  static let widgetSizes: [(name: String, size: SalahWidgetSize)] = [
    ("small", .small), ("medium", .medium), ("large", .large), ("extra large", .extraLarge),
  ]

  /// Every size of the widget reads the next prayer and the time until it, then the day's
  /// prayers, not across both, and its timer in words.
  @Test(arguments: [AppLanguage.english, .arabic])
  func theWidgetReadsTheNextPrayerThenTheDaysPrayers(_ language: AppLanguage) throws {
    let isArabic = language == .arabic
    let hero =
      isArabic
      ? ["الصلاة القادمة", "العصر", "ساعتان و١٦ دقيقة"]
      : ["Next prayer", "Asr", "2 hours, 16 minutes"]
    let prayers =
      isArabic
      ? ["الفجر", "الشروق", "الظهر", "العصر", "المغرب", "العشاء"]
      : ["Fajr", "Sunrise", "Dhuhr", "Asr", "Maghrib", "Isha"]
    for (name, _) in Self.widgetSizes {
      let said = try Self.screen("Widget, \(name), idle", in: language).elements.map(\.text)
        .filter { !$0.isEmpty }
      let start = try #require(said.firstIndex(of: hero[0]), "\(name): \(said)")
      #expect(Array(said[start...].prefix(3)) == hero, "\(name)")
      // On the desktop the words count on with the digits. All the rest is the same.
      let running = try Self.screen("Running widget, \(name), idle", in: language)
      #expect(
        running.elements.map { running.timer.contains($0.text) ? hero[2] : $0.text }
          .filter { !$0.isEmpty } == said, "\(name): \(running.timer)")
      guard name != "small" else { continue }
      let rows = said[(start + 3)...].compactMap { text in
        prayers.first { text.hasPrefix($0) }
      }
      #expect(rows == prayers, "\(name)")
    }
  }

  /// A stepper says what its row shows, with the unit and the minus in words.
  @Test func theSteppersSayTheirMinutesAndDaysInWords() throws {
    let expected: [(AppLanguage, String, [String])] = [
      (
        .english, "Adjustments",
        [
          "Hijri date offset, minus 1 day", "Fajr, minus 5 minutes", "Sunrise, 0 minutes",
          "Dhuhr, 0 minutes", "Asr, 0 minutes", "Maghrib, 0 minutes", "Isha, 2 minutes",
        ]
      ),
      (
        .arabic, "Adjustments",
        [
          "تعديل التاريخ الهجري, ناقص يوم", "الفجر, ناقص ٥ دقائق", "الشروق, ٠ دقيقة",
          "الظهر, ٠ دقيقة", "العصر, ٠ دقيقة", "المغرب, ٠ دقيقة", "العشاء, دقيقتان",
        ]
      ),
      (
        .english, "Notifications, fajr", ["Minutes before, 90 minutes", "Minutes after, 5 minutes"]
      ),
      (.arabic, "Notifications, fajr", ["عدد الدقائق, ٩٠ دقيقة", "عدد الدقائق, ٥ دقائق"]),
    ]
    for (language, screen, steppers) in expected {
      let elements = try Self.screen(screen, in: language).elements
      #expect(elements.filter { $0.role == "AXIncrementor" }.map(\.text) == steppers)
    }
  }

  /// The prayer picker is a group of choices named for what it chooses, from Fajr to Jumu'ah in
  /// either direction. A prayer that shows a muted bell says so.
  @Test func thePrayerPickerSaysItsNameAndWhichPrayersAreMuted() throws {
    for (language, name, prayers) in [
      (
        AppLanguage.english, "Prayer",
        ["Fajr", "Sunrise, Alert off", "Dhuhr", "Asr", "Maghrib", "Isha", "Jumu’ah"]
      ),
      (
        .arabic, "الصلاة",
        ["الفجر", "الشروق، التنبيه مُعطّل", "الظهر", "العصر", "المغرب", "العشاء", "الجمعة"]
      ),
    ] {
      let elements = try Self.screen("Notifications, fajr", in: language).elements
      let group = try #require(elements.firstIndex { $0.role == "AXRadioGroup" })
      #expect(elements[group].name == name)
      #expect(elements.filter { $0.role == "AXRadioButton" }.map(\.name) == prayers)
      #expect(elements[group + 1].role == "AXRadioButton")
    }
  }

  /// A place in the southern or the western half of the world keeps its minus.
  @Test func coordinatesSayTheirMinus() throws {
    for (language, text) in [
      (AppLanguage.english, "minus 22.9068, minus 43.1729"),
      (.arabic, "ناقص ٢٢٫٩٠٦٨، ناقص ٤٣٫١٧٢٩"),
    ] {
      let elements = try Self.screen("Location, searching", in: language).elements
      #expect(elements.contains { $0.value == text }, "\(elements.map(\.text))")
    }
  }

  /// General's preview of the menu bar item says what the item itself says.
  @Test func theMenuBarPreviewSaysWhatTheItemSays() throws {
    for (language, said) in [
      (AppLanguage.english, ", Isha in 34 minutes"), (.arabic, "، العشاء بعد ٣٤ دقيقة"),
    ] {
      // The app's name is in its Info.plist's strings, which the tests don't have.
      let text = MenuBarItem.appName(locale: language.locale) + said
      let elements = try Self.screen("General", in: language).elements
      #expect(elements.contains { $0.text == text }, "\(elements.map(\.text))")
    }
  }

  /// The rows and the card's reminders say their durations in words.
  @Test func theDropdownSaysItsDurationsInWords() throws {
    let expected: [(AppLanguage, String, String, String)] = [
      (.english, "countUp", "menu.row.asr.next.detail", "in 3 hours, 12 minutes"),
      (.english, "countUp", "menu.row.dhuhr.current.detail", "4 minutes ago"),
      (.english, "twoMinutesLeft", "menu.row.asr.next.detail", "in 2 minutes"),
      (.english, "idle", "menu.row.dhuhr.passed.detail", "1 hour ago"),
      (.english, "longReminder", "menu.hero.footer", "Reminder 1 hour, 30 minutes before"),
      (.english, "playingPreReminder", "menu.hero.footer", "10 minutes before"),
      (.english, "playingPostReminder", "menu.hero.footer", "5 minutes after"),
      (.arabic, "countUp", "menu.row.asr.next.detail", "بعد ٣ ساعات و١٢ دقيقة"),
      (.arabic, "countUp", "menu.row.dhuhr.current.detail", "منذ ٤ دقائق"),
      (.arabic, "twoMinutesLeft", "menu.row.asr.next.detail", "بعد دقيقتين"),
      (.arabic, "idle", "menu.row.dhuhr.passed.detail", "منذ ساعة"),
      (.arabic, "longReminder", "menu.hero.footer", "تذكير قبل ساعة و٣٠ دقيقة"),
      (.arabic, "playingPreReminder", "menu.hero.footer", "قبل ١٠ دقائق"),
      (.arabic, "playingPostReminder", "menu.hero.footer", "بعد ٥ دقائق"),
    ]
    for (language, state, identifier, text) in expected {
      let elements = try Self.screen("Dropdown, \(state)", in: language).elements
      #expect(elements.first { $0.identifier == identifier }?.text == text)
    }
    // The rows take hours with minutes from SalahKit, and the card and the menu bar item take
    // every duration from it. Its Arabic word for two doesn't have the ending it takes after
    // "in", "before" and "since" yet: https://github.com/salah-kit/Salah/issues/107.
    let elements = try Self.screen("Dropdown, idle", in: .arabic).elements
    withKnownIssue {
      #expect(
        elements.first { $0.identifier == "menu.row.asr.next.detail" }?.text
          == "بعد ساعتين و١٦ دقيقة")
    }
  }

  // MARK: - The screens

  /// A screen in one state, as VoiceOver finds it.
  struct Screen: CustomStringConvertible {
    let name: String
    let language: AppLanguage
    /// The clock times it shows.
    let times: [String]
    /// What a widget's running timer on it could say while the screen was read.
    var timer: Set<String> = []
    var elements: [SpokenElement] = []
    /// What it had to say and didn't.
    var missing: [String] = []

    var description: String { "\(name) (\(language.rawValue))" }
  }

  /// Every screen in every state, in English and in Arabic.
  private static let screens = screens(in: .english) + screens(in: .arabic)

  private static func screens(
    in language: AppLanguage, direction: LayoutDirection? = nil
  ) -> [Screen] {
    AppLanguageScope.with(language) {
      let host = ScreenHost(language: language, direction: direction)
      host.readSidebar(selecting: .today)
      for pane in WindowPane.allCases { host.read(pane) }
      host.readDropdown()
      host.readWidgets()
      host.readWelcomeAndNote()
      return host.screens
    }
  }

  private static func screen(_ name: String, in language: AppLanguage) throws -> Screen {
    try #require(screens.first { $0.name == name && $0.language == language })
  }

  /// Hosts the screens in one language, with every row and message a setting can bring up.
  private final class ScreenHost {
    let language: AppLanguage
    /// The language's own direction, unless it's given.
    let direction: LayoutDirection?
    private(set) var screens: [Screen] = []
    private let preferences = Preferences.shared

    init(language: AppLanguage, direction: LayoutDirection? = nil) {
      self.language = language
      self.direction = direction
    }

    /// Reads `view` once it says each of `texts`, the last thing it has to say among them.
    private func add(
      _ name: String, until texts: [String], showing display: SalahDisplay? = nil,
      lastKnown: PrayerDay? = nil, width: CGFloat = 700, _ view: some View
    ) {
      func missing(from elements: [SpokenElement]) -> [String] {
        let said = elements.map(\.text)
        return texts.map(\.withoutDirectionMarks).filter { !said.contains($0) }
      }
      let start = Date()
      let elements = SpokenTree.elements(
        of: view, in: language.locale, direction: direction, width: width,
        until: { missing(from: $0).isEmpty })
      let timer = display?.focus.map { self.timer(for: $0.event.time, from: start, to: Date()) }
      let events =
        [display?.listedDay, display?.nextDay, lastKnown].flatMap { $0?.events ?? [] }
        + [display?.focus?.event].compactMap { $0 }
      // The longer first: "11:35 PM" before "1:35 PM", which is in it.
      let times = events.compactMap { display?.timeText(of: $0).withoutDirectionMarks }
        .sorted { $0.count > $1.count }
      screens.append(
        Screen(
          name: name, language: language, times: times, timer: timer ?? [], elements: elements,
          missing: missing(from: elements)))
    }

    /// What a running timer says from `start` to `end`, a text for each minute. It runs on the
    /// Mac's own clock, and the fixture's day is long past, so it says how long ago `prayer` was.
    private func timer(for prayer: Date, from start: Date, to end: Date) -> Set<String> {
      let minutes = [start, end].map { Int($0.timeIntervalSince(prayer) / 60) }
      let format = Duration.UnitsFormatStyle(
        allowedUnits: [.hours, .minutes], width: .wide, zeroValueUnits: .show(length: 1)
      ).locale(language.locale)
      return Set(
        (minutes[0]...minutes[1]).map {
          Duration.seconds($0 * 60).formatted(format).withoutDirectionMarks
        })
    }

    private func text(_ key: String) -> String {
      localizedString(dynamicKey: key, locale: language.locale)
    }

    func readSidebar(selecting pane: WindowPane) {
      let navigation = WindowNavigation()
      navigation.pane = pane
      add(
        "Sidebar, \(pane)", until: WindowPane.allCases.map { text($0.titleKey) },
        WindowSidebar(navigation: navigation))
    }

    /// A pane, with the settings that bring up all its rows.
    func read(_ pane: WindowPane) {
      let settings = SettingsScope()
      defer { settings.restore() }
      switch pane {
      case .today:
        // Its card and rows are the dropdown's, which is read in every state.
        for (state, display, _) in states
        where ["\(SpecState.idle)", "unknownNext", "unavailable"].contains(state) {
          add(
            "Today, \(state)", until: [text("menu.quit"), text("today.keepsRunning.detail")],
            showing: display, width: 560, TodayContent(display: display))
        }

      case .general:
        settings.set(\.displayIcon, true)
        settings.set(\.displayNextPrayer, true)
        add(
          "General", until: [text("settings.general.launchAtLogin")],
          SettingsForm { GeneralContent() })

      case .location:
        // A place south of the equator and west of Greenwich, whose coordinates have signs.
        settings.set(\.city, "Rio de Janeiro")
        settings.set(\.latitude, -22.9068)
        settings.set(\.longitude, -43.1729)
        settings.set(\.useCurrentLocation, true)
        FailureReporter.shared.report(LocationFailure.denied, waiting: true, domain: .location)
        add(
          "Location, denied", until: [text("settings.location.timeZone")],
          SettingsForm { LocationContent() })
        FailureReporter.shared.clearNotice(.location)
        settings.set(\.useCurrentLocation, false)
        let search = LocationSearchService()
        search.searchText = "Rio"
        search.isSearching = true
        search.errorMessage = "No results"
        add(
          "Location, searching", until: [text("settings.location.timeZone")],
          SettingsForm { LocationContent(locationSearch: search) })

      case .calculation:
        settings.set(\.methodPreference, .custom)
        add(
          "Calculation", until: [text("settings.calc.highLat.rule")],
          SettingsForm { CalculationContent() })

      case .adjustments:
        settings.set(\.hijriOffset, -1)
        settings.set(\.fajrAdjustment, -5)
        settings.set(\.ishaAdjustment, 2)
        add(
          "Adjustments", until: [text("settings.adj.offsetsFooter")],
          SettingsForm { AdjustmentsContent() })

      case .notifications:
        var config = preferences.config(for: .fajr)
        config.alertEnabled = true
        config.preReminderEnabled = true
        config.preReminderOffset = 90
        config.postReminderEnabled = true
        config.postReminderOffset = 5
        config.postReminderSound = .custom(
          CustomAdhanFile(fileName: "Gone.wav", bookmarkData: Data()))
        settings.set(\.notificationSettings, [:])
        preferences.setConfig(config, for: .fajr)
        settings.set(\.jumuahOverrideEnabled, true)
        let denied = NotificationPermissionSource(
          read: { NotificationPermission(status: .denied) }, request: {})
        for (name, target) in [("fajr", NotificationTarget.prayer(.fajr)), ("jumuah", .jumuah)] {
          add(
            "Notifications, \(name)",
            until: [text("settings.notif.remindAfter"), text("settings.notif.permission.denied")],
            SettingsForm { NotificationsContent(permissionSource: denied, target: target) })
        }
        add(
          "Notifications, previewing a sound", until: [text("settings.notif.preview.stop")],
          SettingsForm {
            SoundPickerRow(
              sound: .constant(.softTone), isPreviewing: true, isSilentMode: false,
              onPreviewToggle: {}, onSoundChanged: {})
          })

      case .appearance:
        let mirrored = preferences.mirroredSettings
        let asr = Fixture.time(.asr)
        for (name, date) in [
          ("Appearance", asr.adding(minutes: -136)),
          ("Appearance, after a prayer", asr.adding(minutes: 5)),
        ] {
          add(
            name, until: [text("settings.appearance.preview.caption")],
            showing: SalahDisplay(date: date, settings: mirrored, schedule: mirrored.schedule),
            SettingsForm { AppearanceContent(date: date) })
        }
      }
    }

    func readDropdown() {
      for (state, display, lastKnownDay) in states {
        let attention =
          state == "\(SpecState.needsAttention)"
          ? localizedString(LocationFailure.denied.bannerTitleKey, locale: display.locale) : nil
        add(
          "Dropdown, \(state)", until: [text("menu.quit")], showing: display,
          lastKnown: lastKnownDay?.day,
          MenuDropdownContent(
            display: display, lastKnownDay: lastKnownDay, attention: attention))
      }
    }

    /// Every size of the widget in every state, its timer held still, and counting down and up.
    func readWidgets() {
      for (state, display, _) in states {
        for (name, size) in SpokenInterfaceTests.widgetSizes {
          let face = WidgetContentView(display: display, size: size)
          // The small one ends with the next prayer, the others with the day's last, if known.
          var last = display.focus.map { display.name(of: $0.event) } ?? display.labels.nextUnknown
          if name != "small", let event = display.listedDay?.events.last {
            last = LocationText.pair(
              display.name(of: event), display.timeText(of: event), locale: display.locale)
          }
          let width = size.desktopPointSize.width
          add(
            "Widget, \(name), \(state)", until: [last], showing: display, width: width,
            face.environment(\.salahTimerPause, display.date))
          guard ["\(SpecState.idle)", "\(SpecState.countUp)"].contains(state) else { continue }
          add(
            "Running widget, \(name), \(state)", until: [last], showing: display, width: width,
            face)
        }
      }
    }

    func readWelcomeAndNote() {
      let preferences = Preferences(defaults: ScratchDefaults().defaults)
      let session = OnboardingSession.answered(preferences, language: language)
      preferences.findMakkah()
      for page in session.flow.pages {
        add(
          "Welcome, \(page)",
          until: [text(page == .ready ? "onboarding.ready.start" : "onboarding.continue")],
          showing: page == .ready ? session.display(at: BaselineWelcome.moment) : nil,
          OnboardingView(session: session)
            .environment(\.salahTimerPause, BaselineWelcome.moment))
        _ = session.flow.advance()
      }
      add("Closing note", until: [text("note.gotIt")], CloseNoteView {})
    }

    /// The moments the dropdown and Today show: the baselines' states, and the days the
    /// schedule can't give in full.
    private lazy var states:
      [(name: String, display: SalahDisplay, lastKnown: PrayerDayAvailability?)] = {
        let inLanguage: Baseline.Language = language == .arabic ? .ar : .en
        var states = SpecState.allCases.filter(\.onMenu).map {
          (
            name: "\($0)", display: BaselinePipeline.display(for: $0, language: inLanguage),
            lastKnown: PrayerDayAvailability?.none
          )
        }
        let known = BaselinePipeline.display(for: .idle, language: inLanguage)
        if let day = known.listedDay {
          // Nothing tells when Sunrise and Isha are; after Maghrib, the next prayer's unknown.
          let events = day.events.filter { $0.kind != .sunrise && $0.kind != .isha }
          let source = PreviewSource(days: [day.day: events])
          let schedule = PrayerSchedule(source: source, location: known.settings.location)
          let listed = PrayerDayAvailability.available(
            PrayerDay(day: day.day, timeZone: day.timeZone, events: events),
            coverage: .partial(
              missing: [.sunrise: .calculationUnavailable, .isha: .calculationUnavailable]))
          let evening = events[events.count - 1].time.adding(minutes: 60)
          for (name, date) in [("partial", known.date), ("unknownNext", evening)] {
            let state = schedule.state(at: date, through: date.adding(minutes: 24 * 60))
            let display = SalahDisplay(
              date: date, settings: known.settings, day: listed, state: state)
            states.append((name, display, nil))
          }
        }
        // A reminder an hour and a half before Asr, and Asr two minutes away.
        var longReminder = known
        longReminder.settings.alerts[.asr] = PrayerAlerts(alert: true, beforeMinutes: 90)
        states.append(("longReminder", longReminder, nil))
        states.append(
          (
            "twoMinutesLeft",
            SalahDisplay(
              date: Fixture.time(.asr).adding(minutes: -2), settings: known.settings,
              schedule: known.settings.schedule), nil
          ))
        var unavailable = known
        unavailable.day = .unavailable(.calculationUnavailable)
        states.append(("unavailable", unavailable, nil))
        states.append(("lastKnown", unavailable, known.day))
        return states
      }()
  }

  /// Settings of `Preferences.shared`, which the panes read, changed for a while.
  private final class SettingsScope {
    private var undo: [() -> Void] = []

    func set<Value>(_ setting: ReferenceWritableKeyPath<Preferences, Value>, _ value: Value) {
      let before = Preferences.shared[keyPath: setting]
      undo.append { Preferences.shared[keyPath: setting] = before }
      Preferences.shared[keyPath: setting] = value
    }

    func restore() {
      for change in undo.reversed() { change() }
      undo = []
    }
  }
}
