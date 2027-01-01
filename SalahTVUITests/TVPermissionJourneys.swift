import CoreLocation
import XCTest

/// Setup with the real location alert, answered with the remote or closed without an answer.
/// Each journey resets Salah's location permission first, so the alert is fresh. The one that
/// allows it simulates a location of its own. Finding a city needs the network for Apple Maps.
nonisolated final class TVPermissionJourneys: XCTestCase {
  override func setUpWithError() throws { continueAfterFailure = false }

  /// Allow Once is enough: an Apple TV doesn't move, and Salah asks for one fix.
  @MainActor
  func testAllowingLocationOnceSetsUpTheCity() {
    let journey = launchSetup()
    let app = journey.app
    let use = require("onboarding.useLocation", in: app)
    XCTAssertTrue(waitUntil { self.hasFocus(use, in: app) }, "Use Location doesn't have focus")
    capture("onboarding", in: app)
    remote.press(.select)
    // XCTest clears the simulated location at the end of a UI test run, even one that simctl
    // set. So this journey is given one here.
    XCUIDevice.shared.location = XCUILocation(
      location: CLLocation(latitude: 21.4225, longitude: 39.8262))
    answer(TVLocationAlert.allowOnce, named: "Allow-Once")
    let source = require("today.source", in: app, timeout: 60)
    XCTAssertTrue(cityMatches("Makkah", label: source.label), source.label)
    capture("today-after-location", in: app)

    journey.relaunch()
    XCTAssertTrue(cityMatches("Makkah", label: require("today.source", in: app).label))
    XCTAssertFalse(element("onboarding.useLocation", in: app).exists)
  }

  /// Don't Allow says so and leaves choosing a city, which needs no permission.
  @MainActor
  func testDenyingLocationLeavesChoosingACity() {
    let journey = launchSetup()
    let app = journey.app
    let use = require("onboarding.useLocation", in: app)
    XCTAssertTrue(waitUntil { self.hasFocus(use, in: app) }, "Use Location doesn't have focus")
    remote.press(.select)
    answer(TVLocationAlert.dontAllow, named: "Dont-Allow")
    let error = require("onboarding.error", in: app)
    XCTAssertTrue(error.label.hasPrefix("Location access is off for Salah."), error.label)
    capture("onboarding-denied", in: app)
    // Focus comes back to Use Location once the alert closes.
    XCTAssertTrue(
      waitUntil { self.hasFocus(use, in: app) }, "Use Location didn't get focus back")
    moveFocus(.right, to: element("onboarding.chooseCity", in: app), in: app, maximumPresses: 2)
    remote.press(.select)
    chooseCity("Makkah", in: app)
    let source = require("today.source", in: app, timeout: 30)
    XCTAssertTrue(cityMatches("Makkah", label: source.label), source.label)

    journey.relaunch()
    XCTAssertTrue(cityMatches("Makkah", label: require("today.source", in: app).label))
  }

  /// On tvOS 27 pressing Back leaves the alert open. The TV button closes it without an answer,
  /// with Salah still in front, and so does holding Back. Setup is then as it was: nothing keeps
  /// spinning, Salah can ask again, and a city can be chosen.
  @MainActor
  func testLeavingTheAlertWithoutAnAnswerKeepsSetupReady() {
    let app = launchSetup().app
    let use = require("onboarding.useLocation", in: app)
    XCTAssertTrue(waitUntil { self.hasFocus(use, in: app) }, "Use Location doesn't have focus")
    for holdingBack in [false, true] {
      remote.press(.select)
      let alert = requireAlert(named: holdingBack ? "Holding-Back" : "TV-Button")
      remote.press(.menu)
      settle()
      XCTAssertTrue(alert.exists, "Pressing Back closed the alert.")
      if holdingBack { remote.press(.menu, forDuration: 2) } else { remote.press(.home) }
      XCTAssertTrue(waitUntil { !alert.exists }, alert.debugDescription)
      settle()
      XCTAssertFalse(
        app.activityIndicators.firstMatch.exists,
        "Setup still looks for a city.\n\(app.debugDescription)")
      XCTAssertTrue(
        waitUntil { self.hasFocus(use, in: app) },
        "Use Location can't be chosen.\n\(app.debugDescription)")
      XCTAssertFalse(element("onboarding.error", in: app).exists, app.debugDescription)
    }
    capture("onboarding-unanswered", in: app)
    moveFocus(.right, to: element("onboarding.chooseCity", in: app), in: app, maximumPresses: 2)
    remote.press(.select)
    XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
  }

  /// Setup with no city and Salah's location permission not yet asked.
  @MainActor
  private func launchSetup() -> TVJourneyApp {
    var journey = TVJourneyApp()
    journey.fixture = nil
    journey.skipOnboarding = false
    journey.app.resetAuthorizationStatus(for: .location)
    addTeardownBlock { @MainActor in TVLocationAlert.dismissLeftover() }
    journey.launch()
    return journey
  }

  /// The system's location alert, once it takes the remote's presses.
  @MainActor
  private func requireAlert(
    named name: String, file: StaticString = #filePath, line: UInt = #line
  ) -> XCUIElement {
    let alert = TVLocationAlert.alert
    XCTAssertTrue(
      alert.waitForExistence(timeout: 60), "Expected the location alert.", file: file, line: line)
    settle()
    captureScreen("System-Location-\(name)")
    return alert
  }

  /// Answers the system's location alert with the remote.
  @MainActor
  private func answer(
    _ button: NSPredicate, named name: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    let alert = requireAlert(named: name, file: file, line: line)
    XCTAssertTrue(TVLocationAlert.choose(button), alert.debugDescription, file: file, line: line)
  }
}
