import XCTest

/// Prayer alerts that renew without anyone opening Salah.
///
/// `scripts/alert-renewal-journey.sh` prepares the simulator for each of these and then reads
/// what Salah and its widget extension wrote to the system log. The app runs as it ships, with
/// its real shared container, clock and notification center.
nonisolated final class IOSAlertRenewalJourneys: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["SALAH_IOS_ALERT_RENEWAL"] != nil,
      "Run scripts/alert-renewal-journey.sh.")
  }

  @MainActor
  func testTurningNotificationsOn() {
    let app = XCUIApplication()
    app.launch()
    tap("tab.settings", in: app)
    tap("settings.alerts", in: app)
    tap("alerts.permission", in: app)
    let allow = Self.springboard.alerts.buttons["Allow"]
    XCTAssertTrue(allow.waitForExistence(timeout: 30))
    allow.tap()
    XCTAssertTrue(waitUntil { !self.element("alerts.permission", in: app).exists })
  }

  /// Opens Salah, which installs the alerts, and swipes it away.
  @MainActor
  func testOpeningSalahAndSwipingItAway() {
    let app = XCUIApplication()
    app.launch()
    require("today.nextPrayer", in: app)
    tap("tab.settings", in: app)
    tap("settings.alerts", in: app)
    waitForEveryAlert(in: app)
    swipeAway(app)
  }

  /// Waits for the next alert in Notification Center and clears it. iOS starts Salah for that
  /// without showing it.
  @MainActor
  func testClearingAnAlertStartsSalah() {
    let app = XCUIApplication()
    let alert = Self.springboard.descendants(matching: .any)
      .matching(identifier: "NotificationShortLookView")
      .matching(NSPredicate(format: "label BEGINSWITH[c] 'SALAH'")).firstMatch
    let clear = Self.springboard.buttons["Clear"].firstMatch
    let deadline = Date().addingTimeInterval(540)
    // An alert that arrives while Notification Center is closed shows as a banner first, and a
    // banner can't be cleared. The next round finds it in Notification Center.
    repeat {
      XCUIDevice.shared.press(.home)
      point(0.2, 0.002).press(forDuration: 0.05, thenDragTo: point(0.2, 0.85))
      if alert.waitForExistence(timeout: 30) { alert.swipeLeft() }
    } while !clear.waitForExistence(timeout: 5) && Date() < deadline
    XCTAssertTrue(clear.exists, "No alert arrived that can be cleared.")
    XCTAssertEqual(app.state, .notRunning)
    clear.tap()

    let started = expectation(
      for: NSPredicate { _, _ in app.state != .notRunning }, evaluatedWith: nil)
    wait(for: [started], timeout: 30)
    XCTAssertNotEqual(app.state, .runningForeground)
    // Its renewal takes a moment longer than its start.
    Thread.sleep(forTimeInterval: 15)
  }

  /// Waits until iOS holds as many alerts as it has places for.
  @MainActor
  private func waitForEveryAlert(in app: XCUIApplication) {
    let count = require("alerts.scheduledCount", in: app, timeout: 30)
    XCTAssertTrue(waitUntil(timeout: 60) { count.value as? String == "61" }, "\(count.value ?? "")")
  }

  @MainActor
  private static var springboard: XCUIApplication {
    XCUIApplication(bundleIdentifier: "com.apple.springboard")
  }

  @MainActor
  private func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
    Self.springboard.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
  }

  /// Ends the app as a person does, in the app switcher.
  @MainActor
  private func swipeAway(_ app: XCUIApplication) {
    XCUIDevice.shared.press(.home)
    Thread.sleep(forTimeInterval: 1)
    point(0.5, 0.998).press(
      forDuration: 0.05, thenDragTo: point(0.5, 0.55), withVelocity: .slow,
      thenHoldForDuration: 1.2)
    Thread.sleep(forTimeInterval: 1)
    point(0.5, 0.5).press(
      forDuration: 0.02, thenDragTo: point(0.5, 0.05), withVelocity: .fast,
      thenHoldForDuration: 0)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 10), "Salah is still running.")
    XCUIDevice.shared.press(.home)
  }
}
