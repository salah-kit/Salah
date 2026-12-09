import AppKit
import CoreText
import SalahCore
import SalahUI
import SwiftUI

@main
struct SalahApp: App {
  @NSApplicationDelegateAdaptor(SalahAppDelegate.self) private var appDelegate

  // Run BEFORE @State property initialization so the AppleLanguages override
  // is in place before any Bundle.preferredLocalizations cache forms. This is
  // what makes the system's menus and windows use the localized
  // CFBundleDisplayName (صلاة / Salah) instead of always English.
  init() {
    let defaults = Preferences.sharedDefaults
    if let raw = defaults.string(forKey: Preferences.Key.appLanguage),
      let lang = AppLanguage(rawValue: raw)
    {
      if let override = lang.appleLanguagesOverride {
        defaults.set(override, forKey: "AppleLanguages")
      }
      // AppKit lays out right to left only with this default, read at launch.
      if let rightToLeft = lang.appleTextDirectionOverride {
        defaults.set(rightToLeft, forKey: "AppleTextDirection")
      }
    }
  }

  @State private var prayerManager = PrayerManager()
  @State private var preferences = Preferences.shared

  private var appLocale: Locale {
    preferences.appLanguage.locale
  }

  private var appLayoutDirection: LayoutDirection {
    appLocale.preferredLayoutDirection
  }

  /// Salah's name in the app's language: صلاة in Arabic.
  private var appName: String {
    String(
      localized: LocalizedStringResource(
        "CFBundleDisplayName", table: "InfoPlist", locale: appLocale,
        bundle: AppResources.localizationBundle))
  }

  var body: some Scene {
    MenuBarExtra {
      MenuBarDropdownView(prayerManager: prayerManager)
        .background(WindowTitleSetter(title: appName))
        .background(WindowAppearanceSetter(setting: preferences.appearance))
        .environment(\.locale, appLocale)
        .environment(\.layoutDirection, appLayoutDirection)
    } label: {
      MenuBarLabel(
        item: prayerManager.menuBarItem(appName: appName, needsAttention: hasLocationAttention),
        layoutDirection: appLayoutDirection
      )
      .background(WindowOpenerBridge())
      .onChange(of: preferences.appearance) { AppAppearance.apply($1) }
    }
    .menuBarExtraStyle(.window)

    // Salah's one window. It opens only when a person asks (`AppWindowCoordinator`), and
    // gives Salah its Dock icon and menus while it's open.
    Window(Text(verbatim: appName), id: AppWindowCoordinator.windowID) {
      SalahWindowView(
        prayerManager: prayerManager, navigation: AppWindowCoordinator.shared.navigation
      )
      .environment(\.locale, appLocale)
      .environment(\.layoutDirection, appLayoutDirection)
    }
    .windowToolbarStyle(.unified(showsTitle: false))
    .defaultSize(width: 888, height: 411)
    .windowResizability(.contentMinSize)
    .commands { SalahCommands(locale: appLocale) }
  }

  /// A live terminal failure (e.g. location permission denied) badges the
  /// menu-bar icon so the user knows something needs attention - without a modal.
  private var hasLocationAttention: Bool {
    FailureReporter.shared.currentNotice?.category == .terminal
  }
}

/// Salah's lifecycle callbacks, handed to `AppWindowCoordinator`: the launch, Finder's and
/// the Dock's reopen, a widget's link, and quitting.
final class SalahAppDelegate: NSObject, NSApplicationDelegate {
  private var coordinator: AppWindowCoordinator { .shared }

  func applicationWillFinishLaunching(_ notification: Notification) {
    AppAppearance.apply(Preferences.shared.appearance)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    coordinator.didFinishLaunching(
      asLoginItem: AppWindowCoordinator.isLoginItemLaunch(
        NSAppleEventManager.shared().currentAppleEvent))
  }

  /// Finder, Spotlight or the Dock icon, while Salah runs: open or focus the window.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    coordinator.open()
    return false
  }

  /// A widget's tap opens Salah's window, as Open Salah does.
  func application(_ application: NSApplication, open urls: [URL]) {
    guard urls.contains(where: { $0.scheme == SalahWidgetConstants.deepLinkScheme }) else { return }
    coordinator.open()
  }

  /// Salah keeps running in the menu bar when its last window closes.
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  /// ⌘Q closes the window to the menu bar; Quit Salah, logout, restart and shutdown quit.
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    coordinator.shouldTerminate(appleEvent: NSAppleEventManager.shared().currentAppleEvent)
  }
}

