import XCTest

/// Gives XCTest more time than its own limits, which it can run into on an overloaded machine.
///
/// XCTest learns that the app is up or gone, and gets its pictures, from the simulator's
/// `testmanagerd`. Without CPU to spare that can take minutes while the app is fine: on GitHub's
/// runners, XCTest heard of a launch up to 113 seconds after it had asked for it, and a picture
/// was ready only after 46. XCTest gives up after 60 and 30 seconds, which ends the journey (#89).
///
/// A query for an element waits as well. XCTest's code in the app logs every element it reads, and
/// the app has to wait until `xcodebuild` has taken those lines. On a runner that once took three
/// minutes, while XCTest gives each of its three tries 30 seconds. Here each try gets 120, so an
/// app that never answers fails after six minutes instead of a minute and a half.
///
/// This is the bundle's principal class (`NSPrincipalClass` in `Info.plist`): XCTest creates it
/// when it loads the bundle, before any test runs.
@objc(IOSJourneyLimits)
nonisolated final class IOSJourneyLimits: NSObject {
  /// What the next step may take. XCTest's own limit is 60 seconds.
  @MainActor private static var stateLimit = 300.0

  override init() {
    super.init()
    Self.setLimit("_XCTSetEventConfirmationTimeout", to: 300)  // for pictures and taps
    Self.setLimit("_XCTSetXPCRequestTimeout", to: 120)  // for each of a query's three tries
  }

  /// Runs a step that ends when XCTest hears of the app's state.
  ///
  /// Before every tap XCTest waits just as long for an app that doesn't come to rest, so the limit
  /// is raised for these steps only. Once a step has failed or taken all its time, the rest of the
  /// run gets XCTest's own limit, or an app that doesn't launch or come to rest would cost five
  /// minutes in every journey.
  @MainActor
  static func awaitState(_ step: () -> Void) {
    let limit = stateLimit
    setLimit("_XCTSetApplicationStateTimeout", to: limit)
    stateLimit = 60  // and stays so when XCTest ends the test inside the step
    let start = ContinuousClock.now
    step()
    if ContinuousClock.now - start < .seconds(limit) { stateLimit = limit }
    setLimit("_XCTSetApplicationStateTimeout", to: 60)
  }

  /// XCTest has no public setting for them. Without these functions it keeps its own limits.
  private static func setLimit(_ function: String, to seconds: Double) {
    guard let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), function) else {
      return print("IOSJourneyLimits: this XCTest has no \(function) and keeps its own limit")
    }
    unsafeBitCast(address, to: (@convention(c) (Double) -> Void).self)(seconds)
  }
}

/// In this bundle these stand in for XCTest's methods of the same names, so every journey gets the
/// longer limit without asking for it.
extension XCUIApplication {
  @nonobjc func launch() { IOSJourneyLimits.awaitState { self.XCUIAutomation::launch() } }
  @nonobjc func activate() { IOSJourneyLimits.awaitState { self.XCUIAutomation::activate() } }
  @nonobjc func terminate() { IOSJourneyLimits.awaitState { self.XCUIAutomation::terminate() } }
}
extension XCUISystem {
  @nonobjc func open(_ url: URL) { IOSJourneyLimits.awaitState { self.XCUIAutomation::open(url) } }
}

/// Launches the real app with an isolated, durable preferences suite. Only the first
/// launch resets it, so relaunch assertions read what the app saved. These launches use the
/// Debug build's defaults-backed preferences; `IOSProductionJourneys` covers the App Group
/// file store.
@MainActor
struct IOSJourneyApp {
  let app = XCUIApplication()
  let suite = "journey-" + UUID().uuidString
  let fixture: Bool
  let skipOnboarding: Bool
  let now: String
  var extraArguments: [String] = []

  init(
    fixture: Bool = true, skipOnboarding: Bool = true, now: String = "2026-06-02T13:19:00+03:00",
    extraArguments: [String] = []
  ) {
    self.fixture = fixture
    self.skipOnboarding = skipOnboarding
    self.now = now
    self.extraArguments = extraArguments
  }

