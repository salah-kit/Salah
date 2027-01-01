import AppKit
import XCTest

/// The first launch's welcome in the real app: its own window, a page at a time and back,
/// and Salah's window when it ends, on Today or on the Location pane, with the choices made
/// on the way in its panes.
final class OnboardingUITests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  // MARK: - The whole welcome

  /// Every page in English, and Notification and another method in Settings.
  @MainActor
  func testTheWholeWelcomeInEnglish() {
    walkThrough(.english, choosing: "notification")
  }

  /// The same from right to left, and Silent in Settings.
  @MainActor
  func testTheWholeWelcomeInArabic() {
    walkThrough(.arabic, choosing: "silent")
  }

  /// Current location goes directly to macOS: there's no location prompt of Salah's own.
  /// Back keeps each choice, and what's chosen last is what Settings shows.
  @MainActor
  private func walkThrough(_ words: Words, choosing mode: String) {
    let app = launchWelcome(words, arguments: Self.withoutPrompts + Self.medina)
    let welcome = app.windows[words.window]
    assertPage(words.welcome, 1, of: 5, in: welcome, words)
    XCTAssertFalse(welcome.buttons["onboarding.back"].exists, "Nothing comes before Welcome")
    welcome.radioButtons[words.currentLocation].click()
    welcome.buttons["onboarding.continue"].click()

    assertPage(words.notifications, 2, of: 5, in: welcome, words)
    XCTAssertEqual(welcome.radioButtons.count, 0)
    assertReadingOrder(in: welcome, words)
    XCTAssertEqual(chosenAlerts(in: welcome), ["adhan"], "What Salah starts with")
    element("onboarding.alerts.\(mode)", in: welcome).click()
    XCTAssertTrue(wait { self.chosenAlerts(in: welcome) == [mode] }, welcome.debugDescription)
    welcome.buttons["onboarding.back"].click()
    assertPage(words.welcome, 1, of: 5, in: welcome, words)
    XCTAssertTrue(isOn(welcome.radioButtons[words.currentLocation]), "Back keeps the place")
    welcome.buttons["onboarding.continue"].click()
    assertPage(words.notifications, 2, of: 5, in: welcome, words)
    XCTAssertEqual(chosenAlerts(in: welcome), [mode], "Back keeps the alerts")
    welcome.buttons["onboarding.continue"].click()

    assertPage(words.reminders, 3, of: 5, in: welcome, words)
    welcome.buttons["onboarding.continue"].click()

    assertPage(words.calculation, 4, of: 5, in: welcome, words)
    let suggestion = element("onboarding.calculation.suggestion", in: welcome)
    let other = element("onboarding.calculation.other", in: welcome)
    XCTAssertTrue(isOn(suggestion) && !isOn(other), welcome.debugDescription)
    other.click()
    XCTAssertTrue(wait { self.isOn(other) && !self.isOn(suggestion) }, welcome.debugDescription)
    element("onboarding.calculation.all", in: welcome).click()
    let sheet = welcome.sheets.firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 5), welcome.debugDescription)
    XCTAssertTrue(popUp(words.otherMethod, in: sheet).exists, sheet.debugDescription)
    sheet.buttons["onboarding.done"].click()
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
    welcome.buttons["onboarding.continue"].click()

    assertPage(words.ready, 5, of: 5, in: welcome, words)
    let message = text(of: element("onboarding.message", in: welcome))
    XCTAssertTrue(message.hasPrefix(words.nextPrayer), message)
    welcome.buttons["onboarding.continue"].click()
    let window = assertFinished(app, on: words.today, words)

    window.selectPane(words.notificationsPane)
    let alert = window.groups.containing(Self.staticText(words.playAdhan))
      .children(matching: .switch).firstMatch
    XCTAssertTrue(alert.waitForExistence(timeout: 10), window.debugDescription)
    XCTAssertEqual(isOn(alert), mode != "silent", alert.debugDescription)
    if mode == "notification" {
      XCTAssertTrue(popUp(words.systemSound, in: window).exists, window.debugDescription)
    }
    window.selectPane(words.calculationPane)
    XCTAssertTrue(
      popUp(words.otherMethod, in: window).waitForExistence(timeout: 10), window.debugDescription)
  }

  // MARK: - Other ways

  /// A city and Not Now are Welcome's own way: no prompt, no Notifications page, and the
  /// city search at the end.
  @MainActor
  func testManualCityAndNotNowSkipBothPrompts() {
    let words = Words.english
    let app = launchWelcome(words, arguments: Self.withoutPrompts)
    let welcome = app.windows[words.window]
    XCTAssertTrue(isOn(welcome.radioButtons["Choose a City…"]))
    welcome.radioButtons["Not Now"].click()
    welcome.buttons["onboarding.continue"].click()
    assertPage(words.reminders, 2, of: 4, in: welcome, words)
    welcome.buttons["onboarding.back"].click()
    assertPage(words.welcome, 1, of: 4, in: welcome, words)
    XCTAssertTrue(isOn(welcome.radioButtons["Not Now"]), "Back keeps Not Now")
    for page in [(words.reminders, 2), (words.calculation, 3), ("Your settings are saved", 4)] {
      welcome.buttons["onboarding.continue"].click()
      assertPage(page.0, page.1, of: 4, in: welcome, words)
    }
    XCTAssertEqual(welcome.buttons["onboarding.continue"].label, "Choose a City…")
    welcome.buttons["onboarding.continue"].click()
    assertFinished(app, on: "Location", words)
  }

  /// Once the notification request is answered the welcome goes on, and doesn't ask again
  /// when the person comes back to the page.
  @MainActor
  func testAnsweringTheNotificationRequestGoesOn() {
    let words = Words.english
    let app = launchWelcome(words, arguments: [])
    let welcome = app.windows[words.window]
    XCTAssertTrue(isOn(welcome.radioButtons["Choose a City…"]))
    welcome.buttons["onboarding.continue"].click()
    assertPage(words.notifications, 2, of: 5, in: welcome, words)
    XCTAssertFalse(welcome.buttons["Not Now"].exists)
    welcome.buttons["onboarding.continue"].click()
    // With SALAH_TEST_SYSTEM_NOTIFICATION_REPLY, somebody answers macOS's own question.
    assertPage(words.reminders, 3, of: 5, in: welcome, words, timeout: 60)
    welcome.buttons["onboarding.back"].click()
    assertPage(words.notifications, 2, of: 5, in: welcome, words)
    for page in [
      (words.reminders, 3), (words.calculation, 4), ("Your settings are saved", 5),
    ] {
      welcome.buttons["onboarding.continue"].click()
      assertPage(page.0, page.1, of: 5, in: welcome, words)
    }
    welcome.buttons["onboarding.continue"].click()
    assertFinished(app, on: "Location", words)
  }

  /// Somebody new to Salah gets the pages that set it up, also where nothing is left to ask
  /// macOS. Closed on the way, the welcome leaves Salah running.
  @MainActor
  func testAFirstInstallHasPagesWithNothingToAsk() {
    let words = Words.english
    // The scratch preferences are empty at launch, the location is off and the alerts'
    // notification center has answered.
    let app = launchWelcome(words, arguments: Self.withoutPrompts, isForced: false)
    let welcome = app.windows[words.window]
    assertPage(words.welcome, 1, of: 4, in: welcome, words)
    XCTAssertEqual(welcome.radioButtons.count, 0)
    // The second click doesn't leave the next page unread.
    welcome.buttons["onboarding.continue"].doubleClick()
    assertPage(words.reminders, 2, of: 4, in: welcome, words)
    welcome.buttons["onboarding.continue"].click()
    assertPage(words.calculation, 3, of: 4, in: welcome, words)
    welcome.buttons[XCUIIdentifierCloseWindow].click()
    XCTAssertTrue(welcome.waitForNonExistence(timeout: 10), app.debugDescription)
    XCTAssertFalse(app.salahWindow.waitForExistence(timeout: 2), "Nothing else opens")
    // Not its menu bar item: macOS hides the ones a full menu bar has no room for.
    XCTAssertTrue([.runningBackground, .runningForeground].contains(app.state), "Salah runs on")
  }

  /// Return continues and ⌘[ goes back.
  @MainActor
  func testReturnAndCommandBracketMoveThroughThePages() {
    let words = Words.english
    let app = launchWelcome(words, arguments: Self.withoutPrompts)
    let welcome = app.windows[words.window]
    app.typeKey(.return, modifierFlags: [])
    assertPage(words.notifications, 2, of: 5, in: welcome, words)
    app.typeKey("[", modifierFlags: .command)
    assertPage(words.welcome, 1, of: 5, in: welcome, words)
    app.typeKey(.return, modifierFlags: [])
    assertPage(words.notifications, 2, of: 5, in: welcome, words)
    app.typeKey(.return, modifierFlags: [])
    assertPage(words.reminders, 3, of: 5, in: welcome, words)
  }

  /// Tab reaches the rows and Space chooses one. Needs Keyboard navigation in System
  /// Settings > Keyboard: AppKit takes it only from there, not from a launch argument.
  @MainActor
  func testTabAndSpaceChooseAnAlert() throws {
    try XCTSkipUnless(
      NSApplication.shared.isFullKeyboardAccessEnabled,
      "Turn on Keyboard navigation in System Settings > Keyboard to run this test")
    let words = Words.english
    let app = launchWelcome(words, arguments: Self.withoutPrompts)
    let welcome = app.windows[words.window]
    app.typeKey(.return, modifierFlags: [])
    assertPage(words.notifications, 2, of: 5, in: welcome, words)
    let silent = welcome.descendants(matching: .any).matching(
      NSPredicate(format: "identifier == 'onboarding.alerts.silent' AND hasKeyboardFocus == true"))
    for _ in 0..<8 where !silent.firstMatch.exists { app.typeKey(.tab, modifierFlags: []) }
    XCTAssertTrue(silent.firstMatch.exists, "Tab reaches the rows: \(welcome.debugDescription)")
    app.typeKey(.space, modifierFlags: [])
    XCTAssertTrue(wait { self.chosenAlerts(in: welcome) == ["silent"] }, welcome.debugDescription)
  }

  // MARK: - Launching

  private static let withoutPrompts = ["-salah.debug.withoutSystemPrompts", "YES"]

  /// A place of the person's, in the default one's time zone and with its method.
  private static let medina = [
    "-salah.debug.withoutLocationUpdates", "YES",
    "-salah.city", "Medina", "-salah.state", "Medina", "-salah.country", "SA",
    "-salah.latitude", "24.4672", "-salah.longitude", "39.6111",
  ]

  /// Launches Salah into its welcome, with the alerts of a fresh install. `isForced` shows
  /// every page whatever macOS has answered; without it, it's the scratch store's first
  /// launch that does.
  @MainActor
  private func launchWelcome(
    _ words: Words, arguments: [String], isForced: Bool = true
  ) -> XCUIApplication {
    let app = XCUIApplication()
    var launch = SalahUITests.quietLaunch
    for key in ["-salah.onboardingCompleted", "-salah.notificationSettings"] {
      if let index = launch.firstIndex(of: key) { launch.removeSubrange(index...(index + 1)) }
    }
    for (key, value) in [
      ("-salah.appLanguage", words.language), ("-AppleLanguages", "(\(words.code))"),
    ] {
      if let index = launch.firstIndex(of: key) { launch[index + 1] = value }
    }
    app.launchArguments = launch + arguments
    // Salah saves the direction for its next launch; the scratch store begins without it.
    if words.isRightToLeft { app.launchArguments += ["-AppleTextDirection", "YES"] }
    if isForced { app.launchArguments += ["-salah.debug.showsOnboarding", "YES"] }
    if ProcessInfo.processInfo.environment["SALAH_TEST_SYSTEM_NOTIFICATION_REPLY"] == "1",
      !arguments.contains(Self.withoutPrompts[0])
    {
      app.launchArguments += ["-salah.debug.systemOnboardingNotifications", "YES"]
    }
    app.launch()
    addTeardownBlock { @MainActor in app.terminate() }

    let welcome = app.windows[words.window]
    XCTAssertTrue(welcome.waitForExistence(timeout: 30), app.debugDescription)
    XCTAssertFalse(app.salahWindow.exists, "Salah's window waits for the welcome")
    return app
  }

  // MARK: - Reading the welcome

  /// The page with `title` is up, the `step`th of `count`.
  @MainActor
  private func assertPage(
    _ title: String, _ step: Int, of count: Int, in welcome: XCUIElement, _ words: Words,
    timeout: TimeInterval = 5, line: UInt = #line
  ) {
    let heading = element("onboarding.title", in: welcome)
    XCTAssertTrue(
      wait(timeout: timeout) { self.text(of: heading) == title },
      "\(title): \(welcome.debugDescription)", line: line)
    let number = { (value: Int) in
      value.formatted(.number.locale(Locale(identifier: words.numbers)))
    }
    let position = text(of: element("onboarding.step", in: welcome))
    XCTAssertEqual(
      position, String(format: words.step, number(step), number(count)), line: line)
  }

  /// Back stands where the language begins, and Continue where it goes on.
  @MainActor
  private func assertReadingOrder(in welcome: XCUIElement, _ words: Words) {
    let back = welcome.buttons["onboarding.back"].frame
    let next = welcome.buttons["onboarding.continue"].frame
    XCTAssertEqual(back.midX > next.midX, words.isRightToLeft, "Back \(back), Continue \(next)")
  }

  /// The rows of Notifications with a checkmark.
  @MainActor
  private func chosenAlerts(in welcome: XCUIElement) -> [String] {
    ["adhan", "notification", "silent"].filter {
      isOn(element("onboarding.alerts.\($0)", in: welcome))
    }
  }

  /// The welcome is gone, and Salah's window shows `pane`.
  @MainActor
  @discardableResult
  private func assertFinished(
    _ app: XCUIApplication, on pane: String, _ words: Words
  ) -> XCUIElement {
    let window = app.salahWindow
    XCTAssertTrue(window.waitForExistence(timeout: 10), app.debugDescription)
    XCTAssertEqual(window.title, pane)
    XCTAssertFalse(app.windows[words.window].exists)
    return window
  }

  @MainActor
  private func element(_ identifier: String, in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)[identifier]
  }

  /// A pop-up that shows `choice`.
  @MainActor
  private func popUp(_ choice: String, in window: XCUIElement) -> XCUIElement {
    window.popUpButtons.matching(NSPredicate(format: "value == %@", choice)).firstMatch
  }

  private static func staticText(_ value: String) -> NSPredicate {
    NSPredicate(
      format: "elementType == %lu AND value == %@", XCUIElement.ElementType.staticText.rawValue,
      value)
  }

  /// What an element says, as its value or its label, without the marks that keep its
  /// direction.
  @MainActor
  private func text(of element: XCUIElement) -> String {
    guard element.exists else { return "" }
    let words = [element.value as? String, element.label].compactMap(\.self)
    let text = words.first { !$0.isEmpty } ?? ""
    return String(text.unicodeScalars.filter { !$0.properties.isBidiControl })
  }

  @MainActor
  private func isOn(_ element: XCUIElement) -> Bool {
    (element.value as? NSNumber)?.boolValue ?? (element.value as? String == "1")
  }

  @MainActor
  private func wait(timeout: TimeInterval = 5, until condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !condition() {
      guard Date() < end else { return false }
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    return true
  }
}

