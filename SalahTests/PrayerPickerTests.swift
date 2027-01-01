import AppKit
import SalahCore
import SwiftUI
import Testing

@MainActor
struct PrayerPickerTests {
  @Test func theExistingControlFollowsTheViewsLanguage() throws {
    func picker(_ language: String) -> some View {
      let locale = Locale(identifier: language)
      let names = NotificationTarget.names(locale: locale)
      return PrayerPicker(
        selection: .constant(.prayer(.fajr)),
        segments: NotificationTarget.all.map { ($0, $0.name(names), false) }
      )
      .environment(\.locale, locale)
    }

    let host = NSHostingView(rootView: picker("en"))
    host.frame = CGRect(x: 0, y: 0, width: 600, height: 40)
    func control() throws -> NSSegmentedControl {
      host.needsLayout = true
      _ = host.fittingSize
      host.layoutSubtreeIfNeeded()
      func segment(in view: NSView) -> NSSegmentedControl? {
        if let control = view as? NSSegmentedControl { return control }
        return view.subviews.lazy.compactMap { segment(in: $0) }.first
      }
      return try #require(segment(in: host))
    }

    let native = try control()
    #expect(native.accessibilityLabel() == "Prayer")
    #expect(native.cell?.accessibilityLabel() == "Prayer")
    host.rootView = picker("ar")
    let updated = try control()
    #expect(updated === native)
    #expect(updated.accessibilityLabel() == "الصلاة")
    #expect(updated.cell?.accessibilityLabel() == "الصلاة")
    #expect(updated.label(forSegment: 0) == "الفجر")
  }
}