  func launch(reset: Bool = true) {
    app.launchArguments =
      [
        "-salah.ios.testSuite", suite,
        "-salah.ios.fixture", fixture ? "true" : "false",
        "-salah.ios.skipOnboarding", skipOnboarding ? "true" : "false",
        "-salah.ios.reset", reset ? "true" : "false",
        "-salah.ios.now", now,
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      ] + extraArguments
    app.launch()
  }

  func relaunch() {
    app.terminate()
    launch(reset: false)
  }
}

extension XCTestCase {
  @MainActor
  func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
    // SwiftUI's native TabView does not carry the label's custom identifier to
    // UIKit's tab button. Query that real system control by its localized label.
    let tabLabels: [String: [String]] = [
      "tab.today": ["Today", "اليوم"],
      "tab.times": ["Times", "المواقيت"],
      "tab.qibla": ["Qibla", "القبلة"],
      "tab.settings": ["Settings", "الإعدادات"],
    ]
    if let labels = tabLabels[identifier] {
      // The regular-width sidebar exposes each native tab destination as a
      // cell and preserves its identifier, unlike the phone's tab button.
      let sidebarCell = app.cells.matching(identifier: identifier).firstMatch
      if sidebarCell.exists { return sidebarCell }
      let predicate = NSPredicate(format: "label IN %@", labels)
      let tab = app.tabBars.buttons.matching(predicate).firstMatch
      if tab.exists { return tab }
      // The regular-width native TabView can present the same destinations in
      // its sidebar instead of a tab bar.
      return app.buttons.matching(predicate).firstMatch
    }
    if identifier.hasPrefix("prayer.row.") {
      // Each prayer row also carries a trailing alert bell Button that inherits the row's
      // identifier; UIKit enumerates them in non-deterministic order, so target the row's
      // summary StaticText rather than the bell Button.
      return app.staticTexts.matching(identifier: identifier).firstMatch
    }
    return app.descendants(matching: .any).matching(identifier: identifier).firstMatch
  }

  @MainActor
  @discardableResult
  func require(
    _ identifier: String, in app: XCUIApplication, timeout: TimeInterval = 10,
    file: StaticString = #filePath, line: UInt = #line
  ) -> XCUIElement {
    let target = element(identifier, in: app)
    XCTAssertTrue(
      target.exists || target.waitForExistence(timeout: timeout),
      "Missing \(identifier).\n\(app.debugDescription)",
      file: file, line: line)
    return target
  }

  @MainActor
  func tap(
    _ identifier: String, in app: XCUIApplication,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let target = element(identifier, in: app)
    if !target.exists && !target.waitForExistence(timeout: 2) { reveal(target, in: app) }
    require(identifier, in: app, file: file, line: line)
    reveal(target, in: app)
    XCTAssertTrue(target.isHittable, "\(identifier) is not reachable", file: file, line: line)
    target.tap()
  }

  @MainActor
  func reveal(_ target: XCUIElement, in app: XCUIApplication) {
    for _ in 0..<5 where !target.isHittable {
      swipe(up: true, alongside: target, in: app)
      waitUntilStill(target)
    }
    // A row scrolled under a navigation bar still reports itself hittable, but a tap at its
    // middle reaches the bar or the status bar above it.
    for _ in 0..<3 where isUnderNavigationBar(target, in: app) {
      swipe(up: false, alongside: target, in: app)
      waitUntilStill(target)
    }
    // The same holds under a search field floating over the end of a list: the tap
    // reaches the bar until the list scrolls the row clear of it.
    for _ in 0..<3 where isUnderBottomBar(target, in: app) {
      swipe(up: true, alongside: target, in: app)
      waitUntilStill(target)
    }
  }

  /// Waits until a row a swipe has moved stops moving: until two readings of its frame, a
  /// quarter of a second apart, agree, for at most twelve readings. A row the swipe hasn't
  /// brought into the list yet gets half a second to appear first.
  ///
  /// Asked whether a row can be hit while its list is still settling, XCTest can fail to find a
  /// point to hit, and it records that as the test's failure rather than answering no. A slow
  /// simulator can still be scrolling when the swipe returns.
  @MainActor
  private func waitUntilStill(_ target: XCUIElement) {
    guard target.exists || target.waitForExistence(timeout: 0.5) else { return }
    var last = target.frame
    for _ in 0..<12 {
      Thread.sleep(forTimeInterval: 0.25)
      guard target.exists else { return }
      let now = target.frame
      if now == last { return }
      last = now
    }
  }

  /// Swipes the tallest scrolling view in the target's column, or the app before the target has
  /// a frame. On iPhone Duo's open display the window's middle is the fold, where nothing
  /// scrolls, and gestures placed by coordinates don't reach that display.
  @MainActor
  private func swipe(up: Bool, alongside target: XCUIElement, in app: XCUIApplication) {
    var surface: XCUIElement = app
    if target.exists {
      let column = target.frame.midX
      let window = app.windows.firstMatch.frame
      let columns = [app.scrollViews, app.collectionViews, app.tables]
        .flatMap { $0.allElementsBoundByIndex }
        .map { (element: $0, frame: $0.frame) }
        .filter {
          $0.frame.minX <= column && column <= $0.frame.maxX && $0.frame.intersects(window)
        }
      if let tallest = columns.max(by: { $0.frame.height < $1.frame.height }) {
        surface = tallest.element
      }
    }
    up ? surface.swipeUp() : surface.swipeDown()
  }

  @MainActor
  private func isUnderNavigationBar(_ target: XCUIElement, in app: XCUIApplication) -> Bool {
    guard target.exists else { return false }
    let frame = target.frame
    return app.navigationBars.allElementsBoundByIndex.contains { bar in
      bar.frame.minX < frame.maxX && frame.minX < bar.frame.maxX
        && frame.midY < bar.frame.maxY && !bar.frame.contains(frame)
    }
  }

  /// Whether a tap at the row's middle would reach a search field or onboarding action bar
  /// floating over the end of its list. The bar's glass reaches past the frame it reports, so
  /// the middle keeps a margin.
  @MainActor
  private func isUnderBottomBar(_ target: XCUIElement, in app: XCUIApplication) -> Bool {
    guard target.exists, target.elementType != .searchField else { return false }
    let frame = target.frame
    let middle = CGPoint(x: frame.midX, y: frame.midY)
    let lowerHalf = app.windows.firstMatch.frame.midY
    let searchOverlap = app.searchFields.allElementsBoundByIndex.map { $0.frame }.contains {
      $0.minY > lowerHalf && $0.insetBy(dx: 0, dy: -12).contains(middle) && !$0.contains(frame)
    }
    if searchOverlap { return true }
    let onboardingProgress = app.descendants(matching: .any)
      .matching(identifier: "onboarding.progress").firstMatch
    if onboardingProgress.exists {
      let progressFrame = onboardingProgress.frame
      if !progressFrame.isEmpty, progressFrame.minY > lowerHalf,
        target.identifier != "onboarding.progress",
        !target.identifier.hasSuffix(".continue"),
        !target.identifier.hasSuffix(".start"),
        !target.identifier.hasSuffix(".allow"),
        !target.identifier.hasSuffix(".chooseCity"),
        !target.identifier.hasSuffix(".continueWithout"),
        !target.identifier.hasSuffix(".openSettings"),
        frame.midY >= progressFrame.minY - 12
      {
        return true
      }
    }
    return false
  }

  /// Waits until setup shows step `number`. While the next page slides in, the one before is
  /// still there, and its step can be the first that's found.
  @MainActor
  func requireStep(
    _ number: Int, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
  ) {
    let progress = element("onboarding.progress", in: app)
    XCTAssertTrue(
      waitUntil { progress.exists && progress.label == "Step \(number) of 6" },
      "Setup doesn't show step \(number).\n\(app.debugDescription)", file: file, line: line)
  }

  @MainActor
  func back(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    // Beside iPhone Duo's vertical bar, Back leaves the navigation bar for the side bar.
    let navigationBack = app.navigationBars.buttons.firstMatch
    let sideBack = app.buttons.matching(identifier: "BackButton").firstMatch
    XCTAssertTrue(
      waitUntil(timeout: 5) { navigationBack.exists || sideBack.exists }, "Missing Back",
      file: file, line: line)
    (navigationBack.exists ? navigationBack : sideBack).tap()
  }

  @MainActor
  func switchValue(_ identifier: String, in app: XCUIApplication) -> Bool? {
    let target = app.switches.matching(identifier: identifier).firstMatch
    XCTAssertTrue(target.exists || target.waitForExistence(timeout: 10), "Missing \(identifier)")
    if let number = target.value as? NSNumber { return number.boolValue }
    switch target.value as? String {
    case "1": return true
    case "0": return false
    default: return nil
    }
  }

  @MainActor
  func setSwitch(
    _ identifier: String, to desired: Bool, in app: XCUIApplication,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let target = app.switches.matching(identifier: identifier).firstMatch
    if !target.exists && !target.waitForExistence(timeout: 2) { reveal(target, in: app) }
    XCTAssertTrue(
      target.exists || target.waitForExistence(timeout: 10), "Missing \(identifier)",
      file: file, line: line)
    reveal(target, in: app)
    XCTAssertNotNil(
      switchValue(identifier, in: app), "Missing switch value", file: file, line: line)
    if switchValue(identifier, in: app) != desired {
      // In a native Form, iOS exposes a full-row switch containing the actual
      // UISwitch thumb. Its row midpoint is outside that control's hit region.
      let thumb = target.switches.firstMatch
      (thumb.exists ? thumb : target).tap()
    }
    XCTAssertTrue(
      waitUntil { self.switchValue(identifier, in: app) == desired },
      "\(identifier) did not change", file: file, line: line)
  }

  @MainActor
  func increment(_ identifier: String, in app: XCUIApplication) {
    step("Increment", identifier, in: app)
  }

  @MainActor
  func decrement(_ identifier: String, in app: XCUIApplication) {
    step("Decrement", identifier, in: app)
  }

  @MainActor
  private func step(_ direction: String, _ identifier: String, in app: XCUIApplication) {
    let stepper = element(identifier, in: app)
    if !stepper.exists && !stepper.waitForExistence(timeout: 2) { reveal(stepper, in: app) }
    require(identifier, in: app)
    reveal(stepper, in: app)
    let identified = stepper.buttons[identifier + "-" + direction].firstMatch
    let control = identified.exists ? identified : stepper.buttons[direction].firstMatch
    XCTAssertTrue(
      control.exists || control.waitForExistence(timeout: 5),
      "No \(direction) control in \(identifier).\n\(stepper.debugDescription)")
    let previous = value(identifier, in: app)
    control.tap()
    XCTAssertTrue(
      waitUntil { self.value(identifier, in: app) != previous },
      "\(identifier) must change when its native \(direction) control is tapped")
  }

  @MainActor
  func value(_ identifier: String, in app: XCUIApplication) -> String {
    let target = require(identifier, in: app)
    if let value = target.value as? String, !value.isEmpty { return value }
    return target.label
  }

  @MainActor
  func selectCity(_ query: String, matching cityName: String, in app: XCUIApplication) {
    searchCity(query, matching: cityName, in: app).tap()
  }

  @MainActor
  @discardableResult
  func searchCity(_ query: String, matching cityName: String, in app: XCUIApplication)
    -> XCUIElement
  {
    let search = require("location.searchField", in: app)
    reveal(search, in: app)
    search.tap()
    search.typeText(query)
    return requireCityResult(cityName, in: app)
  }

  /// Waits for the city in the results of Apple's live search.
  ///
  /// A single search sometimes fails, for example when Apple's service refuses it. When the page
  /// says that it could not search cities, which it says for any error, the journey presses Try
  /// again, as a person would: once per search, and the log says so. A second error fails, like any
  /// other message, another city or no answer.
  @MainActor
  @discardableResult
  func requireCityResult(_ cityName: String, in app: XCUIApplication) -> XCUIElement {
    let labels = cityNames(cityName).map { NSPredicate(format: "label CONTAINS[c] %@", $0) }
    let result = app.buttons.matching(
      NSCompoundPredicate(andPredicateWithSubpredicates: [
        NSPredicate(format: "identifier BEGINSWITH %@", "location.result."),
        NSCompoundPredicate(orPredicateWithSubpredicates: labels),
      ])
    ).firstMatch
    let problem = element("location.searchError", in: app)
    let refusal = "Could not search cities. Check your connection and try again."
    let refused = app.staticTexts.matching(
      NSPredicate(format: "identifier == %@ AND label == %@", "location.searchError", refusal)
    ).firstMatch

    var story = "The page says: "
    let deadline = Date().addingTimeInterval(45)
    while !result.waitForExistence(timeout: 2), !refused.exists, Date() < deadline {}
    if !result.exists, refused.exists {
      XCTContext.runActivity(named: "The page says: \(refusal) Pressing Try again, once") { _ in
        tap("location.retrySearch", in: app)
      }
      story = "First the page said: \(refusal) After Try again it says: "
      _ = result.waitForExistence(timeout: 45)
    }
    XCTAssertTrue(
      result.exists,
      "The real city search did not return \(cityName). \(story)"
        + "\(problem.exists ? problem.label : "nothing")\n\(app.debugDescription)")
    return result
  }

  /// Presses Start, which has to close setup. If setup stays, the log gets its page, and then what
  /// the app opens when it's started again: that shows whether setup had been saved.
  @MainActor
  func finishSetup(in app: XCUIApplication, relaunch: () -> Void) {
    tap("onboarding.ready.start", in: app)
    if element("onboarding.ready.start", in: app).waitForNonExistence(timeout: 10) { return }
    continueAfterFailure = true
    XCTFail("Setup stayed after Start.\n\(app.debugDescription)")
    relaunch()
    // On iPad, Today is there behind setup too.
    let opened =
      element("onboarding.progress", in: app).waitForExistence(timeout: 30)
      ? "setup again, so setup hadn't been saved"
      : element("today.location", in: app).exists
        ? "Today, so setup had been saved" : "neither Today nor setup"
    continueAfterFailure = false
    XCTFail("Started again, the app opens \(opened).\n\(app.debugDescription)")
  }

  /// Apple Maps returns the city's English exonym, Mecca, for a Makkah query.
  /// Both names identify the same result; arbitrary first results remain rejected.
  @MainActor
  func cityMatches(_ cityName: String, label: String) -> Bool {
    cityNames(cityName).contains { label.localizedCaseInsensitiveContains($0) }
  }

  @MainActor
  private func cityNames(_ cityName: String) -> [String] {
    cityName == "Makkah" ? ["Makkah", "Mecca"] : [cityName]
  }

  @MainActor
  func waitUntil(timeout: TimeInterval = 10, _ condition: @escaping @MainActor () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
      if condition() { return true }
      Thread.sleep(forTimeInterval: 0.1)
    } while Date() < deadline
    return condition()
  }

  @MainActor
  func capture(_ name: String, in app: XCUIApplication) {
    XCTContext.runActivity(named: name) { activity in
      let attachment = XCTAttachment(screenshot: app.screenshot())
      attachment.name = name
      attachment.lifetime = .keepAlways
      activity.add(attachment)
    }
  }

  /// The app's mean luminance, from 0 for black to 1 for white, over its screenshot drawn at
  /// 32 × 32 pixels: enough to tell a light appearance from a dark one.
  @MainActor
  func meanLuminance(of app: XCUIApplication) -> Double {
    guard let image = app.screenshot().image.cgImage else { return .nan }
    let side = 32
    var pixels = [UInt8](repeating: 0, count: side * side * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
      return true
    }
    guard drawn else { return .nan }
    let total = stride(from: 0, to: pixels.count, by: 4).reduce(0.0) { sum, index in
      sum + 0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1]) + 0.0722
        * Double(pixels[index + 2])
    }
    return total / Double(side * side) / 255
  }

  @MainActor
  func captureSystem(_ name: String) {
    XCTContext.runActivity(named: name) { activity in
      let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      attachment.name = name
      attachment.lifetime = .keepAlways
      activity.add(attachment)
    }
  }
}
