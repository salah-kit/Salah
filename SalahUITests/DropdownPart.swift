import CoreGraphics

/// A part of the menu-bar dropdown whose contrast a picture of it shows: a text, which needs
/// 4.5:1, or a mark, which needs 3:1.
struct DropdownPart {
  /// What the accessibility tree says of a text or a button.
  struct Element {
    let id: String
    let text: String
    let frame: CGRect
    var isButton = false
    var isEnabled = true
  }

  /// What the part is, the same for each prayer.
  let kind: String
  let name: String
  let frame: CGRect
  let isText: Bool

  /// The parts of a dropdown that reads from left to right: each text, each bell, Quit, and
  /// the prayers' glyphs. The glyphs and Sunrise's bell have no element of their own and are
  /// found beside the texts.
  ///
  /// Left out are:
  /// - the symbols in the header, in the hero's footer and in the buttons with words, which are
  ///   drawn in the color of the words beside them;
  /// - the day's timeline, which shows nothing that the rows don't say;
  /// - the prayers' bells in Silent Mode, which are no controls then, and dim.
  static func all(in elements: [Element]) -> [DropdownPart] {
    var parts: [DropdownPart] = []
    for element in elements {
      let (id, text, frame) = (element.id, element.text, element.frame)
      func add(_ kind: String, _ part: CGRect, isText: Bool = true) {
        let name = element.isButton ? text : id.isEmpty || id == kind ? kind : "\(id), \(kind)"
        parts.append(DropdownPart(kind: kind, name: name, frame: part, isText: isText))
      }
      if id == "menu.quit" {
        add("Quit", frame, isText: false)
      } else if element.isButton, text.contains("Alert for") {
        if element.isEnabled { add("bell", frame, isText: false) }
      } else if element.isButton {
        // Without the capsule around the words.
        add(text, frame.insetBy(dx: 9, dy: 5))
      } else if id == "menu.header" {
        // One element: two lines of dates and, at the end, the place or the Sounds off chip.
        add("Hijri date", CGRect(x: frame.minX, y: frame.minY, width: 80, height: 16))
        add("Gregorian date", CGRect(x: frame.minX, y: frame.maxY - 14, width: 80, height: 14))
        if text.contains("Sounds off") {
          add("Sounds off", CGRect(x: frame.maxX - 50, y: frame.minY + 6, width: 40, height: 18))
        } else {
          add("place", CGRect(x: frame.maxX - 30, y: frame.minY + 2, width: 30, height: 14))
        }
      } else if id.hasPrefix("menu.row."), let part = id.split(separator: ".").last {
        // The Now badge can cover the end of the current row's name and detail.
        let isCovered = id.contains(".current.") && part != "time"
        add(
          "row's \(part)", isCovered ? frame.divided(atDistance: 20, from: .minXEdge).slice : frame)
        if part == "name" {
          // 18 points square, 8 before the name.
          let glyph = CGRect(x: frame.minX - 26, y: frame.midY - 9, width: 18, height: 18)
          add("row's glyph", glyph, isText: false)
        } else if part == "time", id.contains(".sunrise.") {
          // 15 points square, 8 after the time.
          let bell = CGRect(x: frame.maxX + 8, y: frame.midY - 7.5, width: 15, height: 15)
          add("Sunrise's bell", bell, isText: false)
        }
      } else {
        add(id.isEmpty ? text : id, frame)
      }
    }
    if let name = elements.first(where: { $0.id == "menu.hero.name" })?.frame,
      let time = elements.first(where: { $0.id == "menu.hero.time" })?.frame
    {
      // 24 points square, above the name and the time, at their end.
      let glyph = CGRect(x: time.maxX - 24, y: name.minY - 26, width: 24, height: 24)
      parts.append(
        DropdownPart(kind: "hero's glyph", name: "hero's glyph", frame: glyph, isText: false))
    }
    return parts
  }

  /// The kinds of part that `parts` has fewer of than a dropdown shows with `title` above the
  /// next prayer: a renamed identifier must not leave one out.
  static func missing(from parts: [DropdownPart], title: String, isSilent: Bool) -> [String] {
    // After the day's last prayer, tomorrow's Fajr has a row of its own.
    let rows = title == "Tomorrow" ? 7 : 6
    var expected = [
      "Hijri date": 1, "Gregorian date": 1, isSilent ? "Sounds off" : "place": 1,
      // The prayer that began is also marked in its row, and tomorrow's Fajr above its own.
      title: title == "Next prayer" ? 1 : 2,
      "menu.hero.name": 1, "menu.hero.duration": 1, "menu.hero.time": 1, "hero's glyph": 1,
      "row's name": rows, "row's time": rows, "row's glyph": rows, "row's detail": 1,
      "Sunrise's bell": 1,
      "Mute sounds": 1, "Open Salah": 1, "Quit": 1,
    ]
    // Sunrise has none.
    if !isSilent { expected["bell"] = rows - 1 }
    return expected.filter { kind, count in parts.count { $0.kind == kind } < count }
      .map { "\($0.key): \($0.value)" }.sorted()
  }
}
