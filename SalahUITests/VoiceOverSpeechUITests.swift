import AppKit
import SalahCore
import XCTest

/// What VoiceOver says for Salah's window, pane by pane, and for the menu-bar dropdown, in
/// English and in Arabic, through the VoiceOver service of macOS 27's XCTest
/// (`XCUIDevice.voiceOverService`). Each test attaches what it heard, and prints it as it
/// goes, for a person to read: whether it sounds natural is what #17 asks one to judge.
///
/// Each test turns VoiceOver on and moves it as VO-Right Arrow, VO-Shift-Down Arrow and
/// VO-Shift-Up Arrow do; VO-Space, Escape, Return and the arrow keys reach VoiceOver as
/// key presses. VoiceOver speaks aloud while a test runs and reads whichever app is in
/// front, so leave the Mac alone, with Do Not Disturb on, until the tests end. A test keeps
/// only what VoiceOver says after its own moves in the window it reads, and, after a key
/// press, the exact words it waits for, while Salah is in front with that window open; it
/// fails at the first move after that stops holding. Speech VoiceOver makes for another app
/// right after a move, such as a notification it reads out, can still be kept (`Speech`).
/// A test turns VoiceOver on and off itself. They launch Salah as `Launch` does: Makkah with
/// Salah's default calculation, English, muted, every alert off but the ones a test turns
/// on, in a scratch preferences suite.
///
/// They skip before macOS 27, which the service needs, on a Mac that isn't in English, when
/// VoiceOver is already on, and when it doesn't turn on. The dropdown tests also skip when
/// the menu bar is full, as `SalahUITests` does (#14).
final class VoiceOverSpeechUITests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  static let needsMacOS27 = "XCTest's VoiceOver service needs macOS 27."

  // MARK: - The whole window

  // Each test reads one pane from its first item to its last, groups included, so that a run
  // can stop between any two of them.

  @MainActor func testTodayInEnglish() throws { try assertReading(.today, in: Self.english) }
  @MainActor func testTodayInArabic() throws { try assertReading(.today, in: Self.arabic) }
  @MainActor func testGeneralInEnglish() throws { try assertReading(.general, in: Self.english) }
  @MainActor func testGeneralInArabic() throws { try assertReading(.general, in: Self.arabic) }
  @MainActor func testLocationInEnglish() throws {
    try assertReading(.location, in: Self.english)
  }
  @MainActor func testLocationInArabic() throws { try assertReading(.location, in: Self.arabic) }
  @MainActor func testCalculationInEnglish() throws {
    try assertReading(.calculation, in: Self.english)
  }
  @MainActor func testCalculationInArabic() throws {
    try assertReading(.calculation, in: Self.arabic)
  }
  @MainActor func testAdjustmentsInEnglish() throws {
    try assertReading(.adjustments, in: Self.english)
  }
  @MainActor func testAdjustmentsInArabic() throws {
    try assertReading(.adjustments, in: Self.arabic)
  }
  @MainActor func testNotificationsInEnglish() throws {
    try assertReading(.notifications, in: Self.english)
  }
  @MainActor func testNotificationsInArabic() throws {
    try assertReading(.notifications, in: Self.arabic)
  }
  @MainActor func testAppearanceInEnglish() throws {
    try assertReading(.appearance, in: Self.english)
  }
  @MainActor func testAppearanceInArabic() throws {
    try assertReading(.appearance, in: Self.arabic)
  }

  /// Reads `pane` in `language`. VoiceOver says everything the pane's accessibility tree holds
  /// and the words expected of it, leaves no minus to the voice, which doesn't say it, and
  /// says no control without its name.
  @MainActor
  private func assertReading(_ pane: ReadPane, in language: Language) throws {
    guard #available(macOS 27.0, *) else { throw XCTSkip(Self.needsMacOS27) }
    let reading = try read(pane, in: language)
    let items = reading.items
    let heard = items.joined(separator: "\n")
    continueAfterFailure = true
    XCTAssertFalse(reading.elements.isEmpty, "The pane isn't in the window's tree.")
    XCTAssertEqual(reading.unheard, [], "VoiceOver passed over these in\n\(heard)")
    for words in Self.expected(in: pane, language) {
      XCTAssertTrue(Self.holds(items, words), "VoiceOver didn't say \(words) in\n\(heard)")
    }
    for said in items {
      XCTAssertFalse(
        said.contains(/(^|[^\p{L}\p{N}])(−|-\p{N})/), "The minus of “\(said)” isn't spoken")
      XCTAssertFalse(
        reading.isNameless(said), "“\(said)” is a control without its name in\n\(heard)")
    }
    if pane == .general {
      XCTAssertNotNil(reading.sidebar, "VoiceOver didn't say which pane the sidebar has selected")
    }
    if pane == .today {
      // The next prayer's card first, then the day's prayers: not across both. The note on the
      // menu bar comes last, and its button after its text.
      let card = items.firstIndex { $0.contains(language.remaining) }
      let fajr = items.firstIndex(of: language.names.name(of: .fajr))
      XCTAssertLessThan(try XCTUnwrap(card, heard), try XCTUnwrap(fajr, heard), heard)
      XCTAssertEqual(items.last.map(Self.letters), Self.letters(language.quitSpoken), heard)
    }
    if pane == .appearance {
      let shown = try XCTUnwrap(ISO8601DateFormatter().date(from: Self.moment))
      let day = CivilDay(containing: shown, in: Self.makkah)
      let around = Self.events(
        from: shown.addingTimeInterval(-86_400), through: shown.addingTimeInterval(86_400))
      for event in around where event.scheduleDay == day {
        // A row reads "Fajr, 4:11 AM"; the last one that passed has its "1 hr ago" in between.
        let (name, time) = (language.names.name(of: event), Self.time(event.time, in: language))
        XCTAssertTrue(
          items.contains { $0.hasPrefix(name) && $0.hasSuffix(time) },
          "\(name) at \(time)\n\(heard)"
        )
      }
    }
  }

  // MARK: - Settings

  /// Settings → Location, with automatic location off: VoiceOver reads the time zone's row,
  /// then its pop-up as the zone, the name and the role. VO-Space opens the pop-up's menu
  /// of every zone, and Escape closes it on the same zone.
  ///
  /// VoiceOver names a Settings pop-up after its row's label, so it reads "Time zone" even
  /// without the pop-up's own name, which `SettingsAccessibilityUITests` checks.
  @MainActor
  func testTimeZonePopUpSaysTheZoneThenItsName() throws {
    guard #available(macOS 27.0, *) else { throw XCTSkip(Self.needsMacOS27) }
    let pane = try openPane("Location", heading: "Detection")
    let (app, speech) = (pane.app, pane.speech)
    try speech.next { $0 == "Time zone" }
    XCTAssertEqual(try speech.next(), "Riyadh Time zone pop up button", speech.log)

    app.typeKey(" ", modifierFlags: [.control, .option])
    try speech.waitFor { $0 == "menu (\(TimeZone.knownTimeZoneIdentifiers.count) items)" }
    let riyadh = app.menuItems["Riyadh"]
    XCTAssertTrue(riyadh.exists, speech.log)
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(Self.eventually { !riyadh.exists }, speech.log)
    XCTAssertEqual(pane.settings.popUpButtons["Time zone"].value as? String, "Riyadh")
    // VoiceOver stays on the pop-up, which reads the same zone.
    XCTAssertEqual(try speech.previous(), "Time zone", speech.log)
    var restored = try speech.next()
    if restored == "application Automation Running" {
      // XCTest's own status can briefly replace the utterance for this move.
      // Re-read the same adjacent label and control in Salah's focused window.
      XCTAssertEqual(try speech.previous(), "Time zone", speech.log)
      restored = try speech.next()
    }
    XCTAssertEqual(restored, "Riyadh Time zone pop up button", speech.log)
  }

  /// VoiceOver changes a pop-up's choice and changes it back, as #17 asks a person to try:
  /// VO-Space opens Settings → General's name style, the arrow keys move through its three
  /// choices, which VoiceOver reads, and Return chooses one.
  @MainActor
  func testVoiceOverChangesTheNameStyleAndBack() throws {
    guard #available(macOS 27.0, *) else { throw XCTSkip(Self.needsMacOS27) }
    let pane = try openPane("General", heading: "Language")
    let (app, speech) = (pane.app, pane.speech)
    try speech.next { $0 == "Full name Name pop up button" }
    let nameStyle = pane.settings.popUpButtons["settings.general.nameStyle"]
    XCTAssertEqual(nameStyle.value as? String, "Full name", speech.log)

    app.typeKey(" ", modifierFlags: [.control, .option])
    try speech.waitFor { $0 == "menu (3 items)" }
    app.typeKey(.downArrow, modifierFlags: [])
    try speech.waitFor { $0 == "✓ Full name" }
    app.typeKey(.downArrow, modifierFlags: [])
    try speech.waitFor { $0 == "Abbreviation" }
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(Self.eventually { nameStyle.value as? String == "Abbreviation" }, speech.log)

    app.typeKey(" ", modifierFlags: [.control, .option])
    try speech.waitFor { $0 == "menu (3 items)" }
    app.typeKey(.downArrow, modifierFlags: [])
    try speech.waitFor { $0 == "Full name" }
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(Self.eventually { nameStyle.value as? String == "Full name" }, speech.log)
  }

  /// Settings → Notifications, with Fajr's alert on: the prayer picker is a group named
  /// "Prayer" whose radio buttons say which prayer is selected and which have every alert off,
  /// and the alert's sound pop-up reads as its choice, its name and its role.
  @MainActor
  func testNotificationsPickersSayTheirChoiceAndName() throws {
    guard #available(macOS 27.0, *) else { throw XCTSkip(Self.needsMacOS27) }
    let pane = try openPane(
      "Notifications", heading: "Sound",
      arguments: Launch.arguments(alerts: [.fajr: ["alertEnabled": true]])
    )
    let speech = pane.speech
    try speech.next { $0.contains("Prayer 7 items") }
    let opening = try speech.enter()
    XCTAssertTrue(opening.contains("Fajr selected radio button"), speech.log)
    XCTAssertTrue(try speech.next().hasPrefix("Sunrise, Alert off radio button"), speech.log)
    pane.app.typeKey(" ", modifierFlags: [.control, .option])
    let sunrise = pane.settings.radioButtons["Sunrise, Alert off"]
    XCTAssertTrue(Self.eventually { sunrise.value as? NSNumber == 1 })
    try speech.previous()
    pane.app.typeKey(" ", modifierFlags: [.control, .option])
    XCTAssertTrue(Self.eventually { pane.settings.radioButtons["Fajr"].value as? NSNumber == 1 })
    try speech.leave()
    try speech.next { $0 == "Sound" }
    XCTAssertEqual(try speech.next(), "System default Sound pop up button", speech.log)
  }

  // MARK: - Dropdown

  /// The dropdown, in English: VoiceOver reads each prayer's name, then its time, names the
  /// alert toggles by their prayer and state, and reads the countdown in words: "Isha ·
  /// 1 hour, 10 minutes remaining".
  @MainActor
  func testDropdownSaysThePrayersAndTheCountdownInEnglish() throws {
    guard #available(macOS 27.0, *) else { throw XCTSkip(Self.needsMacOS27) }
    try assertDropdownSpeech(in: Self.english)
  }

  /// The dropdown, in Arabic: the same, in Salah's Arabic, "العشاء · ساعة و١١ دقيقة حتى دخول
  /// الوقت", with Salah's Arabic role names, such as "زر" for a button.
  @MainActor
  func testDropdownSaysThePrayersAndTheCountdownInArabic() throws {
    guard #available(macOS 27.0, *) else { throw XCTSkip(Self.needsMacOS27) }
    try assertDropdownSpeech(in: Self.arabic)
  }

  @available(macOS 27.0, *)
  @MainActor
  private func assertDropdownSpeech(in language: Language) throws {
    let app = XCUIApplication()
    app.launchArguments = Self.launch([
      "-salah.appLanguage": language.setting, "-AppleLanguages": "(\(language.code))",
      "-salah.closeNoteShown": "YES",
    ])
    app.launch()
    addTeardownBlock { @MainActor in app.terminate() }
    app.activate()
    app.closeWindowToMenuBar()
    let statusItem = app.statusItems.firstMatch
    XCTAssertTrue(statusItem.waitForExistence(timeout: 30))
    try XCTSkipUnless(
      SalahUITests.canClick(statusItem.frame),
      "The menu bar is full: macOS put Salah's status item behind the camera housing.")
    try XCTSkipUnless(
      statusItem.isHittable,
      "The menu bar is full: macOS put Salah's status item in its overflow.")

    statusItem.click()
    let dropdown = app.dialogs.containing(.button, identifier: "menu.quit").firstMatch
    XCTAssertTrue(dropdown.waitForExistence(timeout: 10), app.dialogs.debugDescription)
    let quit = dropdown.buttons["menu.quit"]
    XCTAssertEqual(quit.label, language.quit)
    XCTAssertEqual(dropdown.title, language.code == "ar" ? "صلاة" : "Salah")
    statusItem.click()
    XCTAssertTrue(dropdown.waitForNonExistence(timeout: 10))
    let focus = NSPredicate(format: "hasKeyboardFocus == true")
    let focused = app.dialogs.matching(focus).containing(.button, identifier: "menu.quit")
      .firstMatch
    let focusedChild = dropdown.descendants(matching: .any).matching(focus).firstMatch
    let isOpen: @MainActor () -> Bool = {
      dropdown.exists && !app.salahWindow.exists && (focused.exists || focusedChild.exists)
    }
    let speech = try Speech.start(in: self, reading: "the dropdown", while: isOpen)
    statusItem.click()
    XCTAssertTrue(Self.eventually(timeout: 10, isOpen), app.dialogs.debugDescription)
    XCTAssertEqual(quit.label, language.quit)
    let contents = Set(
      dropdown.staticTexts.allElementsBoundByIndex.compactMap { element in
        (element.value as? String).map(Speech.spoken)
      })
    let header = try XCTUnwrap(dropdown.staticTexts["menu.header"].value as? String)
    defer {
      let tree = XCTAttachment(string: app.debugDescription)
      tree.name = "Schedule window and keyboard focus"
      add(tree)
    }
    try assertSpeechOfTheOpenDropdown(speech, in: language, contents: contents, header: header)

  }

  /// Reads the focused menu with VoiceOver from its first item through Quit.
  @available(macOS 27.0, *)
  @MainActor
  private func assertSpeechOfTheOpenDropdown(
    _ speech: Speech, in language: Language, contents: Set<String>, header: String
  ) throws {
    let start = Date()
    let today = Self.events(on: CivilDay(containing: start, in: Self.makkah))
    XCTAssertEqual(today.count, 6, "Today's events in Makkah")

    let names = today.map { language.names.name(of: $0) }
    // A row reads "Fajr", a toggle "… Alert for Fajr …", the countdown "Fajr · …", and the
    // last item "Quit Salah".
    let openingDurations = Self.countdowns(
      from: start.addingTimeInterval(-120), to: Date(), in: language)
    let datePrefix = header.split { !$0.isLetter && !$0.isNumber }.prefix(3)
    XCTAssertEqual(datePrefix.count, 3, header)
    func isHeader(_ said: String) -> Bool {
      said.split { !$0.isLetter && !$0.isNumber }.starts(with: datePrefix)
    }
    func isQuit(_ said: String) -> Bool {
      said.replacingOccurrences(of: "«", with: "").replacingOccurrences(of: "»", with: "")
        == language.quitSpoken
    }
    var first = try speech.confirm(moves: 6) { said in
      isHeader(said) || contents.contains(said) || names.contains(said)
        || openingDurations.contains(said)
        || names.contains { said.contains(language.alertFor($0)) } || isQuit(said)
    }
    // Reading past the first or last item can move VoiceOver into another app.
    for _ in 0..<40 {
      if isHeader(first) { break }
      first = try speech.previous()
    }
    XCTAssertTrue(isHeader(first), speech.log)
    let items = [first] + (try speech.rest(limit: 60, until: isQuit))
    let end = Date()
    XCTAssertTrue(items.last.map(isQuit) == true, speech.log)

    for event in today {
      let name = language.names.name(of: event)
      let time = Self.time(event.time, in: language)
      XCTAssertTrue(
        items.indices.contains { items[$0] == name && items[$0...].prefix(4).contains(time) },
        "\(name) at \(time)\n\(speech.log)")
    }
    // Every prayer row, including the one after a prayer that just started, has a bell.
    for event in today where event.kind.isPrayer {
      let toggle = language.alertOff(language.alertFor(language.names.name(of: event)))
      XCTAssertTrue(items.contains(toggle), "\(toggle)\n\(speech.log)")
    }
    // After Isha, tomorrow's Fajr has its own toggle, named with its day.
    let tomorrowsFajr =
      "\(language.tomorrow) · \(language.alertFor(language.names.name(of: .fajr)))"
    for toggle in items.filter({ $0.contains(language.toggleMarker) }) {
      XCTAssertTrue(
        (names.map(language.alertFor) + [tomorrowsFajr]).contains {
          toggle == language.alertOff($0)
        },
        "\(toggle)\n\(speech.log)")
    }
    let countdowns = Self.countdowns(from: start.addingTimeInterval(-120), to: end, in: language)
    XCTAssertTrue(
      items.contains(where: countdowns.contains),
      "None of \(countdowns.sorted())\n\(speech.log)")
  }
}

