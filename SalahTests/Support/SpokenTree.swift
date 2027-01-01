import AppKit
import SwiftUI

/// What one element of a screen gives VoiceOver to say.
struct SpokenElement {
  /// Its role; empty from an element that doesn't tell.
  var role: String
  var subrole: String?
  var identifier: String
  /// Its label or title, or the text that names it, such as the title of a form's row.
  var name: String
  /// Its value as VoiceOver says it: the value's description, where it has one.
  var value: String
  /// Its help tag, which VoiceOver adds after a moment.
  var help = ""
  var isSelected = false
  /// Whether other elements are in it.
  var holdsOthers = false

  /// What the element says, without the marks that set a text's direction.
  var text: String {
    [name, value].filter { !$0.isEmpty }.joined(separator: ", ")
  }

  /// Everything VoiceOver can say for it: a help tag that only repeats the name isn't said.
  var everything: String { help.isEmpty || help == name ? text : "\(text), \(help)" }
}

extension SpokenElement: CustomStringConvertible {
  var description: String {
    let kind = [role.isEmpty ? "no role" : role, subrole].compactMap { $0 }
      .joined(separator: "/")
    return "\(kind)\(identifier.isEmpty ? "" : " (\(identifier))") “\(everything)”"
  }
}

/// The accessibility tree of a view, read in a window that's never shown: what VoiceOver
/// finds there, in the order it moves through it. VoiceOver needn't run, and nothing is
/// spoken.
enum SpokenTree {
  /// The elements of `view` in `locale` that VoiceOver stops at, each group before what's in
  /// it, laid out in the locale's `direction` unless a test wants the other one. A view that
  /// loads something as it appears has up to five seconds until `isComplete`; after that, what
  /// there is comes back all the same.
  static func elements(
    of view: some View, in locale: Locale, direction: LayoutDirection? = nil,
    width: CGFloat = 700, height: CGFloat = 1_600,
    until isComplete: ([SpokenElement]) -> Bool = { _ in true }
  ) -> [SpokenElement] {
    // SwiftUI builds its tree only once an assistive app has announced itself.
    announceAssistiveApp(true)
    defer { announceAssistiveApp(false) }

    let host = NSHostingView(
      rootView: view.environment(\.locale, locale)
        .environment(\.layoutDirection, direction ?? locale.preferredLayoutDirection))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let deadline = Date(timeIntervalSinceNow: 5)
    var elements = read(host, in: locale)
    while !isComplete(elements), Date() < deadline {
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
      elements = read(host, in: locale)
    }
    window.contentView = nil
    window.close()
    return elements
  }

  private static func read(_ host: NSObject, in locale: Locale) -> [SpokenElement] {
    var elements: [SpokenElement] = []
    visit(host, into: &elements)
    return elements.map { element in
      var element = element
      element.name = words(of: element.name, in: locale)
      element.value = words(of: element.value, in: locale)
      element.help = words(of: element.help, in: locale)
      return element
    }
  }

  /// `text` with the app's words for each key in it. SwiftUI looks a key up in the main
  /// bundle, which is the app's in the app, but has no String Catalog here. A key that isn't
  /// in the catalog, or that takes an argument, stays as it is.
  private static func words(of text: String, in locale: Locale) -> String {
    text.replacing(key) {
      localizedString(dynamicKey: String($0.output), locale: locale).withoutDirectionMarks
    }
  }

  /// What the String Catalog's keys look like: "settings.notif.prayer".
  static let key = /\b[a-z][A-Za-z]*(?:\.[A-Za-z0-9]+)+/

  private static func announceAssistiveApp(_ isRunning: Bool) {
    NSApplication.shared.perform(
      NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: isRunning as NSNumber,
      with: "AXEnhancedUserInterface")
  }

  private static func visit(_ object: NSObject, into elements: inout [SpokenElement]) {
    let index = elements.endIndex
    let element = element(object)
    if let element { elements.append(element) }
    for child in children(of: object) { visit(child, into: &elements) }
    if element != nil { elements[index].holdsOthers = elements.endIndex > index + 1 }
  }

  /// The children in the order VoiceOver moves through them, which a scroll view sorts anew.
  private static func children(of object: NSObject) -> [NSObject] {
    // Asking for the children makes them, so that comes before asking for their order.
    let children = object.spoken("accessibilityChildren", "AXChildren") as? [NSObject]
    let ordered =
      object.spoken("accessibilityChildrenInNavigationOrder", "AXChildrenInNavigationOrder")
      as? [NSObject]
    guard let ordered, !ordered.isEmpty else { return children ?? [] }
    return ordered
  }

  private static func element(_ object: NSObject) -> SpokenElement? {
    let asObject = object as AnyObject
    guard asObject.isAccessibilityElement?() ?? true else { return nil }
    let title = object.spoken("accessibilityTitleUIElement", "AXTitleUIElement") as? NSObject
    return SpokenElement(
      role: text(object.spoken("accessibilityRole", "AXRole")),
      subrole: object.spoken("accessibilitySubrole", "AXSubrole") as? String,
      identifier: text(object.spoken("accessibilityIdentifier", "AXIdentifier")),
      name: first(
        object.spoken("accessibilityLabel", "AXDescription"),
        object.spoken("accessibilityTitle", "AXTitle"),
        title?.spoken("accessibilityValue", "AXValue"),
        title?.spoken("accessibilityLabel", "AXDescription")),
      value: first(
        object.spoken("accessibilityValueDescription", "AXValueDescription"),
        object.spoken("accessibilityValue", "AXValue")),
      help: text(object.spoken("accessibilityHelp", "AXHelp")),
      isSelected: asObject.isAccessibilitySelected?()
        ?? (object.spoken(nil, "AXSelected") as? Bool) ?? false)
  }

  private static func first(_ values: Any?...) -> String {
    values.lazy.map(text).first { !$0.isEmpty } ?? ""
  }

  private static func text(_ value: Any?) -> String {
    let text =
      switch value {
      case let text as String: text
      case let text as NSAttributedString: text.string
      case let number as NSNumber: number.stringValue
      default: ""
      }
    return text.withoutDirectionMarks
  }
}

extension String {
  /// The text without the marks that set its direction, which VoiceOver doesn't say.
  var withoutDirectionMarks: String {
    String(unicodeScalars.filter { !$0.properties.isBidiControl })
  }
}

extension NSObject {
  /// An accessibility attribute by its method, or, from an element that only answers for an
  /// attribute by its name, as the rows of a table do, by that.
  ///
  /// SwiftUI's elements have the methods without declaring the protocol, so they're asked by
  /// selector rather than cast.
  fileprivate func spoken(_ method: String?, _ name: String) -> Any? {
    if let method, responds(to: NSSelectorFromString(method)) {
      return perform(NSSelectorFromString(method))?.takeUnretainedValue()
    }
    let names = NSSelectorFromString("accessibilityAttributeNames")
    let value = NSSelectorFromString("accessibilityAttributeValue:")
    guard responds(to: names), responds(to: value),
      (perform(names)?.takeUnretainedValue() as? [String])?.contains(name) == true
    else { return nil }
    return perform(value, with: name)?.takeUnretainedValue()
  }
}
