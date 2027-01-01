import XCTest

/// Checks Settings controls and the Appearance preview in the running app's accessibility
/// tree, and runs Xcode's accessibility audit on Settings and the menu-bar dropdown.
final class SettingsAccessibilityUITests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  @MainActor
  func testNotificationVolumeHasEnglishAccessibleName() throws {
    try assertVolumeName(language: "english", code: "en", pane: "Notifications", name: "Volume")
  }

  @MainActor
  func testNotificationVolumeHasArabicAccessibleName() throws {
    try assertVolumeName(
      language: "arabic", code: "ar", pane: "التنبيهات", name: "مستوى الصوت")
  }

  @MainActor
  func testAppearancePreviewShowsTheMediumWidgetInEnglish() throws {
    try assertAppearancePreview(
      language: "english", code: "en", pane: "Appearance", system: "System",
      switchTitle: "Follow the time of day", switchDetail: "The sky follows the prayer you’re in.")
  }

  @MainActor
  func testAppearancePreviewShowsTheMediumWidgetInArabic() throws {
    try assertAppearancePreview(
      language: "arabic", code: "ar", pane: "المظهر", system: "النظام",
      switchTitle: "اتباع وقت اليوم", switchDetail: "يتغيّر لون السماء بحسب وقت الصلاة الحالية.")
  }

  /// Xcode's accessibility audit finds nothing in what each pane of the window, Today and the
  /// settings, shows when it opens: every control there has a description and can be found
  /// and hit, and its text has enough contrast. `isSetAside` lists, with reasons, what the
  /// test doesn't hold the panes to.
  @MainActor
  func testEveryPanePassesTheAccessibilityAudit() throws {
    try assertEveryPanePassesTheAudit(appearance: "light")
  }

  @MainActor
  func testEveryPanePassesTheAccessibilityAuditInDarkAppearance() throws {
    try assertEveryPanePassesTheAudit(appearance: "dark")
  }

  @MainActor
  private func assertEveryPanePassesTheAudit(appearance: String) throws {
    let app = XCUIApplication()
    app.launchArguments = VoiceOverSpeechUITests.launch([
      "-salah.debug.now": "2026-06-02T15:39:00+03:00", "-salah.appearance": appearance,
      "-salah.followsTimeOfDay": "YES", "-salah.debug.withoutLocationUpdates": "YES",
      "-salah.debug.pane": "today",
    ])
    app.launch()
    addTeardownBlock { @MainActor in app.terminate() }

    let settings = app.salahWindow
    XCTAssertTrue(settings.waitForExistence(timeout: 30), app.windows.debugDescription)
    app.activate()
    var issues: [String] = []
    for pane in ["Today"] + Self.panes {
      settings.selectPane(pane)
      XCTAssertTrue(
        VoiceOverSpeechUITests.eventually { settings.title == pane }, settings.debugDescription)
      if pane == "Today" {
        XCTAssertTrue(
          settings.staticTexts.matching(NSPredicate(format: "value BEGINSWITH %@", "Next: Maghrib"))
            .firstMatch.waitForExistence(timeout: 5), settings.debugDescription)
      }
      let preview = settings.descendants(matching: .any)["appearance.preview"]
      let previewFrame =
        pane == "Appearance" && preview.waitForExistence(timeout: 5)
        ? preview.frame : nil
      issues += try audit(app, in: pane, window: settings, preview: previewFrame)
    }
    report(issues)
  }

  @MainActor
  func testCustomCalculationFieldsHaveNames() {
    let app = XCUIApplication()
    app.launchArguments = VoiceOverSpeechUITests.launch([
      "-salah.debug.pane": "calculation", "-salah.method": "7",
    ])
    app.launch()
    addTeardownBlock { @MainActor in app.terminate() }
    for prayer in ["Fajr angle", "Isha angle"] {
      XCTAssertTrue(
        app.salahWindow.textFields[prayer].waitForExistence(timeout: 10), app.debugDescription)
    }
  }

  @MainActor
  func testLocationSearchCanBeClearedByItsNamedButton() throws {
    let app = XCUIApplication()
    app.launchArguments = VoiceOverSpeechUITests.launch(["-salah.debug.pane": "location"])
    app.launch()
    addTeardownBlock { @MainActor in app.terminate() }
    app.activate()
    let field = app.salahWindow.textFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.click()
    field.typeText("Makkah")
    XCTAssertEqual(field.value as? String, "Makkah")
    let clear = app.salahWindow.buttons["Clear search"]
    XCTAssertTrue(clear.waitForExistence(timeout: 5), app.salahWindow.debugDescription)
    clear.click()
    XCTAssertTrue(clear.waitForNonExistence(timeout: 5))
    XCTAssertTrue(field.exists)
    let cleared = try XCTUnwrap(field.value as? String, field.debugDescription)
    XCTAssertTrue(cleared.isEmpty || cleared == field.placeholderValue, field.debugDescription)
  }

  /// The time zone's pop-up, which shows only the zone, has its name for VoiceOver.
  @MainActor
  func testTheTimeZonePickerHasItsName() throws {
    let app = XCUIApplication()
    app.launchArguments = SalahUITests.quietLaunch + ["-salah.debug.withoutSystemPrompts", "YES"]
    app.open(try XCTUnwrap(URL(string: "salah://settings")))
    addTeardownBlock { @MainActor in app.terminate() }

    let settings = app.salahWindow
    XCTAssertTrue(settings.waitForExistence(timeout: 30), app.windows.debugDescription)
    settings.selectPane("Location")
    let picker = settings.popUpButtons["Time zone"]
    XCTAssertTrue(picker.waitForExistence(timeout: 10), settings.debugDescription)
  }

  /// Xcode's accessibility audit finds nothing in the menu-bar dropdown, apart from what
  /// `isSetAside` lists.
  @MainActor
  func testMenuBarDropdownPassesTheAccessibilityAudit() throws {
    let app = XCUIApplication()
    app.launchArguments = VoiceOverSpeechUITests.launch([
      "-salah.closeNoteShown": "YES", "-salah.appearance": "dark",
      "-salah.debug.now": "2026-06-02T15:20:00+03:00",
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
    XCTAssertTrue(
      app.buttons["menu.quit"].waitForExistence(timeout: 10), app.windows.debugDescription)
    // SwiftUI exposes the MenuBarExtra's panel as a dialog, without a Window node.
    let dropdown = app.dialogs.containing(.button, identifier: "menu.quit").firstMatch
    XCTAssertTrue(dropdown.waitForExistence(timeout: 10), app.dialogs.debugDescription)
    XCTAssertEqual(dropdown.title, "Salah")
    report(try audit(app, in: "the menu-bar dropdown", window: dropdown, preview: nil))
    try assertPressedRowContrast(in: dropdown)
    dropdown.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(dropdown.waitForNonExistence(timeout: 10), "Escape closes the focused schedule")
  }

  /// Hover and hold the passed row itself. Its real backdrop must change while its
  /// text stays readable. Release the mouse even if the screenshot cannot be taken.
  @MainActor
  private func assertPressedRowContrast(in dropdown: XCUIElement) throws {
    let name = dropdown.staticTexts["menu.row.fajr.passed.name"]
    XCTAssertTrue(name.exists)
    let frame = name.frame
    let header = dropdown.staticTexts["menu.header"]
    header.hover()
    let idle = try XCTUnwrap(RenderedContrast(dropdown)?.sample(in: frame))
    let position = name.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    position.hover()
    func sample(_ state: String, after previous: RenderedContrast.Sample) throws
      -> RenderedContrast.Sample
    {
      var sample: RenderedContrast.Sample?
      let changed = VoiceOverSpeechUITests.eventually {
        sample = RenderedContrast(dropdown)?.sample(in: frame)
        return (sample?.background ?? 0) > previous.background
      }
      XCTAssertTrue(changed, "\(state) background \(String(describing: sample)) after \(previous)")
      return try XCTUnwrap(sample)
    }
    let hover = try sample("Hovered", after: idle)
    XCTAssertGreaterThan(hover.background, idle.background)
    XCTAssertGreaterThanOrEqual(hover.ratio, 4.5)

    let point = try XCTUnwrap(CGEvent(source: nil)).location
    XCTAssertTrue(frame.contains(point), "The pointer at \(point) must be over Fajr at \(frame)")
    let down = try XCTUnwrap(
      CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseDown,
        mouseCursorPosition: point, mouseButton: .left))
    let drag = try XCTUnwrap(
      CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseDragged,
        mouseCursorPosition: CGPoint(x: point.x + 2, y: point.y), mouseButton: .left))
    let up = try XCTUnwrap(
      CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseUp,
        mouseCursorPosition: point, mouseButton: .left))
    down.post(tap: .cghidEventTap)
    defer { up.post(tap: .cghidEventTap) }
    drag.post(tap: .cghidEventTap)
    let pressed = try sample("Pressed", after: hover)
    XCTAssertGreaterThan(pressed.background, hover.background)
    XCTAssertGreaterThanOrEqual(pressed.ratio, 4.5)
  }

  /// The real dropdown's text holds 4.5:1, and its marks, the prayers' glyphs, the bells and
  /// Quit, 3:1, measured in a picture of it: in light and dark, in each state a launch can
  /// bring up, in the look that Increase Contrast in System Settings gives it now.
  /// `DropdownPart` says what it leaves out. While a sound plays or something needs attention,
  /// only `VisualBaselineTests` draws the dropdown, and `PaletteContrastTests` holds its
  /// colors to the same floors. Skips on a display that isn't Retina, whose pictures have too
  /// few pixels for thin strokes.
  @MainActor
  func testDropdownTextAndMarksHoldTheirContrast() throws {
    let look = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    var measured = ["Increase Contrast \(look ? "on" : "off")"]
    defer {
      let table = XCTAttachment(string: measured.joined(separator: "\n"))
      table.name = "Measured contrast, \(measured[0])"
      table.lifetime = .keepAlways
      add(table)
      print(measured.joined(separator: "\n"))
    }
    for appearance in ["light", "dark"] {
      for (state, clock, title) in [
        ("before a prayer", "13:19", "Next prayer"), ("close to a prayer", "15:20", "Next prayer"),
        ("after a prayer", "15:39", "Now"), ("after the day's last", "22:30", "Tomorrow"),
        ("silent", "13:19", "Next prayer"),
      ] {
        let isSilent = state == "silent"
        let app = XCUIApplication()
        app.launchArguments = VoiceOverSpeechUITests.launch([
          "-salah.closeNoteShown": "YES", "-salah.appearance": appearance,
          "-salah.debug.now": "2026-06-02T\(clock):00+03:00",
          "-salah.silentMode": isSilent ? "YES" : "NO",
        ])
        let dropdown = try openDropdown(of: app)
        // The panel fades in.
        Thread.sleep(forTimeInterval: 0.5)
        let picture = try XCTUnwrap(RenderedContrast(dropdown))
        try XCTSkipIf(picture.scale < 2, "Salah's menu bar isn't on a Retina display.")
        let image = XCTAttachment(screenshot: picture.screenshot)
        image.name = "Dropdown, \(appearance), \(state), \(measured[0])"
        image.lifetime = .keepAlways
        add(image)
        continueAfterFailure = true
        let parts = DropdownPart.all(in: Self.elements(of: try dropdown.snapshot()))
        let missing = DropdownPart.missing(from: parts, title: title, isSilent: isSilent)
        XCTAssertEqual(missing, [], "\(appearance), \(state): parts that weren't found")
        for part in parts {
          let sample = part.isText ? picture.sample(in: part.frame) : picture.mark(in: part.frame)
          let place = "\(appearance), \(state): \(part.name)"
          let ratio = sample.map { String(format: "%.2f", $0.ratio) } ?? "not measured"
          measured.append("\(ratio)  \(part.isText ? "text" : "mark")  \(place)")
          XCTAssertGreaterThanOrEqual(sample?.ratio ?? 0, part.isText ? 4.5 : 3, place)
        }
        continueAfterFailure = false
        app.terminate()
      }
    }
  }

  /// The texts and the buttons of the dropdown, as `DropdownPart` reads them.
  @MainActor
  private static func elements(of dropdown: any XCUIElementSnapshot) -> [DropdownPart.Element] {
    var elements: [DropdownPart.Element] = []
    var unread = [dropdown]
    while let element = unread.popLast() {
      unread += element.children
      guard [.staticText, .button].contains(element.elementType) else { continue }
      // AppKit gives a static text's words as its value.
      let text = element.label.isEmpty ? element.value as? String ?? "" : element.label
      elements.append(
        DropdownPart.Element(
          id: element.identifier, text: text, frame: element.frame,
          isButton: element.elementType == .button, isEnabled: element.isEnabled))
    }
    return elements
  }

  /// Launches `app` into the menu bar and opens its dropdown. Skips when the menu bar is full.
  @MainActor
  private func openDropdown(of app: XCUIApplication) throws -> XCUIElement {
    app.launch()
    addTeardownBlock { @MainActor in app.terminate() }
    app.activate()
    app.closeWindowToMenuBar()
    let statusItem = app.statusItems.firstMatch
    XCTAssertTrue(statusItem.waitForExistence(timeout: 30))
    try XCTSkipUnless(
      SalahUITests.canClick(statusItem.frame) && statusItem.isHittable,
      "The menu bar is full: Salah's status item can't be clicked.")
    statusItem.click()
    let dropdown = app.dialogs.containing(.button, identifier: "menu.quit").firstMatch
    XCTAssertTrue(dropdown.waitForExistence(timeout: 10), app.dialogs.debugDescription)
    return dropdown
  }

  @MainActor
  func testRenderedContrastRejectsFaintTextAndIsolatedPixels() throws {
    let background = Array(repeating: 1.0, count: 800)
    for outliers in [2, 25] {
      let faint =
        background + Array(repeating: 0.4, count: 200 - outliers)
        + Array(repeating: 0.0, count: outliers)
      XCTAssertLessThan(try XCTUnwrap(RenderedContrast.sample(faint)).ratio, 4.5)
    }
    XCTAssertFalse(RenderedContrast.canMeasure("menu.row.asr.current.detail"))
    XCTAssertTrue(RenderedContrast.canMeasure("menu.row.asr.next.detail"))
    let readable = background + Array(repeating: 0.1, count: 200)
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(RenderedContrast.sample(readable)).ratio, 4.5)
  }

  /// A mark counts by its main layer, not by the fainter ones behind it, and not by a few
  /// stronger pixels of something else.
  @MainActor
  func testRenderedContrastRejectsFaintMarks() throws {
    func mark(_ ink: [(luminance: Double, pixels: Int)]) -> Double? {
      let pixels = ink.flatMap { Array(repeating: $0.luminance, count: $0.pixels) }
      let crop = Array(repeating: 1.0, count: 1296 - pixels.count) + pixels
      return RenderedContrast.mark(crop)?.ratio
    }
    // Dhuhr's sun, whose disc is the smallest main layer.
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(mark([(0.24, 25), (0.5, 112)])), 3)
    XCTAssertLessThan(try XCTUnwrap(mark([(0.4, 200)])), 3, "faint throughout")
    XCTAssertLessThan(try XCTUnwrap(mark([(0, 25), (0.6, 175)])), 3, "with isolated pixels")
    XCTAssertNil(mark([(0, 8)]), "gone, but for a few pixels of something else")
  }

  @MainActor
  func testDropdownDurationHasEnglishTextSemantics() throws {
    try assertDurationTextSemantics(
      language: VoiceOverSpeechUITests.english, at: "2026-06-02T15:20:00+03:00")
  }

  @MainActor
  func testDropdownDurationHasArabicTextSemantics() throws {
    try assertDurationTextSemantics(
      language: VoiceOverSpeechUITests.arabic, at: "2026-06-02T15:39:00+03:00")
  }

  /// Uses only the existing pure schedule/language fixtures. It never creates a
  /// speech service or changes screen-reader state.
  @MainActor
  private func assertDurationTextSemantics(
    language: VoiceOverSpeechUITests.Language, at clock: String
  ) throws {
    let app = XCUIApplication()
    app.launchArguments = VoiceOverSpeechUITests.launch([
      "-salah.closeNoteShown": "YES", "-salah.debug.now": clock,
      "-salah.appLanguage": language.setting, "-AppleLanguages": "(\(language.code))",
    ])
    let start = try XCTUnwrap(ISO8601DateFormatter().date(from: clock))
    let launched = Date()
    app.launch()
    addTeardownBlock { @MainActor in app.terminate() }
    app.activate()
    app.closeWindowToMenuBar()
    let status = app.statusItems.firstMatch
    XCTAssertTrue(status.waitForExistence(timeout: 30))
    try XCTSkipUnless(
      SalahUITests.canClick(status.frame) && status.isHittable,
      "The menu bar is full: Salah's status item cannot be clicked.")

    var issues: [String] = []
    for opening in 1...2 {
      status.click()
      let dropdown = app.dialogs.containing(.button, identifier: "menu.quit").firstMatch
      XCTAssertTrue(dropdown.waitForExistence(timeout: 10), app.debugDescription)
      XCTAssertEqual(dropdown.buttons["menu.quit"].label, language.quit)
      let query = dropdown.descendants(matching: .any).matching(identifier: "menu.hero.duration")
      XCTAssertTrue(query.firstMatch.waitForExistence(timeout: 10), dropdown.debugDescription)
      XCTAssertEqual(query.count, 1, dropdown.debugDescription)
      let duration = query.firstMatch
      XCTAssertEqual(duration.elementType, .staticText, duration.debugDescription)
      XCTAssertEqual(dropdown.staticTexts.matching(identifier: "menu.hero.duration").count, 1)
      XCTAssertEqual(duration.descendants(matching: .any).count, 0)
      // AppKit exposes a static text element's content as AXValue.
      let text = try XCTUnwrap(duration.value as? String, duration.debugDescription)
      let expected = VoiceOverSpeechUITests.countdowns(
        from: start, to: start.addingTimeInterval(Date().timeIntervalSince(launched) + 60),
        in: language)
      XCTAssertTrue(expected.contains(text), "\(text)\nExpected: \(expected)")
      // The duration still follows the focus name visually; its element remains
      // in the hero rather than moving to the bottom of the dialog.
      let name = dropdown.staticTexts["menu.hero.name"]
      let prayer = try XCTUnwrap(name.value as? String, dropdown.debugDescription)
      XCTAssertTrue(text.contains(prayer), text)
      XCTAssertGreaterThanOrEqual(duration.frame.minY, name.frame.maxY - 1)
      XCTAssertLessThan(duration.frame.maxY, dropdown.buttons["menu.quit"].frame.minY)
      let elements = dropdown.descendants(matching: .any).allElementsBoundByAccessibilityElement
      let nameIndex = try XCTUnwrap(
        elements.firstIndex { $0.identifier == "menu.hero.name" })
      let durationIndex = try XCTUnwrap(
        elements.firstIndex { $0.identifier == "menu.hero.duration" })
      let quitIndex = try XCTUnwrap(
        elements.firstIndex { $0.elementType == .button && $0.label == language.quit })
      XCTAssertLessThan(nameIndex, durationIndex)
      XCTAssertLessThan(durationIndex, quitIndex)
      let attachment = XCTAttachment(string: dropdown.debugDescription)
      attachment.name = "Dropdown text semantics \(language.code), opening \(opening)"
      attachment.lifetime = .keepAlways
      add(attachment)
      let screenshot = XCTAttachment(screenshot: dropdown.screenshot())
      screenshot.name = "Dropdown \(language.code), opening \(opening)"
      screenshot.lifetime = .keepAlways
      add(screenshot)
      issues += try audit(app, in: "dropdown \(language.code)", window: dropdown, preview: nil)
      status.click()
      XCTAssertTrue(
        dropdown.waitForNonExistence(timeout: 5), "Closing the dropdown must remove its duration")
    }
    report(issues)
  }

  /// The Settings panes, by their English names.
  static let panes = [
    "General", "Location", "Calculation", "Adjustments", "Notifications", "Appearance",
  ]

  /// Runs every audit on what the app shows now, and describes each issue it finds, except
  /// those `isSetAside` lists.
  @MainActor
  private func audit(
    _ app: XCUIApplication, in place: String, window: XCUIElement?, preview: CGRect?
  ) throws -> [String] {
    var issues: [String] = []
    let windowFrame = window?.frame
    let windowTitle = window?.title
    let checksSchedule = window?.elementType == .dialog || place == "Today"
    let rendering = checksSchedule ? window.flatMap(RenderedContrast.init) : nil
    var measurements: [String] = []
    let sidebar = window?.outlines["Sidebar"]
    let sidebarFrame = sidebar?.exists == true ? sidebar?.frame : nil
    try app.performAccessibilityAudit { issue in
      if Self.isSetAside(
        issue, windowFrame: windowFrame, windowTitle: windowTitle, sidebar: sidebarFrame,
        preview: preview)
      {
        return true
      }
      // XCTest can flag a small, antialiased time even when its actual ink and
      // background contrast by 9:1. Measure the same visible text in the panel.
      if issue.auditType == .contrast, let element = issue.element,
        element.elementType == .staticText, RenderedContrast.canMeasure(element.identifier),
        let sample = rendering?.sample(in: element.frame)
      {
        measurements.append("\(element.value ?? element.label)  \(sample.ratio):1")
        if sample.ratio >= 4.5 { return true }
      }
      issues.append(
        "\(place): \(issue.compactDescription). \(issue.detailedDescription)\n"
          + (issue.element?.debugDescription ?? "no element"))
      return true
    }
    if !measurements.isEmpty, let rendering {
      let receipt = XCTAttachment(string: measurements.joined(separator: "\n"))
      receipt.name = "Measured text contrast in \(place)"
      receipt.lifetime = .keepAlways
      add(receipt)
      let image = XCTAttachment(screenshot: rendering.screenshot)
      image.name = "Rendered text in \(place)"
      image.lifetime = .keepAlways
      add(image)
    }
    return issues
  }

  /// What the test sets aside:
  /// - parts Salah doesn't draw: the system's Touch Bar element, the window's title, which
  ///   macOS draws, and the window's own content group, which has the window's frame;
  /// - the window's sidebar, which `NavigationSplitView` draws: its column's group, the
  ///   Settings header in the system's secondary style, and the text of a row while its
  ///   selection changes, which the audit reads without a description;
  /// - the missing press action the audit reports for SwiftUI's own pop-up and disclosure
  ///   controls, and the description it wants for a slider's knob. Whether VoiceOver
  ///   operates those controls is a step in #17;
  /// - contrast of text the window's edge or scrolling cuts off, which the audit measures
  ///   against whatever covers it. The test doesn't scroll, so rows below a pane's first
  ///   screen aren't measured;
  /// - contrast of the text in the Appearance preview, which draws the widget on its sky.
  ///   The audit reports every text element of the preview, passed rows included, so the
  ///   test can't tell a real failure there from one it would report anyway.
  ///   `PaletteContrastTests` (SalahTests) covers that text instead: it measures the text
  ///   and mark tokens the widget draws against each time of day's sky and the next row's
  ///   wash, in light and dark, with and without Increase Contrast, holding text to 4.5:1
  ///   and marks and passed rows to 3:1.
  @MainActor
  private static func isSetAside(
    _ issue: XCUIAccessibilityAuditIssue, windowFrame: CGRect?, windowTitle: String?,
    sidebar: CGRect? = nil, preview: CGRect?
  ) -> Bool {
    guard let element = issue.element else { return false }
    let type = element.elementType
    let frame = element.frame
    if type == .touchBar { return true }
    if let sidebar, type == .group || type == .staticText,
      issue.auditType == .sufficientElementDescription || issue.auditType == .contrast,
      frame.minX >= sidebar.minX - 1, frame.maxX <= sidebar.maxX + 1
    {
      return true
    }
    if issue.auditType == .sufficientElementDescription, type == .group, frame == windowFrame {
      return true
    }
    if issue.auditType == .action, type == .popUpButton || type == .disclosureTriangle {
      return true
    }
    if issue.auditType == .sufficientElementDescription, type == .valueIndicator { return true }
    guard issue.auditType == .contrast else { return false }
    if let windowFrame, !windowFrame.contains(frame) { return true }
    if let windowTitle, !windowTitle.isEmpty, let windowFrame,
      element.value as? String == windowTitle,
      frame.minY < windowFrame.minY + 40
    {
      return true
    }
    if let preview, type == .staticText, preview.contains(frame) { return true }
    return false
  }

  /// Attaches the issues, and fails if there are any.
  @MainActor
  private func report(_ issues: [String]) {
    let attachment = XCTAttachment(
      string: issues.isEmpty ? "No issues" : issues.joined(separator: "\n\n"))
    attachment.name = "Accessibility audit"
    attachment.lifetime = .keepAlways
    add(attachment)
    XCTAssertTrue(issues.isEmpty, issues.joined(separator: "\n\n"))
  }

  /// The running Appearance pane: the appearance pop-up, the time-of-day switch, and the
  /// medium widget's preview at its measured desktop height, its text inside it. Turning the
  /// switch off and on keeps the preview whole. The preview's accessibility container fills
  /// the form's width; the rendered baselines check the widget's exact width and colors.
  @MainActor
  private func assertAppearancePreview(
    language: String, code: String, pane: String, system: String, switchTitle: String,
    switchDetail: String
  ) throws {
    let app = XCUIApplication()
    var arguments = SalahUITests.quietLaunch
    let languageIndex = try XCTUnwrap(arguments.firstIndex(of: "-salah.appLanguage"))
    let systemLanguageIndex = try XCTUnwrap(arguments.firstIndex(of: "-AppleLanguages"))
    arguments[languageIndex + 1] = language
    arguments[systemLanguageIndex + 1] = "(\(code))"
    // Tall enough to show the whole pane, preview included, without scrolling.
    app.launchArguments =
      arguments + [
        "-salah.debug.withoutSystemPrompts", "YES", "-salah.followsTimeOfDay", "YES",
        "-salah.debug.windowSize", "888x640",
      ]
    app.open(try XCTUnwrap(URL(string: "salah://settings")))
    addTeardownBlock { @MainActor in app.terminate() }

    let settings = app.salahWindow
    XCTAssertTrue(settings.waitForExistence(timeout: 30), app.windows.debugDescription)
    settings.selectPane(pane)

    // The pane's pop-up and switch have no name of their own for XCTest (VoiceOver names
    // them after their rows); once the preview shows, they're the pane's only ones.
    let preview = settings.descendants(matching: .any)["appearance.preview"]
    XCTAssertTrue(preview.waitForExistence(timeout: 10), settings.debugDescription)
    XCTAssertEqual(settings.popUpButtons.count, 1, settings.debugDescription)
    XCTAssertEqual(settings.popUpButtons.firstMatch.value as? String, system)
    XCTAssertEqual(settings.switches.count, 1, settings.debugDescription)
    let followsTimeOfDay = settings.switches.firstMatch
    let title = settings.staticTexts[switchTitle]
    let detail = settings.staticTexts[switchDetail]
    XCTAssertTrue(title.exists && detail.exists, settings.debugDescription)
    XCTAssertEqual(followsTimeOfDay.frame.midY, title.frame.union(detail.frame).midY, accuracy: 2)

    for step in ["on", "off", "on again"] {
      if step != "on" {
        let before = followsTimeOfDay.value as? NSNumber
        followsTimeOfDay.click()
        XCTAssertTrue(
          Self.waitForAppearanceUpdate { followsTimeOfDay.value as? NSNumber != before },
          followsTimeOfDay.debugDescription)
      }
      attachAppearancePreview(settings: settings, preview: preview, code: code, step: step)
      XCTAssertEqual(preview.frame.height, 164, accuracy: 0.5, preview.debugDescription)
      let windowBounds = settings.frame.insetBy(dx: -0.5, dy: -0.5)
      let previewBounds = preview.frame.insetBy(dx: -0.5, dy: -0.5)
      XCTAssertTrue(windowBounds.contains(preview.frame), settings.debugDescription)
      let texts = preview.staticTexts.allElementsBoundByIndex
      XCTAssertFalse(texts.isEmpty, preview.debugDescription)
      for text in texts {
        let frame = text.frame
        XCTAssertGreaterThan(frame.width, 0, text.debugDescription)
        XCTAssertGreaterThan(frame.height, 0, text.debugDescription)
        XCTAssertTrue(previewBounds.contains(frame), text.debugDescription)
      }
    }
  }

  @MainActor
  private func attachAppearancePreview(
    settings: XCUIElement, preview: XCUIElement, code: String, step: String
  ) {
    let screenshot = XCTAttachment(screenshot: settings.screenshot())
    screenshot.name = "Appearance preview: \(code), \(step)"
    screenshot.lifetime = .keepAlways
    add(screenshot)
    let tree = XCTAttachment(string: settings.debugDescription + "\n\n" + preview.debugDescription)
    tree.name = "Appearance accessibility: \(code), \(step)"
    tree.lifetime = .keepAlways
    add(tree)
  }

  @MainActor
  private static func waitForAppearanceUpdate(_ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(5)
    repeat {
      if condition() { return true }
      Thread.sleep(forTimeInterval: 0.1)
    } while Date() < deadline
    return condition()
  }

  @MainActor
  private func assertVolumeName(language: String, code: String, pane: String, name: String)
    throws
  {
    let app = XCUIApplication()
    var arguments = SalahUITests.quietLaunch
    let languageIndex = try XCTUnwrap(arguments.firstIndex(of: "-salah.appLanguage"))
    let systemLanguageIndex = try XCTUnwrap(arguments.firstIndex(of: "-AppleLanguages"))
    arguments[languageIndex + 1] = language
    arguments[systemLanguageIndex + 1] = "(\(code))"
    app.launchArguments =
      arguments + [
        "-salah.debug.withoutSystemPrompts", "YES",
        "-salah.alertVolume", "50", "-salah.silentMode", "NO",
      ]
    app.open(try XCTUnwrap(URL(string: "salah://settings")))
    addTeardownBlock { @MainActor in app.terminate() }

    let settings = app.salahWindow
    XCTAssertTrue(settings.waitForExistence(timeout: 30), app.windows.debugDescription)
    settings.selectPane(pane)

    let volume = settings.sliders.firstMatch
    XCTAssertTrue(volume.waitForExistence(timeout: 10), settings.debugDescription)
    XCTAssertEqual(settings.sliders.count, 1, "The Notifications pane has one volume slider")
    XCTAssertEqual(volume.label, name, volume.debugDescription)
    XCTAssertTrue(volume.isEnabled)

    let attachment = XCTAttachment(string: volume.debugDescription)
    attachment.name = "Notification volume accessibility: \(code)"
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