// MARK: - Reading a pane

extension VoiceOverSpeechUITests {
  /// A pane of Salah's window, by its name in `-salah.debug.pane`.
  enum ReadPane: String {
    case today, general, location, calculation, adjustments, notifications, appearance

    /// The settings that bring up what the pane has to tell.
    var settings: [String: String] {
      switch self {
      case .today, .general, .notifications, .appearance: [:]
      case .location:
        // South of the equator and west of Greenwich. In property-list form: a bare "-22.9"
        // would read as the next key.
        [
          "-salah.city": "Rio de Janeiro", "-salah.country": "BR",
          "-salah.timeZone": "America/Sao_Paulo", "-salah.latitude": "<real>-22.9068</real>",
          "-salah.longitude": "<real>-43.1729</real>",
        ]
      case .calculation: ["-salah.autoDetectHighLatitudeRule": "YES"]
      case .adjustments:
        [
          "-salah.hijriOffset": "<integer>-1</integer>",
          "-salah.adjustmentFajr": "<integer>-5</integer>",
        ]
      }
    }

    var alerts: [PrayerKind: [String: Any]] {
      guard self == .notifications else { return [:] }
      return [
        .fajr: [
          "alertEnabled": true, "preReminderEnabled": true, "preReminderOffset": 10,
          "postReminderEnabled": true, "postReminderOffset": 5,
        ]
      ]
    }
  }