// MARK: - Words

/// What the welcome and the panes say in a language, as the String Catalog has it.
private struct Words {
  /// The app's language setting, its code, and the locale whose digits it writes.
  let language: String
  let code: String
  let numbers: String
  var isRightToLeft = false

  let window: String
  let welcome: String
  let notifications: String
  let reminders: String
  let calculation: String
  let ready: String
  /// "Step 2 of 5", with its numbers as text.
  let step: String
  /// How Ready's sentence begins.
  let nextPrayer: String

  let currentLocation: String
  let otherMethod: String
  let today: String
  let notificationsPane: String
  let calculationPane: String
  let playAdhan: String
  let systemSound: String

  static let english = Words(
    language: "english", code: "en", numbers: "en", window: "Welcome to Salah",
    welcome: "Prayer times, calm and on time", notifications: "How should Salah alert you?",
    reminders: "Reminders before and after", calculation: "How times are calculated",
    ready: "You’re all set", step: "Step %@ of %@", nextPrayer: "Next prayer: ",
    currentLocation: "Current location", otherMethod: "Muslim World League", today: "Today",
    notificationsPane: "Notifications", calculationPane: "Calculation",
    playAdhan: "Play the adhan", systemSound: "System default")

  static let arabic = Words(
    language: "arabic", code: "ar", numbers: "ar-SA", isRightToLeft: true,
    window: "مرحبًا بك في «صلاة»", welcome: "مواقيت الصلاة بدقة وهدوء",
    notifications: "كيف تريد أن ينبّهك تطبيق صلاة؟", reminders: "تذكير قبل الصلاة وبعدها",
    calculation: "طريقة حساب المواقيت", ready: "كل شيء جاهز", step: "الخطوة %@ من %@",
    nextPrayer: "الصلاة القادمة: ", currentLocation: "الموقع الحالي",
    otherMethod: "رابطة العالم الإسلامي", today: "اليوم", notificationsPane: "التنبيهات",
    calculationPane: "الحساب", playAdhan: "تشغيل الأذان", systemSound: "صوت النظام")
}
