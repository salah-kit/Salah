import SwiftUI

/// Salah's one window: a sidebar with Today, then the six settings panes under a Settings
/// header, and the selected pane beside it. The window comes and goes; the prayer schedule,
/// the alerts and the audio keep running in `PrayerManager` whatever it does.
struct SalahWindowView: View {
  var prayerManager: PrayerManager
  @Bindable var navigation: WindowNavigation
  @Bindable var prefs = Preferences.shared

  @Environment(\.layoutDirection) private var layoutDirection

  private var locale: Locale { prefs.appLanguage.locale }

  private var paneTitle: String {
    localizedString(dynamicKey: navigation.pane.titleKey, locale: locale)
  }

  var body: some View {
    NavigationSplitView {
      WindowSidebar(navigation: navigation)
        .navigationSplitViewColumnWidth(220)
        .toolbar(removing: .sidebarToggle)
    } detail: {
      detail
        // AppKit can still reserve the sidebar inset on the old trailing edge after a
        // language change. The split already assigns that space to the sidebar.
        .ignoresSafeArea(.container, edges: .trailing)
        // The native toolbar follows the system writing direction. Place the visible title
        // within the detail's toolbar inset so it follows Salah's language immediately.
        .overlay {
          GeometryReader { geometry in
            Text(verbatim: paneTitle)
              .font(.title3.weight(.semibold))
              .accessibilityAddTraits(.isHeader)
              .accessibilityIdentifier("window.paneTitle")
              .padding(.horizontal, 20)
              .frame(maxWidth: .infinity, alignment: .leading)
              .frame(height: geometry.safeAreaInsets.top)
              .clipped()
              .ignoresSafeArea(.container, edges: .top)
          }
          .allowsHitTesting(false)
        }
        .navigationTitle(paneTitle)
        // Keep the standard toolbar height and window drag area.
        .toolbar {
          if #available(macOS 26.0, *) {
            ToolbarSpacer(.flexible)
          }
        }
    }
    // The native split controller owns direction-specific column constraints. Replace it
    // when the reading direction changes, keeping the selected pane in WindowNavigation.
    .id(layoutDirection)
    // Fill the current window even when the new split has a smaller ideal size.
    .frame(minWidth: 780, maxWidth: .infinity, minHeight: 300, maxHeight: .infinity)
    .background(WindowAttacher { AppWindowCoordinator.shared.attach($0) })
  }

  @ViewBuilder
  private var detail: some View {
    switch navigation.pane {
    case .today:
      TodayView(prayerManager: prayerManager)
        .tint(WindowPalette.accent)
    case let pane:
      SettingsForm {
        switch pane {
        case .today: EmptyView()
        case .general: GeneralContent()
        case .location: LocationContent()
        case .calculation: CalculationContent()
        case .adjustments: AdjustmentsContent()
        case .notifications: NotificationsContent()
        case .appearance: AppearanceContent()
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .id(pane)
    }
  }
}

/// The window's sidebar: Today, then the settings panes under their header.
struct WindowSidebar: View {
  @Bindable var navigation: WindowNavigation

  var body: some View {
    List(selection: selection) {
      row(.today)
      Section("menu.settings") {
        ForEach(WindowPane.settings) { pane in row(pane) }
      }
    }
  }

  /// The sidebar always has a pane selected: clicking the selected one keeps it.
  private var selection: Binding<WindowPane?> {
    Binding(
      get: { navigation.pane },
      set: { if let pane = $0 { navigation.pane = pane } })
  }

  /// A sidebar row: the pane's symbol in the accent, and its name in the regular weight,
  /// selected or not. The list takes no tint, so macOS draws the selection neutral.
  private func row(_ pane: WindowPane) -> some View {
    Label {
      Text(LocalizedStringKey(pane.titleKey))
        .fontWeight(.regular)
    } icon: {
      Image(systemName: pane.icon)
        .foregroundStyle(WindowPalette.accent)
        // The design's symbols are the same in every language: macOS would draw
        // Calculation's f(x) in Arabic letters.
        .environment(\.locale, Locale(identifier: "en"))
    }
    .tag(pane)
  }
}