  /// The moment the panes show: 2 hours and 16 minutes before Asr in Makkah.
  private static let moment = "2026-06-02T13:19:00+03:00"

  /// What a pane holds, and what VoiceOver said for it.
  struct Reading {
    /// What VoiceOver said for the sidebar's selected row, when it came by.
    var sidebar: String?
    /// What it said in the pane, from the first item to the last.
    var items: [String]
    /// Each element of the pane's accessibility tree by its texts, a name and a value, as
    /// `letters(_:)` has them.
    var elements: [[String]]
    /// The values of its controls, such as a pop-up's choice.
    var values: Set<String>

    /// The elements VoiceOver didn't say. Each takes what it said for one item, the longest
    /// first, so that no "Sound" is found in another element's "Sound volume". Of a long text
    /// VoiceOver's service reports only the beginning.
    var unheard: [String] {
      var said = items.map { (letters: VoiceOverSpeechUITests.letters($0), isCut: $0.count >= 64) }
      return elements.sorted { $0.joined().count > $1.joined().count }.filter { texts in
        let fitting = said.indices.filter { index in
          let found = texts.count { said[index].letters.contains($0.prefix(20)) }
          return found == texts.count || said[index].isCut && found > 0
        }
        guard let item = fitting.min(by: { said[$0].letters.count < said[$1].letters.count })
        else { return true }
        said.remove(at: item)
        return false
      }.map { $0.joined(separator: ", ") }
    }

