import AppKit
import XCTest

/// Changes to the open Mac window’s appearance and reading direction.
final class AppearanceUITests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  @MainActor
  func testSwitchingLanguageAndResizingKeepsBothColumnsInTheWindow() {
    let app = XCUIApplication()
    app.launchArguments =
      SalahUITests.quietLaunch + [
        "-AppleTextDirection", "NO",
        "-salah.debug.withoutSystemPrompts", "YES", "-salah.debug.windowSize", "1000x620",
      ]
    app.launch()
    addTeardownBlock { @MainActor in app.terminate() }
    app.activate()
    app.typeKey(",", modifierFlags: .command)
    let window = app.salahWindow
    XCTAssertTrue(window.waitForExistence(timeout: 20))
    let picker = window.popUpButtons.firstMatch
    let sidebar = window.outlines.firstMatch
    let paneTitle = window.descendants(matching: .any)["window.paneTitle"]
    let closeButton = window.buttons[XCUIIdentifierCloseWindow]
    let form = window.scrollViews.containing(.popUpButton, identifier: nil).firstMatch

    func checkLayout(rightToLeft: Bool) {
      let bounds = window.frame
      let column = sidebar.frame
      let detail = form.frame
      let control = picker.frame
      XCTAssertTrue(paneTitle.waitForExistence(timeout: 5))
      XCTAssertEqual(window.title, rightToLeft ? "عام" : "General")
      let title = paneTitle.frame
      let titleInset = rightToLeft ? detail.maxX - title.maxX : title.minX - detail.minX
      XCTAssertGreaterThan(title.width, 0)
      XCTAssertTrue((0...32).contains(titleInset), "Title \(title), detail \(detail)")
      XCTAssertEqual(title.midY, closeButton.frame.midY, accuracy: 4, "Title in toolbar")
      XCTAssertGreaterThan(column.width, 0)
      XCTAssertEqual(
        rightToLeft ? column.maxX : column.minX, rightToLeft ? bounds.maxX : bounds.minX,
        accuracy: 20, "Sidebar \(column), window \(bounds)")
      XCTAssertEqual(
        rightToLeft ? detail.minX : detail.maxX, rightToLeft ? bounds.minX : bounds.maxX,
        accuracy: 20, "The form fills the opposite edge of the window")
      XCTAssertEqual(
        rightToLeft ? detail.maxX : detail.minX, rightToLeft ? column.minX : column.maxX,
        accuracy: 20, "The form meets the sidebar")
      XCTAssertTrue(
        detail.contains(control) && !column.intersects(control) && picker.isHittable,
        "Language control \(control), sidebar \(column), window \(bounds)")
    }

    func selectLanguage(_ name: String) {
      picker.click()
      let choice = app.menuItems[name]
      XCTAssertTrue(choice.waitForExistence(timeout: 5))
      choice.click()
    }

    func resize(by delta: CGFloat) {
      let width = window.frame.width
      let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
        .withOffset(CGVector(dx: -1, dy: 0))
      edge.click(forDuration: 0.2, thenDragTo: edge.withOffset(CGVector(dx: delta, dy: 0)))
      XCTAssertGreaterThan(abs(window.frame.width - width), 40, "The window must actually resize")
    }

    checkLayout(rightToLeft: false)
    selectLanguage("العربية")
    checkLayout(rightToLeft: true)
    resize(by: -150)
    checkLayout(rightToLeft: true)
    selectLanguage("English")
    resize(by: 150)
    checkLayout(rightToLeft: false)
  }

  @MainActor
  func testTheWindowFollowsTheSettingAndBackToTheSystem() throws {
    let app = XCUIApplication()
    app.launchArguments =
      SalahUITests.quietLaunch + ["-salah.appearance", "light", "-salah.debug.pane", "appearance"]
    app.launch()
    addTeardownBlock { @MainActor in app.terminate() }
    let window = app.salahWindow
    XCTAssertTrue(window.waitForExistence(timeout: 30), app.debugDescription)
    XCTAssertEqual(isLight(window), true, "Light")

    choose("Dark", in: app)
    XCTAssertTrue(wait { self.isLight(window) == false }, "Dark")

    choose("System", in: app)
    let systemIsLight =
      NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
    XCTAssertTrue(wait { self.isLight(window) == systemIsLight }, "System")

    choose("Light", in: app)
    XCTAssertTrue(wait { self.isLight(window) == true }, "Light again")
  }

  /// Picks an Appearance in the pane's pop-up.
  @MainActor
  private func choose(_ title: String, in app: XCUIApplication) {
    let popUp = app.popUpButtons["appearance.mode"]
    XCTAssertTrue(popUp.waitForExistence(timeout: 10), app.debugDescription)
    popUp.click()
    let item = app.menuItems[title]
    XCTAssertTrue(item.waitForExistence(timeout: 10), app.debugDescription)
    item.click()
  }

  /// Whether the window's background, near its bottom trailing corner, is light.
  @MainActor
  private func isLight(_ window: XCUIElement) -> Bool? {
    let image = window.screenshot().image
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      return nil
    }
    let bitmap = NSBitmapImageRep(cgImage: cgImage)
    let x = bitmap.pixelsWide - bitmap.pixelsWide / 20
    let y = bitmap.pixelsHigh - bitmap.pixelsHigh / 20
    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return nil }
    return color.redComponent + color.greenComponent + color.blueComponent > 1.5
  }

  @MainActor
  private func wait(_ condition: @escaping @MainActor () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      if condition() { return true }
      RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    }
    return condition()
  }
}