/// The window's menu commands: About and Help open Salah's own, and Settings… (⌘,) opens
/// the window at General.
private struct SalahCommands: Commands {
  let locale: Locale

  var body: some Commands {
    CommandGroup(replacing: .appInfo) {
      Button(localizedString("menu.about.help", locale: locale)) {
        AppSupportActions.openAboutPanel()
      }
    }
    CommandGroup(replacing: .appSettings) {
      Button(localizedString("menu.settingsEllipsis", locale: locale)) {
        AppWindowCoordinator.shared.open(.general)
      }
      .keyboardShortcut(",", modifiers: .command)
    }
    CommandGroup(replacing: .help) {
      Button(localizedString("menu.help.help", locale: locale)) {
        AppSupportActions.openHelp()
      }
    }
  }
}

/// The menu-bar label (`MenuBarItem`): the glyph or the speaker, and the status text, in the
/// system's menu-bar font.
///
/// It's a template, so it follows the menu bar's light or dark appearance. Two states carry
/// color, which a template drops, so they're drawn to a non-template image: the approaching
/// capsule, `label/on-accent` ink on `accent/fill`, legible on any wallpaper; and the
/// attention dot, `status/warning` in the glyph's top-trailing corner, with ink in the menu
/// bar's appearance.
struct MenuBarLabel: View {
  let item: MenuBarItem
  let layoutDirection: LayoutDirection

  @Environment(\.colorScheme) private var colorScheme

  /// Whether the menu bar is dark. It follows the wallpaper, not only the app's appearance,
  /// so it's read from the status item's own window, as a template image would be tinted.
  private var menuBarIsDark: Bool {
    let statusWindow = NSApp.windows.first {
      String(describing: type(of: $0)).contains("StatusBar")
    }
    guard let appearance = statusWindow?.effectiveAppearance else { return colorScheme == .dark }
    return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
  }

  /// The glyph's and the speaker's frames, as Figma draws them.
  private enum Metrics {
    static let spacing: CGFloat = 5
    static let glyph: CGFloat = 20
    static let glyphSize: CGFloat = 11
    static let speaker: CGFloat = 17
    static let speakerSize: CGFloat = 15
    static let dot: CGFloat = 6
    /// The dot's offset inside the glyph's frame, from its top-trailing corner.
    static let dotInset = CGSize(width: 0, height: 2)
  }

  var body: some View {
    Group {
      if item.approaching || item.attention {
        coloredImage
      } else {
        content(ink: .primary, dot: nil)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: item.accessibilityLabel))
  }

  private func content(
    ink: Color, dot: Color?, textFontSize: CGFloat? = nil, textOffsetY: CGFloat = 0
  ) -> some View {
    HStack(spacing: Metrics.spacing) {
      switch item.icon {
      case .none:
        EmptyView()
      case .speaker:
        Image(systemName: "speaker.wave.2.fill")
          .font(.system(size: Metrics.speakerSize))
          .frame(width: Metrics.speaker, height: Metrics.speaker)
          .overlay(alignment: .topTrailing) { attentionDot(dot) }
      case .glyph(let kind):
        Group {
          if let kind {
            PrayerGlyph(kind: kind)
          } else {
            Image(systemName: "moon.stars")
          }
        }
        .font(.system(size: Metrics.glyphSize))
        .frame(width: Metrics.glyph, height: Metrics.glyph)
        .overlay(alignment: .topTrailing) { attentionDot(dot) }
      }
      if !item.text.isEmpty {
        labelText(fontSize: textFontSize, offsetY: textOffsetY)
      }
    }
    .foregroundStyle(ink)
    .environment(\.layoutDirection, layoutDirection)
  }

  @ViewBuilder
  private func labelText(fontSize: CGFloat?, offsetY: CGFloat) -> some View {
    if let fontSize {
      Text(verbatim: item.text)
        .monospacedDigit()
        .font(.system(size: fontSize))
        .offset(y: offsetY)
    } else {
      Text(verbatim: item.text)
        .monospacedDigit()
        .offset(y: offsetY)
    }
  }

  @ViewBuilder
  private func attentionDot(_ color: Color?) -> some View {
    if let color {
      Circle()
        .fill(color)
        .frame(width: Metrics.dot, height: Metrics.dot)
        .offset(x: -Metrics.dotInset.width, y: Metrics.dotInset.height)
    }
  }

  /// The label as a non-template image: on the approaching capsule, or with the attention
  /// dot in its color.
  private var coloredImage: some View {
    let image = image(menuBarIsDark: menuBarIsDark, scale: NSScreen.main?.backingScaleFactor ?? 2)
    return Group {
      if let image {
        Image(nsImage: image).renderingMode(.original)
      } else {
        content(ink: .primary, dot: nil)
      }
    }
  }