    /// Whether `said` is only a control's kind, or its state and its kind: "button", "on
    /// switch", "Full name pop up button". The kinds are in the app's language, of which this
    /// knows the English ones and Arabic's button; `SpokenInterfaceTests` holds every control
    /// to a name in both.
    func isNameless(_ said: String) -> Bool {
      let kinds = VoiceOverSpeechUITests.kinds.filter { said == $0 || said.hasSuffix(" \($0)") }
      // "radio button" rather than "button".
      guard let kind = kinds.max(by: { $0.count < $1.count }) else {
        return !said.contains { $0.isLetter || $0.isNumber }
      }
      let state = said.dropLast(kind.count).trimmingCharacters(in: .whitespaces)
      return !state.contains(where: \.isLetter) || values.contains(state)
        || ["on", "off", "checked", "unchecked", "selected", "dimmed"].contains(state)
    }
  }

  /// What VoiceOver calls the kinds of controls.
  nonisolated private static let kinds = [
    "button", "checkbox", "pop up button", "radio button", "slider", "stepper", "switch", "زر",
  ]

  /// The letters of a text alone: what's left of it when a clock in it moves on, and when
  /// VoiceOver leaves its punctuation out.
  nonisolated static func letters(_ text: String) -> String { text.filter(\.isLetter) }

  /// The elements of a window's pane by their texts, and its controls' values. The pane is the
  /// scroll area that has no list, as the sidebar's has.
  @available(macOS 27.0, *)
  @MainActor
  private static func contents(
    ofPaneIn window: any XCUIElementSnapshot
  ) -> (elements: [[String]], values: Set<String>) {
    func holdsList(_ element: any XCUIElementSnapshot) -> Bool {
      element.elementType == .outline || element.children.contains(where: holdsList)
    }
    func pane(in element: any XCUIElementSnapshot) -> (any XCUIElementSnapshot)? {
      if element.elementType == .scrollView { return holdsList(element) ? nil : element }
      return element.children.lazy.compactMap(pane).first
    }
    var elements: [[String]] = []
    var values: Set<String> = []
    var unread = pane(in: window)?.children ?? []
    while let element = unread.popLast() {
      // macOS's own parts of a scroll view, a slider and a stepper.
      if [.scrollBar, .valueIndicator, .incrementArrow, .decrementArrow]
        .contains(element.elementType)
      {
        continue
      }
      unread += element.children
      let value = Speech.spoken(element.value as? String ?? "")
      if element.elementType != .staticText, !value.isEmpty { values.insert(value) }
      let texts = Set([element.label, element.title, value].map(letters)).subtracting([""])
      if !texts.isEmpty { elements.append(texts.sorted()) }
    }
    return (elements, values)
  }

  /// What VoiceOver has to say in `pane`: in each list, words of items that follow each other.
  @available(macOS 27.0, *)
  private static func expected(in pane: ReadPane, _ language: Language) -> [[String]] {
    let isEnglish = language.code == "en"
    switch pane {
    case .today:
      // The clock runs on while VoiceOver reads, so the minutes are left out.
      let hours = PrayerDurationFormat.string(7_200, width: .spoken, locale: language.locale)
      return [[language.names.name(of: .asr)], [hours]]
    case .general:
      return isEnglish
        ? [
          ["Name", "Full name Name pop up button"], ["Time", "Countdown Time pop up button"],
          ["Salah, Isha in 34 minutes"],
        ] : [["صلاة، العشاء بعد ٣٤ دقيقة"]]
    case .location:
      return [
        [isEnglish ? "minus 22.9068, minus 43.1729" : "ناقص ٢٢٫٩٠٦٨، ناقص ٤٣٫١٧٢٩"]
      ]
    case .calculation:
      return isEnglish
        ? [
          ["Method", "Umm al-Qura Method pop up button"],
          ["Madhab", "Shafi’i, Maliki, Hanbali Madhab pop up button"],
          // A suggested rule can still be changed: it isn't dimmed.
          ["Rule", "Middle of the night Rule pop up button"],
        ] : []
    case .adjustments:
      return isEnglish
        ? [["minus 1 day"], ["minus 5 minutes"]] : [["ناقص يوم"], ["ناقص ٥ دقائق"]]
    case .notifications:
      return isEnglish
        ? [
          ["Prayer 7 items"],
          ["Fajr selected radio button", "Sunrise, Alert off radio button"],
          ["Volume"], ["10 minutes"], ["5 minutes"],
        ] : [["الصلاة 7 items"], ["مستوى الصوت"], ["١٠ دقائق"], ["٥ دقائق"]]
    case .appearance:
      return [[isEnglish ? "Preview group" : "معاينة group"]]
    }
  }

  /// Whether `items` has an item with each of `words`, one after the other.
  private static func holds(_ items: [String], _ words: [String]) -> Bool {
    items.indices.contains { start in
      words.indices.allSatisfy { offset in
        items.indices.contains(start + offset) && items[start + offset].contains(words[offset])
      }
    }
  }

