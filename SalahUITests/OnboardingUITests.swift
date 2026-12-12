import AppKit
import XCTest

/// The first launch's welcome in the real app: its own window, a page at a time, and
/// Salah's window when it ends, on Today or on the Location pane.
final class OnboardingUITests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  /// Current location goes directly to macOS. There is no custom location prompt.
  @MainActor
  func testTheWelcomeWalksThroughItsPagesAndOpensSalah() {
    let app = launchWelcome(withoutPrompts: true)
    let welcome = app.windows["Welcome to Salah"]
    welcome.radioButtons["Current location"].click()
    welcome.buttons["Continue"].click()
    XCTAssertTrue(text("Hear the adhan at each prayer", in: welcome).waitForExistence(timeout: 5))
    XCTAssertEqual(welcome.radioButtons.count, 0)
    XCTAssertFalse(welcome.buttons["Not Now"].exists)
    welcome.buttons["Continue"].click()
    assertFinished(app, on: "Today")
  }

  @MainActor
  func testManualCityAndNotNowSkipBothPrompts() {
    let app = launchWelcome(withoutPrompts: true)
    let welcome = app.windows["Welcome to Salah"]
    XCTAssertEqual(welcome.radioButtons["Choose a City…"].value as? NSNumber, 1)
    welcome.radioButtons["Not Now"].click()
    welcome.buttons["Continue"].click()
    assertFinished(app, on: "Location")
  }

  @MainActor
  func testAnsweringTheNotificationRequestFinishesSetup() {
    let app = launchWelcome(withoutPrompts: false)
    let welcome = app.windows["Welcome to Salah"]
    XCTAssertEqual(welcome.radioButtons["Choose a City…"].value as? NSNumber, 1)
    welcome.buttons["Continue"].click()
    XCTAssertTrue(text("Hear the adhan at each prayer", in: welcome).waitForExistence(timeout: 5))
    welcome.buttons["Continue"].click()
    assertFinished(app, on: "Location")
  }

  @MainActor
  private func launchWelcome(withoutPrompts: Bool) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = SalahUITests.quietLaunch + ["-salah.debug.showsOnboarding", "YES"]
    if withoutPrompts {
      app.launchArguments += ["-salah.debug.withoutSystemPrompts", "YES"]
    } else if ProcessInfo.processInfo.environment["SALAH_TEST_SYSTEM_NOTIFICATION_REPLY"] == "1" {
      app.launchArguments += ["-salah.debug.systemOnboardingNotifications", "YES"]
    }
    app.launch()
    addTeardownBlock { @MainActor in app.terminate() }

    let welcome = app.windows["Welcome to Salah"]
    XCTAssertTrue(welcome.waitForExistence(timeout: 30), app.debugDescription)
    XCTAssertFalse(app.salahWindow.exists, "Salah's window waits for the welcome")
    XCTAssertTrue(text("Prayer times, calm and on time", in: welcome).exists)
    return app
  }

  @MainActor
  private func assertFinished(_ app: XCUIApplication, on pane: String) {
    let window = app.salahWindow
    XCTAssertTrue(window.waitForExistence(timeout: 10), app.debugDescription)
    XCTAssertEqual(window.title, pane)
    XCTAssertFalse(app.windows["Welcome to Salah"].exists)
  }

  /// A text of the welcome by its words, a page's title (a heading) included.
  @MainActor
  private func text(_ value: String, in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)
      .matching(NSPredicate(format: "value == %@ OR label == %@", value, value)).firstMatch
  }
}
