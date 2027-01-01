import XCTest

/// The iPhone and the Apple TV journeys share it.
extension XCTestCase {
  /// Fails for each element whose name or value leaves the minus of a number to VoiceOver's
  /// voice, which doesn't say it. Salah says it as a word (`SalahText.spokenMinus`).
  ///
  /// It reads everything on screen, so it holds for a number that's added later. A list's rows
  /// are on screen only where the list is scrolled to.
  @MainActor
  func assertEveryMinusIsAWord(
    in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let sign = /(^|[^\p{L}\p{N}])(−|-[\u{200E}\u{200F}\u{61C}]*\p{N})/
    var unread: [any XCUIElementSnapshot] = [try app.snapshot()]
    while let element = unread.popLast() {
      unread += element.children
      for text in [element.label, element.value as? String ?? ""] where text.contains(sign) {
        XCTFail("The minus of “\(text)” is left to the voice", file: file, line: line)
      }
    }
  }
}