  /// Opens the window on `pane` and has VoiceOver read it, from its first item to its last.
  @available(macOS 27.0, *)
  @MainActor
  private func read(_ pane: ReadPane, in language: Language) throws -> Reading {
    let app = XCUIApplication()
    app.launchArguments = Self.launch(
      pane.settings.merging([
        "-salah.appLanguage": language.setting, "-AppleLanguages": "(\(language.code))",
        "-salah.debug.pane": pane.rawValue, "-salah.debug.windowSize": "888x640",
        "-salah.debug.now": Self.moment, "-salah.debug.withoutLocationUpdates": "YES",
      ]) { $1 }, alerts: pane.alerts)
    app.launch()
    addTeardownBlock { @MainActor in app.terminate() }
    let window = app.salahWindow
    XCTAssertTrue(window.waitForExistence(timeout: 30), app.windows.debugDescription)
    app.activate()
    let isOpen: @MainActor () -> Bool = { app.state == .runningForeground && window.exists }
    XCTAssertTrue(Self.eventually(isOpen), "Salah's window isn't in front.")
    let sidebar = window.outlines.firstMatch.staticTexts.allElementsBoundByIndex.compactMap {
      ($0.value as? String).map(Speech.spoken)
    }

    let before = Self.contents(ofPaneIn: try window.snapshot())
    let title = window.title

    let speech = try Speech.start(
      in: self, reading: "\(pane.rawValue) (\(language.code))", while: isOpen)
    // VoiceOver starts on the sidebar; the pane is the window's scroll area.
    func isSelectedRow(_ said: String) -> Bool {
      said.contains(title) && said.contains("selected")
    }
    var start = try speech.confirm(timeout: 3) { said in
      said == "scroll area" || sidebar.contains { !$0.isEmpty && said.contains($0) }
    }
    if start != "scroll area" { try speech.find { $0 == "scroll area" } }
    let items = try speech.readThrough(try speech.enter())
    let after = Self.contents(ofPaneIn: try window.snapshot())
    if pane == .general, !isSelectedRow(start) {
      // VoiceOver's welcome took the place of the row it started on.
      try speech.leave()
      start = (try? speech.find(isSelectedRow)) ?? start
    }
    // An element whose text changed meanwhile, such as a countdown, isn't looked for.
    var left = after.elements
    let lasting = before.elements.filter { texts in
      left.firstIndex(of: texts).map { left.remove(at: $0) } != nil
    }
    return Reading(
      sidebar: isSelectedRow(start) ? start : nil, items: items, elements: lasting,
      values: before.values)
  }
}

// MARK: - Launching and expectations

extension VoiceOverSpeechUITests {
  /// A Settings pane, with VoiceOver on in it.
  @available(macOS 27.0, *)
  struct Pane {
    let app: XCUIApplication
    let settings: XCUIElement
    let speech: Speech
  }

  /// Opens Settings on `pane` and turns VoiceOver on, with its cursor moved into the pane.
  ///
  /// VoiceOver starts on the sidebar, which it reads as one table at the pane's row, such as
  /// "Sidebar table Row 3 of 8 General selected". The pane is the window's scroll area, after the sidebar and the
  /// splitter; moving into it, VoiceOver says the scroll area and the pane's first heading,
  /// `heading`.
  @available(macOS 27.0, *)
  @MainActor
  func openPane(
    _ pane: String, heading: String, arguments: [String] = VoiceOverSpeechUITests.launch()
  ) throws -> Pane {
    let app = XCUIApplication()
    app.launchArguments =
      arguments + ["-salah.debug.pane", pane.lowercased(), "-salah.debug.windowSize", "888x640"]
    app.launch()
    addTeardownBlock { @MainActor in app.terminate() }
    let settings = app.salahWindow
    XCTAssertTrue(settings.waitForExistence(timeout: 30), app.windows.debugDescription)
    XCTAssertTrue(Self.eventually { settings.title == pane }, settings.debugDescription)
    app.activate()
    let isOpen: @MainActor () -> Bool = {
      app.state == .runningForeground && settings.exists
    }
    XCTAssertTrue(isOpen(), "Settings closed, or Salah isn't in front.")

    let speech = try Speech.start(in: self, reading: "Settings", while: isOpen)
    // The window's title, or the sidebar's selected row: Today or the pane's name.
    let sidebar = ["Today"] + SettingsAccessibilityUITests.panes
    let initial = try speech.confirm(timeout: 3) { said in
      said == "scroll area" || sidebar.contains { said.contains($0) }
    }
    if initial != "scroll area" { try speech.next(within: 12) { $0 == "scroll area" } }
    let opening = try speech.enter()
    XCTAssertTrue(
      opening.hasPrefix("In scroll area ") && opening.hasSuffix(" heading \(heading)"),
      speech.log)
    return Pane(app: app, settings: settings, speech: speech)
  }

