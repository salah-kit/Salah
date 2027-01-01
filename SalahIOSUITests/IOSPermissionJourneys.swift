import CoreLocation
import XCTest

/// Run each permission journey on a fresh app installation. iOS provides no XCTest
/// reset for notification authorization; resetting preferences does not reset consent.
nonisolated final class IOSPermissionJourneys: XCTestCase {
  /// The app's bundle identifier, under which the Settings app lists it. The build writes it
  /// into this test bundle's Info.plist (`APP_BUNDLE_IDENTIFIER`).
  private static let appBundleIdentifier =
    Bundle(for: IOSPermissionJourneys.self).object(forInfoDictionaryKey: "AppBundleIdentifier")
    as? String ?? "com.omarkhaled.salah"

  override func setUpWithError() throws { continueAfterFailure = false }

  @MainActor
  func testNotificationDeniedKeepsManualCityAndCompletesSetup() {
    let journey = IOSJourneyApp(fixture: false, skipOnboarding: false)
    journey.app.resetAuthorizationStatus(for: .location)
    journey.launch()
    let app = journey.app
    defer { app.terminate() }

    require("onboarding.continue", in: app)
    let window = app.windows.firstMatch.frame
    if window.width < 500 && window.height > window.width {
      let setup = require("onboarding", in: app).frame
      XCTAssertEqual(setup.minY, window.minY, accuracy: 1)
      XCTAssertEqual(setup.height, window.height, accuracy: 1)
    }
    capture("iPhone-English-Onboarding-Welcome", in: app)
    tap("onboarding.continue", in: app)
    XCTAssertEqual(require("onboarding.privacyPolicy", in: app).label, "Privacy Policy")
    tap("onboarding.location.allow", in: app)
    answerPermission(allow: false, resource: .location)
    selectCity("Makkah, Saudi Arabia", matching: "Makkah", in: app)
    tap("onboarding.notification.allow", in: app)
    answerPermission(allow: false, resource: .notification)
    require("onboarding.notification.continueWithout", in: app)
    capture("iPhone-English-Onboarding-Notifications-Denied", in: app)
    tap("onboarding.notification.continueWithout", in: app)
    tap("onboarding.reminders.continue", in: app)
    tap("onboarding.calculation.continue", in: app)
    finishSetup(in: app, relaunch: journey.relaunch)
    XCTAssertTrue(cityMatches("Makkah", label: require("today.location", in: app).label))
    require("today.nextPrayer", in: app)

    journey.relaunch()
    XCTAssertFalse(element("onboarding.continue", in: app).exists)
    XCTAssertTrue(cityMatches("Makkah", label: require("today.location", in: app).label))
    require("today.nextPrayer", in: app)
  }

  @MainActor
  func testLocationAndNotificationsAllowCompleteSetup() {
    let journey = IOSJourneyApp(fixture: false, skipOnboarding: false)
    journey.app.resetAuthorizationStatus(for: .location)
    journey.launch()
    let app = journey.app
    defer { app.terminate() }

    require("onboarding.continue", in: app)
    capture("iPhone-English-Onboarding-Welcome", in: app)
    tap("onboarding.continue", in: app)
    capture("iPhone-English-Onboarding-Location", in: app)
    tap("onboarding.location.allow", in: app)
    answerPermission(allow: true, resource: .location)
    waitForCurrentCity(in: app)
    capture("iPhone-English-Onboarding-Notifications", in: app)
    tap("onboarding.notification.allow", in: app)
    answerPermission(allow: true, resource: .notification)
    require("onboarding.reminders.continue", in: app)
    XCTAssertFalse(element("onboarding.notification.continueWithout", in: app).exists)
    tap("onboarding.reminders.continue", in: app)
    capture("iPhone-English-Onboarding-Calculation", in: app)
    tap("onboarding.calculation.continue", in: app)
    capture("iPhone-English-Onboarding-Ready", in: app)
    finishSetup(in: app, relaunch: journey.relaunch)
    XCTAssertFalse(require("today.location", in: app).label.isEmpty)
    require("today.nextPrayer", in: app)
    capture("iPhone-English-Onboarding-Complete", in: app)

    tap("tab.settings", in: app)
    tap("settings.alerts", in: app)
    assertNativeAlertsAreScheduled(in: app)

    journey.relaunch()
    XCTAssertFalse(element("onboarding.continue", in: app).exists)
    require("today.nextPrayer", in: app)
  }

  /// A settings grant does not change any saved preference. Scheduling therefore
  /// has to react to the real authorization transition itself, in this process.
  @MainActor
  func testSettingsPermissionGrantSchedulesSavedAlertsImmediately() {
    let journey = IOSJourneyApp()
    journey.launch()
    let app = journey.app
    defer { app.terminate() }

    require("today.nextPrayer", in: app)
    tap("tab.settings", in: app)
    tap("settings.alerts", in: app)
    require("alerts.permission", in: app)
    XCTAssertFalse(element("alerts.scheduledCount", in: app).exists)
    tap("alerts.permission", in: app)
    answerPermission(allow: true, resource: .notification)
    assertNativeAlertsAreScheduled(in: app)
    XCTAssertFalse(element("alerts.permission", in: app).exists)
    capture("iPhone-English-Notifications-Scheduled-After-Settings-Grant", in: app)
  }

  /// At the largest text sizes each step's page scrolls, and its button stays on screen
  /// without scrolling to it.
  @MainActor
  func testOnboardingButtonsStayOnScreenAtLargeTextSizes() {
    let journey = IOSJourneyApp(
      fixture: false, skipOnboarding: false,
      extraArguments: [
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL",
      ])
    journey.launch()
    let app = journey.app
    defer { app.terminate() }
    func assertOnScreen(_ identifier: String, line: UInt = #line) {
      let button = require(identifier, in: app, line: line)
      let window = app.windows.firstMatch.frame
      XCTAssertTrue(
        button.isHittable && window.contains(button.frame),
        "\(identifier) is off screen: \(button.frame) in \(window)", line: line)
    }

    assertOnScreen("onboarding.continue")
    tap("onboarding.continue", in: app)
    assertOnScreen("onboarding.location.allow")
    tap("onboarding.location.chooseCity", in: app)
    selectCity("Makkah, Saudi Arabia", matching: "Makkah", in: app)
    assertOnScreen("onboarding.notification.allow")
    tap("onboarding.notification.silent", in: app)
    assertOnScreen("onboarding.notification.continue")
    tap("onboarding.notification.continue", in: app)
    assertOnScreen("onboarding.reminders.continue")
    capture("iPhone-English-Onboarding-Reminders-Large-Text", in: app)
    tap("onboarding.reminders.continue", in: app)
    assertOnScreen("onboarding.calculation.continue")
    capture("iPhone-English-Onboarding-Calculation-Large-Text", in: app)
    tap("onboarding.calculation.continue", in: app)
    assertOnScreen("onboarding.ready.start")
  }

  /// Setup pushes each step, so Back returns to the one before with its choice kept. Silent
  /// asks for nothing; the first alert turned on afterwards brings the system's question.
  @MainActor
  func testSilentSetupGoesBackAndAsksWhenAnAlertIsTurnedOn() {
    let journey = IOSJourneyApp(fixture: false, skipOnboarding: false)
    journey.launch()
    let app = journey.app
    defer { app.terminate() }
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    XCTAssertEqual(require("onboarding.progress", in: app).label, "Step 1 of 6")
    tap("onboarding.continue", in: app)
    XCTAssertEqual(require("onboarding.progress", in: app).label, "Step 2 of 6")
    back(in: app)
    require("onboarding.continue", in: app)
    tap("onboarding.continue", in: app)
    tap("onboarding.location.chooseCity", in: app)
    selectCity("Makkah, Saudi Arabia", matching: "Makkah", in: app)

    XCTAssertEqual(require("onboarding.progress", in: app).label, "Step 3 of 6")
    // Back to Location keeps the city, and goes on with it.
    back(in: app)
    require("onboarding.location.chooseCity", in: app)
    tap("onboarding.location.continue", in: app)
    XCTAssertTrue(
      require("onboarding.notification.notification", in: app).isSelected,
      "Notification is chosen until the person picks another")
    require("onboarding.notification.allow", in: app)
    capture("iPhone-English-Onboarding-Alert-Modes", in: app)
    tap("onboarding.notification.silent", in: app)
    XCTAssertFalse(element("onboarding.notification.allow", in: app).exists)
    tap("onboarding.notification.continue", in: app)

    XCTAssertEqual(require("onboarding.progress", in: app).label, "Step 4 of 6")
    require("onboarding.reminders.kinds", in: app)
    XCTAssertFalse(springboard.alerts.firstMatch.exists, "Silent asks for no permission")
    capture("iPhone-English-Onboarding-Reminders", in: app)
    back(in: app)
    XCTAssertTrue(
      require("onboarding.notification.silent", in: app).isSelected, "Back keeps the choice")
    tap("onboarding.notification.continue", in: app)
    tap("onboarding.reminders.continue", in: app)

    XCTAssertEqual(require("onboarding.progress", in: app).label, "Step 5 of 6")
    tap("onboarding.calculation.all", in: app)
    // iPhone Duo puts Done at the sheet's side, outside its navigation bar. Tap it directly: a
    // list-reveal swipe can dismiss the sheet.
    let done = element("onboarding.calculation.done", in: app)
    XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 10))
    capture("iPhone-English-Onboarding-All-Methods", in: app)
    done.tap()
    XCTAssertTrue(done.waitForNonExistence(timeout: 10), "Done dismisses the calculation sheet")
    tap("onboarding.calculation.continue", in: app)
    XCTAssertEqual(require("onboarding.progress", in: app).label, "Step 6 of 6")
    finishSetup(in: app, relaunch: journey.relaunch)

    require("today.nextPrayer", in: app)
    XCTAssertFalse(element("onboarding", in: app).exists, "Setup leaves the screen with Start")
    let alert = app.buttons["Alert for Asr"].firstMatch
    reveal(alert, in: app)
    XCTAssertEqual(alert.value as? String, "Alert off", "Silent turned every alert off")
    alert.tap()
    answerPermission(allow: true, resource: .notification)
    XCTAssertTrue(waitUntil { (alert.value as? String) == "Alert on" })
  }

  @MainActor
  func testDeniedNotificationsRecoverFromSystemSettings() {
    let journey = IOSJourneyApp(fixture: false, skipOnboarding: false)
    journey.launch()
    let app = journey.app
    let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
    defer {
      app.terminate()
      settings.terminate()
    }

    tap("onboarding.continue", in: app)
    tap("onboarding.location.chooseCity", in: app)
    selectCity("Makkah, Saudi Arabia", matching: "Makkah", in: app)
    tap("onboarding.notification.allow", in: app)
    answerPermission(allow: false, resource: .notification)
    require("onboarding.notification.openSettings", in: app)
    tap("onboarding.notification.openSettings", in: app)
    XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 15))

    let allow = settings.switches.matching(
      NSPredicate(
        format: "identifier == %@ OR label == %@", "ALLOW_NOTIFICATIONS_ID", "Allow Notifications")
    ).firstMatch
    if !allow.exists && !allow.waitForExistence(timeout: 4) {
      // iOS 27 Simulator can leave a public Settings URL pending at its root.
      // Follow the measured Settings → Apps → exact Salah bundle route; this
      // journey proves real authorization and reconciliation on returning.
      let appSettings = settings.navigationBars["Salah"].firstMatch
      if !appSettings.exists {
        let appsPage = settings.navigationBars["Apps"].firstMatch
        // Settings can restore the filtered Apps list with its search field in place of the title.
        let search = settings.searchFields["Search Apps"].firstMatch
        if !appsPage.exists && !search.exists {
          let root = settings.navigationBars["Settings"].firstMatch
          XCTAssertTrue(
            root.exists || root.waitForExistence(timeout: 10),
            "Expected the Settings root or its retained Apps list.\n\(settings.debugDescription)")
          captureSystem("System-Settings-Root-Pending-Destination")
          tap("com.apple.settings.apps", in: settings)
          tapAgain(element("com.apple.settings.apps", in: settings)) {
            appsPage.exists || search.exists
          }
        }
        XCTAssertTrue(
          waitUntil(timeout: 10) { appsPage.exists || search.exists },
          "The measured fallback must reach the Apps list.\n\(settings.debugDescription)")
        // The floating search field can cover the app row while XCTest still reports
        // that row as hittable. Filtering keeps the exact bundle row clear of it.
        let searchButton = settings.buttons["Search"].firstMatch
        XCTAssertTrue(
          waitUntil(timeout: 10) { search.exists || searchButton.exists }, settings.debugDescription
        )
        // The Duo side bar exposes a button before it presents the search field.
        if !search.exists {
          searchButton.tap()
          tapAgain(searchButton) { search.exists }
        }
        XCTAssertTrue(
          search.exists || search.waitForExistence(timeout: 10), settings.debugDescription)
        search.tap()
        let typing = settings.searchFields.matching(NSPredicate(format: "hasKeyboardFocus == true"))
          .firstMatch
        tapAgain(search) { typing.exists }
        let clearSearch = search.buttons["Clear text"].firstMatch
        if clearSearch.exists {
          clearSearch.tap()
          tapAgain(clearSearch) { !clearSearch.exists }
        }
        search.typeText("Salah")
        captureSystem("System-Settings-Apps-Search-For-Salah")
        tap(Self.appBundleIdentifier, in: settings)
        tapAgain(element(Self.appBundleIdentifier, in: settings)) { appSettings.exists }
      }
      XCTAssertTrue(
        appSettings.exists || appSettings.waitForExistence(timeout: 10),
        "The selected app settings must belong to Salah.\n\(settings.debugDescription)"
      )
      captureSystem("System-Settings-Salah-App-Selected")
      let identifiedNotifications = settings.buttons["NOTIFICATIONS"].firstMatch
      let notificationsButton =
        identifiedNotifications.exists
        ? identifiedNotifications : settings.buttons["Notifications"].firstMatch
      let notifications =
        notificationsButton.exists
        ? notificationsButton
        : settings.cells.containing(.staticText, identifier: "Notifications").firstMatch
      XCTAssertTrue(
        notifications.exists || notifications.waitForExistence(timeout: 10),
        settings.debugDescription)
      notifications.tap()
      tapAgain(notifications) { allow.exists }
    }
    XCTAssertTrue(allow.exists || allow.waitForExistence(timeout: 10), settings.debugDescription)
    if (allow.value as? String) != "1" {
      let thumb = allow.switches.firstMatch
      let control = thumb.exists ? thumb : allow
      control.tap()
      tapAgain(control) { (allow.value as? String) == "1" }
    }
    XCTAssertTrue(waitUntil { (allow.value as? String) == "1" })
    captureSystem("System-Settings-Notifications-Enabled-After-Denial")

    app.activate()
    require("onboarding.reminders.continue", in: app)
    XCTAssertFalse(element("onboarding.notification.continueWithout", in: app).exists)
    tap("onboarding.reminders.continue", in: app)
    capture("iPhone-English-Onboarding-Recovered-From-System-Settings", in: app)
    tap("onboarding.calculation.continue", in: app)
    let sheet = element("onboarding.formSheet", in: app)
    let setup = sheet.exists ? sheet : require("onboarding", in: app)
    finishSetup(in: app, relaunch: journey.relaunch)
    XCTAssertTrue(setup.waitForNonExistence(timeout: 10))
    XCTAssertTrue(cityMatches("Makkah", label: require("today.location", in: app).label))
    require("today.nextPrayer", in: app)
    XCTAssertTrue(require("tab.times", in: app).isHittable)
  }

  @MainActor
  private func assertNativeAlertsAreScheduled(in app: XCUIApplication) {
    let count = element("alerts.scheduledCount", in: app)
    reveal(count, in: app)
    XCTAssertTrue(
      count.waitForExistence(timeout: 30),
      "The native scheduling read-back must finish after authorization")
    XCTAssertTrue(
      waitUntil(timeout: 30) { (Int(count.value as? String ?? "") ?? 0) > 0 },
      "Saved alerts must be confirmed in UNUserNotificationCenter without relaunching the app")
  }

  /// Setup leaves Location once Core Location has given a position and Apple's servers its city.
  /// When either gives nothing, setup stays there and says so, and then so does this failure.
  @MainActor
  private func waitForCurrentCity(in app: XCUIApplication) {
    let next = element("onboarding.notification.allow", in: app)
    let status = element("onboarding.location.status", in: app)
    XCTAssertTrue(
      next.exists || next.waitForExistence(timeout: 60),
      "Setup found no current city. The page says: "
        + "\(status.exists ? status.label : "nothing")\n\(app.debugDescription)")
  }

  /// Taps `target` again, twice at most, while nothing has come of the tap before.
  ///
  /// Settings drops a touch while a page is still sliding in, and XCTest can call it idle by
  /// then. Only for Settings and the system's alerts: in Salah, a tap without effect is a failure.
  @MainActor
  private func tapAgain(
    _ target: XCUIElement, until condition: @escaping @MainActor () -> Bool
  ) {
    for _ in 0..<2 where !waitUntil(timeout: 10, condition) && target.exists { target.tap() }
  }

  private enum Resource { case location, notification }

  @MainActor
  private func answerPermission(allow: Bool, resource: Resource) {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let alert = springboard.alerts.firstMatch
    XCTAssertTrue(
      alert.waitForExistence(timeout: 15),
      "Expected a real \(resource) permission alert. Run this journey after a fresh installation.")
    captureSystem("System-\(resource)-\(allow ? "Allow" : "Deny")")
    let button: XCUIElement
    if !allow {
      button =
        alert.buttons.matching(
          NSPredicate(format: "label BEGINSWITH[c] %@ AND label CONTAINS[c] %@", "Don", "Allow")
        ).firstMatch
    } else if resource == .location {
      // XCTest clears the simulated location at the end of every test run, even one that simctl
      // set. So a journey that allows the location is given one here.
      XCUIDevice.shared.location = XCUILocation(
        location: CLLocation(latitude: 21.4225, longitude: 39.8262))
      button =
        alert.buttons.matching(
          NSPredicate(format: "label CONTAINS[c] %@", "While Using")
        ).firstMatch
    } else {
      button = alert.buttons["Allow"].firstMatch
    }
    XCTAssertTrue(button.exists, alert.debugDescription)
    button.tap()
    tapAgain(button) { !alert.exists }
    XCTAssertTrue(waitUntil { !alert.exists }, "The system permission alert must close")
  }
}