  /// The image `coloredImage` shows, at a display's `scale`, inked for a dark or a light
  /// menu bar.
  func image(
    menuBarIsDark: Bool, scale: CGFloat,
    baseFontSize: CGFloat = NSFont.menuBarFont(ofSize: 0).pointSize
  ) -> NSImage? {
    let isDark = menuBarIsDark && !item.approaching
    let palette = SalahPalette(isDark: isDark)
    let ink = item.approaching ? palette.labelOnAccent.color : (isDark ? Color.white : .black)
    let fit =
      item.approaching && !item.text.isEmpty
      ? Self.capsuleTextFit(for: item.text, baseFontSize: baseFontSize, capsuleHeight: 20)
      : (fontSize: baseFontSize, offsetY: CGFloat(0))
    let renderer = ImageRenderer(
      content: content(
        ink: ink, dot: item.attention ? palette.warning.color : nil,
        textFontSize: item.approaching ? fit.fontSize : nil,
        textOffsetY: item.approaching ? fit.offsetY : 0
      )
      .font(.system(size: baseFontSize))
      .modifier(ApproachingCapsule(isOn: item.approaching, fill: palette.accentFill.color))
    )
    renderer.scale = scale
    let image = renderer.nsImage
    image?.isTemplate = false
    return image
  }

  /// Centers glyph ink vertically inside the 20 pt capsule and scales down when a script's
  /// ink (such as Urdu Nastaliq descenders or Accessibility menu-bar sizes) exceeds 18 pt.
  static func capsuleTextFit(
    for text: String, baseFontSize: CGFloat, capsuleHeight: CGFloat,
    fontProvider: (CGFloat) -> NSFont = {
      NSFont.monospacedDigitSystemFont(ofSize: $0, weight: .regular)
    }
  ) -> (fontSize: CGFloat, offsetY: CGFloat) {
    let maxInkHeight = max(8, capsuleHeight - 2)
    func measure(size: CGFloat) -> (font: NSFont, bounds: CGRect) {
      let font = fontProvider(size)
      let attributed = NSAttributedString(string: text, attributes: [.font: font])
      let line = CTLineCreateWithAttributedString(attributed)
      let bounds = CTLineGetImageBounds(line, nil)
      return (font, bounds)
    }
    var (font, bounds) = measure(size: baseFontSize)
    guard !bounds.isEmpty, bounds.height.isFinite else { return (baseFontSize, 0) }
    var size = baseFontSize
    if bounds.height > maxInkHeight {
      size = max(8, (baseFontSize * (maxInkHeight / bounds.height)).rounded(.down))
      (font, bounds) = measure(size: size)
      while bounds.height > maxInkHeight, size > 8 {
        size -= 1
        (font, bounds) = measure(size: size)
      }
    }
    let lineMidY = (font.ascender + font.descender) / 2
    let inkMidY = bounds.midY
    // Only adjust when ink would sit within 1 pt of either capsule edge (e.g. Nastaliq
    // deep descenders). Keeps Latin and Naskh baselines unchanged while preventing clipping.
    let halfCapsule = capsuleHeight / 2
    let topEdge = (bounds.maxY - lineMidY)
    let bottomEdge = (lineMidY - bounds.minY)
    if topEdge > halfCapsule - 1 || bottomEdge > halfCapsule - 1 {
      return (size, inkMidY - lineMidY)
    }
    return (size, 0)
  }
}

/// The approaching state's gold capsule: 20 pt tall, with 7 pt of padding at its ends.
///
/// While the status item's window is open, macOS 27 draws a highlight behind the item: a
/// capsule 24 pt tall that reaches 2 pt past the item at each end. The image lies inside
/// the item, so it can't cover the highlight. The capsule sits inside it instead: 2 pt
/// shorter above and below, and a whole number of points wide, as the item is, so it lies
/// in the highlight's middle.
private struct ApproachingCapsule: ViewModifier {
  let isOn: Bool
  let fill: Color

  func body(content: Content) -> some View {
    if isOn {
      WholePointWidth { content.padding(.horizontal, 7) }
        .frame(height: 20)
        .background(Capsule().fill(fill))
    } else {
      content
    }
  }
}

/// Rounds its content's width up to a whole number of points.
private struct WholePointWidth: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    var size = subviews.first?.sizeThatFits(proposal) ?? .zero
    size.width.round(.up)
    return size
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews.first?.place(
      at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: proposal)
  }
}