  /// Polls `condition` until it holds; whether it did within `timeout` seconds.
  @MainActor
  static func eventually(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
      guard Date() < deadline else { return false }
      Thread.sleep(forTimeInterval: 0.25)
    }
    return true
  }

  /// `Launch`'s arguments, with each of `overrides`' keys set to its value.
  static func launch(
    _ overrides: [String: String] = [:], alerts: [PrayerKind: [String: Any]] = [:]
  ) -> [String] {
    var arguments = Launch.arguments(alerts: alerts)
    for (key, value) in overrides {
      if let index = arguments.firstIndex(of: key) {
        arguments[index + 1] = value
      } else {
        arguments += [key, value]
      }
    }
    return arguments
  }

  /// A language of the dropdown tests, with the words Salah and VoiceOver use in it.
  struct Language: Sendable {
    /// `-salah.appLanguage`'s value.
    var setting: String
    var code: String
    /// The locale Salah formats in.
    var locale: Locale
    /// The Quit button's name, and what VoiceOver says for it.
    var quit: String
    var quitSpoken: String
    /// `SalahWidgetLabels`' words for the countdown and the count-up.
    var remaining: String
    var since: @Sendable (_ prayer: String, _ duration: String) -> String
    /// What VoiceOver says for an alert toggle, by its name, while the alert is off; the
    /// toggle's name for a prayer ("Alert for Fajr"); and the words every toggle's name holds.
    var alertOff: @Sendable (_ toggle: String) -> String
    var alertFor: @Sendable (_ prayer: String) -> String
    var toggleMarker: String
    /// `SalahWidgetLabels.tomorrow`, which names tomorrow's Fajr row after Isha.
    var tomorrow: String

    var names: PrayerNames { PrayerNames(locale: locale) }
  }

  static let english = Language(
    setting: "english", code: "en", locale: Locale(identifier: "en"), quit: "Quit Salah",
    quitSpoken: "Quit Salah button", remaining: "remaining", since: { "\($0) · started \($1) ago" },
    alertOff: { "off \($0) button" }, alertFor: { "Alert for \($0)" },
    toggleMarker: "Alert for", tomorrow: "Tomorrow")

  static let arabic: Language = {
    // Salah's Arabic: Arabic-Indic digits, which `Locale(identifier: "ar")` doesn't use.
    var components = Locale.Components(languageCode: .arabic)
    components.numberingSystem = Locale.NumberingSystem("arab")
    return Language(
      setting: "arabic", code: "ar", locale: Locale(components: components), quit: "إنهاء «صلاة»",
      quitSpoken: "إنهاء صلاة زر", remaining: "حتى دخول الوقت",
      since: { "دخل وقت \($0) منذ \($1)" },
      alertOff: { "إيقاف \($0) زر" }, alertFor: { "تنبيه \($0)" },
      toggleMarker: "تنبيه", tomorrow: "غدًا")
  }()

  static let makkah = TimeZone(identifier: "Asia/Riyadh") ?? .gmt

  /// The events of `Launch`'s schedule from `start` through `end`, as Salah names them:
  /// every Friday's Dhuhr is Jumu'ah, Salah's own policy (`SalahPrayerSource`).
  static func events(from start: Date, through end: Date) -> [PrayerEvent] {
    PlacedPrayer.schedule.events(from: start, through: end).events.map { event in
      var event = event
      if event.kind == .dhuhr, event.scheduleDay.weekday == 6 {
        event.observance = .jumuah
      }
      return event
    }
  }

  /// The events of `day` in `Launch`'s schedule.
  static func events(on day: CivilDay) -> [PrayerEvent] {
    let middle = Date()
    return events(
      from: middle.addingTimeInterval(-2 * 86_400), through: middle.addingTimeInterval(2 * 86_400)
    ).filter { $0.scheduleDay == day }
  }

  /// A time as Salah's lists write it, the locale's short time in Makkah, as VoiceOver's
  /// utterance has it (`Speech.spoken(_:)`).
  @available(macOS 27.0, *)
  static func time(_ date: Date, in language: Language) -> String {
    let formatter = DateFormatter()
    formatter.locale = language.locale
    formatter.calendar = language.locale.calendar
    formatter.timeZone = makkah
    formatter.dateStyle = .none
    formatter.timeStyle = .short
    return Speech.spoken(formatter.string(from: date))
  }

  /// What the dropdown's countdown can say for VoiceOver at any minute from `start` to
  /// `end`: the count-up of a prayer in its first 15 minutes, "Asr · started 5 minutes ago",
  /// or else the countdown to the next event, sunrise included, "Isha · 1 hour, 10
  /// minutes remaining". The dropdown words it at each minute.
  static func countdowns(from start: Date, to end: Date, in language: Language) -> Set<String> {
    var said: Set<String> = []
    for (minute, started, next) in minutes(from: start, to: end) {
      if let event = started ?? next {
        let duration = PrayerDurationFormat.string(
          abs(event.time.timeIntervalSince(minute)), width: .spoken, locale: language.locale)
        let name = language.names.name(of: event)
        said.insert(
          started == nil
            ? "\(name) · \(duration) \(language.remaining)"
            : language.since(name, duration))
      }
    }
    return said
  }

  /// Each minute from `start` to `end`, with the prayer counting up in its first 15 minutes
  /// then, if any, and the next event, sunrise included.
  static func minutes(from start: Date, to end: Date) -> [(
    minute: Date, started: PrayerEvent?, next: PrayerEvent?
  )] {
    let events = events(
      from: start.addingTimeInterval(-86_400), through: end.addingTimeInterval(86_400))
    var minutes: [(Date, PrayerEvent?, PrayerEvent?)] = []
    var minute = Date(
      timeIntervalSinceReferenceDate: (start.timeIntervalSinceReferenceDate / 60).rounded(.down)
        * 60)
    while minute <= end.addingTimeInterval(60) {
      let started = events.last {
        $0.kind.isPrayer && $0.time <= minute && minute.timeIntervalSince($0.time) < 15 * 60
      }
      minutes.append((minute, started, events.first { $0.time > minute }))
      minute.addTimeInterval(60)
    }
    return minutes
  }
}

// MARK: - VoiceOver

/// VoiceOver on this Mac, and what it said after the test's moves in the window of Salah's
/// the test reads.
///
/// The service reports what VoiceOver says after a move, without the hints it adds later,
/// and at most 64 characters of it, cutting a longer utterance there: the item it moved
/// to, unless VoiceOver says something else first. A move takes up to about 10 seconds.
/// `currentSpeech()` is the last thing VoiceOver said, whatever it was about. Past the first
/// or last item of a group VoiceOver stays put: the service repeats the item, or reports
/// `noSpeech`. Utterances keep the bidi isolates Salah puts around numbers and names and the
/// narrow spaces of times, which `spoken(_:)` drops and widens.
///
/// VoiceOver reads whichever app is in front, so nothing it says is kept until it's in the
/// window the test reads (`confirm`). After that, only what it says after the test's own
/// moves is kept, and, after a key press, the exact words the test waits for (`waitFor`),
/// and only while Salah is in front with that window open: at the first move after that
/// stops holding, the test drops the speech and fails (`Left`). Speech VoiceOver
/// makes for another app right after a move, such as a notification it reads out while
/// Salah stays in front, can still be kept; run the tests with Do Not Disturb on.
@available(macOS 27.0, *)
@MainActor
final class Speech {
  private let service = XCUIDevice.shared.voiceOverService
  /// The window the test reads, and whether VoiceOver can only be in it: Salah in front with
  /// the window open.
  private let place: String
  private let isInPlace: @MainActor () -> Bool
  /// Each move and what VoiceOver said, for failure messages and the attachment.
  private(set) var transcript: [String] = []
  /// What VoiceOver said at the last kept move.
  private var lastSaid: String?
  /// Whether VoiceOver came on for the test.
  private var isOn = false

  /// The transcript, one move a line.
  var log: String { transcript.joined(separator: "\n") }

  /// The time a test turned VoiceOver on, in the test runner's own defaults, until it turns
  /// it off. A runner that stops before its teardown, or a test whose `enable()` gave up,
  /// leaves the time set: for half an hour, a test takes VoiceOver that's on as a test's,
  /// even one the person turned on meanwhile: it restarts it, and turns it off at its end.
  /// Later, VoiceOver that's on is taken as the person's, and the tests skip; Command-F5
  /// turns it off.
  private static let turnedOnKey = "VoiceOverSpeechUITests.turnedVoiceOverOn"

