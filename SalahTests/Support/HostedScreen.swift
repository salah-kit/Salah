import Foundation
import SwiftUI

#if canImport(AppKit)
  import AppKit
#else
  import UIKit
#endif

/// A screen in a window that never appears. It follows what it shows by itself, as in the app,
/// and a test reads it as VoiceOver does.
final class HostedScreen: CustomReflectable {
  private let host: Host
  private let assistiveAppWasAnnounced = Host.isAssistiveAppAnnounced

  init(_ screen: some View, width: CGFloat, height: CGFloat) {
    // SwiftUI tells what it shows only once an assistive app has announced itself.
    Host.isAssistiveAppAnnounced = true
    host = Host(screen, in: CGRect(x: 0, y: 0, width: width, height: height))
  }

  func close() {
    host.close()
    Host.isAssistiveAppAnnounced = assistiveAppWasAnnounced
  }

  func says(_ text: String) -> Bool { texts.contains(text) }

  /// What the screen says now.
  private var texts: [String] {
    host.layOut()
    return Self.texts(of: host.view)
  }

  private static func texts(of element: NSObject) -> [String] {
    Host.texts(of: element) + Host.children(of: element).flatMap(texts)
  }

  /// What an expectation shows. Without this it looks through everything in the window, which
  /// takes seconds each time.
  var customMirror: Mirror { Mirror(self, children: ["texts": texts]) }
}

#if canImport(AppKit)
  private struct Host {
    let view: NSView
    private let window: NSWindow

    init(_ screen: some View, in frame: CGRect) {
      view = NSHostingView(rootView: screen)
      window = NSWindow(
        contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      window.contentView = view
    }

    func layOut() { view.layoutSubtreeIfNeeded() }

    func close() {
      window.contentView = nil
      window.close()
    }

    static var isAssistiveAppAnnounced: Bool {
      get { value("accessibilityAttributeValue:", "AXEnhancedUserInterface") as? Bool ?? false }
      set {
        let set = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        guard NSApplication.shared.responds(to: set) else { return }
        NSApplication.shared.perform(
          set, with: newValue as NSNumber, with: "AXEnhancedUserInterface")
      }
    }

    static func texts(of element: NSObject) -> [String] {
      ["accessibilityLabel", "accessibilityValue"].compactMap { value($0, of: element) as? String }
    }

    static func children(of element: NSObject) -> [NSObject] {
      value("accessibilityChildren", of: element) as? [NSObject] ?? []
    }

    /// SwiftUI's elements have the methods of an accessibility element without declaring so.
    private static func value(
      _ method: String, _ argument: String? = nil, of element: NSObject = NSApplication.shared
    ) -> Any? {
      let method = NSSelectorFromString(method)
      guard element.responds(to: method) else { return nil }
      return element.perform(method, with: argument)?.takeUnretainedValue()
    }
  }
#else
  private struct Host {
    let view: UIView
    private let window: UIWindow

    init(_ screen: some View, in frame: CGRect) {
      Self.startAccessibility
      let controller = UIHostingController(rootView: screen)
      view = controller.view
      window = UIWindow(frame: frame)
      window.rootViewController = controller
      window.isHidden = false
    }

    func layOut() { view.layoutIfNeeded() }

    func close() {
      window.isHidden = true
      window.rootViewController = nil
    }

    /// UIKit does this as an app starts, and a unit test has no app. Without it a scroll view
    /// doesn't tell what it holds.
    private static let startAccessibility: Void = {
      dlopen(
        "/System/Library/PrivateFrameworks/UIAccessibility.framework/UIAccessibility", RTLD_NOW)
      let start = NSSelectorFromString("_accessibilityInitializeRuntimeOverrides")
      guard let loader = NSClassFromString("UIAccessibilityLoader") as? NSObject.Type,
        loader.responds(to: start)
      else { return }
      loader.perform(start)
    }()

    /// UIKit has no method for it, so this is the system's own switch.
    static var isAssistiveAppAnnounced: Bool {
      get {
        typealias Get = @convention(c) () -> Int32
        guard let symbol = dlsym(library, "_AXSApplicationAccessibilityEnabled") else {
          return false
        }
        return unsafeBitCast(symbol, to: Get.self)() != 0
      }
      set {
        typealias Set = @convention(c) (Int32) -> Void
        guard let symbol = dlsym(library, "_AXSApplicationAccessibilitySetEnabled") else { return }
        unsafeBitCast(symbol, to: Set.self)(newValue ? 1 : 0)
      }
    }

    private static let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW)

    static func texts(of element: NSObject) -> [String] {
      [element.accessibilityLabel, element.accessibilityValue].compactMap { $0 }
    }

    static func children(of element: NSObject) -> [NSObject] {
      let elements = element.accessibilityElements as? [NSObject] ?? []
      return elements.isEmpty ? (element as? UIView)?.subviews ?? [] : elements
    }
  }
#endif