  /// Whether a test turned VoiceOver on in the last half hour and didn't turn it off.
  private static var aTestTurnedItOn: Bool {
    guard let date = UserDefaults.standard.object(forKey: turnedOnKey) as? Date else {
      return false
    }
    return Date().timeIntervalSince(date) < 30 * 60
  }

  private init(place: String, isInPlace: @escaping @MainActor () -> Bool) {
    self.place = place
    self.isInPlace = isInPlace
  }

  /// Turns VoiceOver on for the rest of `test`, to read `place`, a window of Salah's that is
  /// open and in front while `isInPlace` holds; turns it off at the test's end, including
  /// when `enable()` gave up but VoiceOver came on later, and attaches the transcript.
  ///
  /// VoiceOver that comes on starts on the window's focused item, where the tests read from;
  /// VoiceOver that was on already may be elsewhere. So when VoiceOver is on already, the
  /// test restarts it if a test turned it on in the last half hour, and otherwise skips, as
  /// it's the person's, leaving it as it is. It also skips on a Mac that isn't in English,
  /// as VoiceOver's own words, such as "selected" and "dimmed", are in the Mac's language,
  /// and when VoiceOver doesn't turn off to restart, or doesn't turn on.
  static func start(
    in test: XCTestCase, reading place: String,
    while isInPlace: @escaping @MainActor () -> Bool
  ) throws -> Speech {
    let language = Locale.preferredLanguages.first.map { Locale(identifier: $0).language }
    try XCTSkipUnless(
      language?.languageCode == .english,
      "VoiceOver speaks its own words in the Mac's language, and these tests expect English.")
    let service = XCUIDevice.shared.voiceOverService
    try XCTSkipIf(
      service.isEnabled && !aTestTurnedItOn,
      "VoiceOver is already on. Turn it off (Command-F5) and run the tests again; they turn it "
        + "on and off themselves.")
    UserDefaults.standard.set(Date(), forKey: turnedOnKey)
    let speech = Speech(place: place, isInPlace: isInPlace)
    test.addTeardownBlock { @MainActor in
      let attachment = XCTAttachment(string: speech.log)
      attachment.name = "VoiceOver"
      attachment.lifetime = .keepAlways
      test.add(attachment)
      let service = XCUIDevice.shared.voiceOverService
      if !speech.isOn {
        // VoiceOver didn't come on for the test: a stopped run's VoiceOver didn't turn off,
        // or enable() gave up, and VoiceOver may still start. It's turned off if it's on now
        // or comes on within 10 seconds. If it doesn't, the time stays set, so a test in the
        // next half hour turns it off should it start later.
        let deadline = Date().addingTimeInterval(10)
        while !service.isEnabled, Date() < deadline { Thread.sleep(forTimeInterval: 0.5) }
        guard service.isEnabled else { return }
      }
      guard service.isEnabled else {
        UserDefaults.standard.removeObject(forKey: turnedOnKey)
        return
      }
      do {
        try service.disable()
        UserDefaults.standard.removeObject(forKey: turnedOnKey)
      } catch {
        // The time stays set, so the next test turns VoiceOver off.
        XCTFail("VoiceOver didn't turn off (\(error)); Command-F5 turns it off.")
      }
    }
    // VoiceOver a test left on would stay where it was: enable() does nothing to VoiceOver
    // that's on. So it's turned off first, and the test skips if it doesn't turn off.
    if service.isEnabled {
      do {
        try service.disable()
      } catch {
        throw XCTSkip(
          "VoiceOver, which a test left on, didn't turn off to start again: "
            + error.localizedDescription)
      }
    }
    do {
      try service.enable()
    } catch {
      throw XCTSkip("VoiceOver didn't turn on: \(error.localizedDescription)")
    }
    speech.isOn = true
    return speech
  }

  /// Waits up to `timeout` seconds for VoiceOver, just turned on, to say something
  /// `match` recognizes while it can only be in `place`; then moves forward at most `moves`
  /// items for it, and back as many. Nothing VoiceOver says until then is kept, as it may be
  /// another app's; when it never says anything of the place's, the error names only the
  /// place.
  ///
  /// VoiceOver's welcome, "Welcome to macOS. VoiceOver is on.", can take the place of what it
  /// says for the item it starts on, and the items after that one may say nothing of the
  /// place's, as in Salah's window, whose sidebar is one item followed by the splitter and the
  /// pane. Moving back reaches the item it started on again.
  @discardableResult
  func confirm(timeout: TimeInterval = 10, moves: Int = 2, _ match: (String) -> Bool) throws
    -> String
  {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
      let said = Self.spoken((try? service.currentSpeech())?.utterance ?? "")
      if match(said), isInPlace() { return said }
      Thread.sleep(forTimeInterval: 0.25)
    } while Date() < deadline
    let steps: [() throws -> XCUIVoiceOverService.Output] =
      Array(repeating: { try self.service.moveForward() }, count: moves)
      + Array(repeating: { try self.service.moveBackward() }, count: moves)
    for step in steps {
      let said = Self.spoken((try? step())?.utterance ?? "")
      if match(said), isInPlace() { return said }
    }
    transcript.append("(VoiceOver isn't in \(place).)")
    throw Missing(what: "anything in \(place)", transcript: transcript)
  }

  /// Moves to the next item, as VO-Right Arrow does; what VoiceOver said there.
  @discardableResult
  func next() throws -> String {
    try move("→", { try service.moveForward() }, back: { try service.moveBackward() })
  }

  /// Moves to the previous item, as VO-Left Arrow does.
  @discardableResult
  func previous() throws -> String {
    try move("←", { try service.moveBackward() }, back: { try service.moveForward() })
  }

  /// Moves into the item, as VO-Shift-Down Arrow does.
  @discardableResult
  func enter() throws -> String {
    try move("↘", { try service.moveIn() }, back: { try service.moveOut() })
  }

  /// Moves out to the item's group, as VO-Shift-Up Arrow does.
  @discardableResult
  func leave() throws -> String { try record("↖") { try service.moveOut() } }

  /// Moves as `body` does. VoiceOver sometimes says what it said last again: it didn't move,
  /// or it moved and hasn't spoken yet. That answer isn't kept. A second later, if VoiceOver
  /// still hasn't said anything new, the move is tried once more. If it has, which may also
  /// be another app's speech, it moves `back` and as `body` again, and keeps what it says
  /// then: the item it's on. When that's still the one before, it moves once more, though
  /// VoiceOver may have been late again, which would skip an item. The transcript notes each
  /// move tried once more. (Past a group's last item, VoiceOver says the same thing at every
  /// try.)
  private func move(
    _ move: String, _ body: () throws -> XCUIVoiceOverService.Output,
    back: () throws -> XCUIVoiceOverService.Output
  ) throws -> String {
    let before = lastSaid
    let said = try answer(move, body)
    guard said == before else { return try keep(move, said) }
    Thread.sleep(forTimeInterval: 1)
    if Self.spoken((try? service.currentSpeech())?.utterance ?? said) != said {
      _ = try? back()
      let again = try answer(move, body)
      if again != before { return try keep(move, again) }
    }
    transcript.append("\(move) (said the same again; retried)")
    return try record(move, body)
  }

  /// Moves forward until VoiceOver says something `match` accepts, and returns it. Fails
  /// after `limit` moves, or when VoiceOver says the same thing three times in a row: the
  /// end of the group.
  @discardableResult
  func next(within limit: Int = 30, until match: (String) -> Bool) throws -> String {
    var last: String?
    var repeats = 0
    for _ in 0..<limit {
      let said = try next()
      if match(said) { return said }
      repeats = said == last ? repeats + 1 : 0
      if repeats == 2 { break }
      last = said
    }
    throw Missing(what: "what the test looked for", transcript: transcript)
  }

  /// Moves forward until VoiceOver says something `match` accepts, or back past where it
  /// started: in Arabic the sidebar is on the right, and the pane may come before it.
  @discardableResult
  func find(_ match: (String) -> Bool) throws -> String {
    if let said = try? next(within: 6, until: match) { return said }
    for _ in 0..<12 {
      let said = try previous()
      if match(said) { return said }
    }
    throw Missing(what: "what the test looked for", transcript: transcript)
  }

  /// Reads on from `first`, what VoiceOver said for the item it's on, to the last item beside
  /// it, and what's in each group on the way. Past the last item VoiceOver says it again, or
  /// nothing, as it can before the last one too: what was missed, the caller has to find out.
  func readThrough(_ first: String, depth: Int = 3) throws -> [String] {
    var said = [first]
    let opening = "In scroll area "
    var item = first.hasPrefix(opening) ? String(first.dropFirst(opening.count)) : first
    for _ in 0..<90 {
      if depth > 0, item.hasSuffix(" group") || item.contains(/\d+ items$/) {
        said += try readThrough(try enter(), depth: depth - 1)
        try leave()
      }
      let next: String
      do {
        next = try self.next()
      } catch let left as Left {
        throw left
      } catch {
        return said
      }
      if next == item { return said }
      said.append(next)
      item = next
    }
    throw Missing(what: "the end of \(place) within 90 items", transcript: transcript)
  }

  /// Moves forward to the group's last item, and returns what VoiceOver said on the way:
  /// until it says the same thing three times in a row or has nothing to say, at most
  /// `limit` moves.
  func rest(limit: Int = 40, until lastItem: (String) -> Bool = { _ in false }) throws -> [String] {
    var said: [String] = []
    var repeats = 0
    for _ in 0..<limit {
      let next: String
      do {
        next = try self.next()
      } catch let left as Left {
        throw left
      } catch {
        break
      }
      repeats = next == said.last ? repeats + 1 : 0
      if repeats == 2 { break }
      said.append(next)
      if lastItem(next) { break }
    }
    return said
  }

  /// Waits up to `timeout` seconds for VoiceOver to say something `match` accepts, and
  /// returns it: what it says after a key press. What it says otherwise isn't kept, as it
  /// may be about something else.
  @discardableResult
  func waitFor(timeout: TimeInterval = 10, _ match: (String) -> Bool) throws -> String {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
      let said = Self.spoken((try? service.currentSpeech())?.utterance ?? "")
      if match(said) { return try keep("…", said) }
      Thread.sleep(forTimeInterval: 0.25)
    } while Date() < deadline
    guard isInPlace() else { throw left() }
    transcript.append("… (nothing it waited for, in \(Int(timeout)) seconds)")
    throw Missing(what: "what the test waited for", transcript: transcript)
  }

  /// A move or a wait didn't reach what a test looked for.
  struct Missing: Error, CustomStringConvertible {
    var what: String
    var transcript: [String]
    var description: String {
      "VoiceOver didn't say \(what). It said:\n" + transcript.joined(separator: "\n")
    }
  }

  /// VoiceOver left the window the test reads: Salah went to the background, or the window
  /// closed.
  struct Left: Error, CustomStringConvertible {
    var place: String
    var description: String { "VoiceOver left \(place)." }
  }

  /// Records what `body` makes VoiceOver say (`keep(_:_:)`).
  private func record(_ move: String, _ body: () throws -> XCUIVoiceOverService.Output) throws
    -> String
  {
    try keep(move, try answer(move, body))
  }

  /// What `body` makes VoiceOver say, not kept yet. When the service fails instead, as it can
  /// once VoiceOver has left `place`, that's `Left` too.
  private func answer(_ move: String, _ body: () throws -> XCUIVoiceOverService.Output) throws
    -> String
  {
    do {
      return Self.spoken(try body().utterance)
    } catch {
      guard isInPlace() else { throw left() }
      transcript.append("\(move) (\(error.localizedDescription))")
      throw error
    }
  }

  /// Keeps `said` while VoiceOver can only be in `place`. Once it can't, drops `said`, which
  /// may be another app's, and throws `Left`.
  private func keep(_ move: String, _ said: String) throws -> String {
    guard isInPlace() else { throw left() }
    transcript.append("\(move) \(said)")
    // Into the run's log too: a run that's stopped keeps no attachments.
    print("VoiceOver, \(place): \(move) \(said)")
    lastSaid = said
    return said
  }

  /// `Left`, noted in the transcript.
  private func left() -> Left {
    transcript.append("(VoiceOver left \(place).)")
    return Left(place: place)
  }

  /// What VoiceOver said, without bidi isolates and marks, and with plain spaces.
  nonisolated static func spoken(_ utterance: String) -> String {
    var scalars = String.UnicodeScalarView()
    for scalar in utterance.unicodeScalars {
      switch scalar.value {
      case 0x2066...0x2069, 0x200E, 0x200F, 0x061C: continue
      case 0x00A0, 0x202F: scalars.append(" ")
      default: scalars.append(scalar)
      }
    }
    return String(scalars)
  }
}
