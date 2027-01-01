import SwiftUI

/// One navigation owner per tab; settings paths also accept widget and notification links.
struct IOSRootView: View {
  @State private var onboardingFlow = IOSOnboardingFlow()
  @State private var setupClosings = 0
  @Environment(IOSAppStore.self) private var store
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass

  var body: some View {
    let needsSetup = store.needsOnboarding
    // Keep the tabs mounted so finishing setup dismisses its entire navigation stack.
    appTabs
      .safeAreaInset(edge: .top) { if !needsSetup { persistenceBanner } }
      .setupSheet(isNeeded: { store.needsOnboarding }, closings: $setupClosings) { close in
        let regular = horizontalSizeClass == .regular
        let presentation = regular ? IOSOnboardingPresentation.formSheet : .fullScreen
        IOSOnboardingView(presentation: presentation, flow: onboardingFlow, close: close)
          .safeAreaInset(edge: .top) { persistenceBanner }
          .frame(
            idealWidth: regular ? 540 : nil, maxWidth: regular ? 540 : .infinity,
            idealHeight: regular ? 760 : nil, maxHeight: regular ? 760 : .infinity
          )
          .presentationSizing(.fitted)
          .presentationCompactAdaptation(
            horizontal: .fullScreenCover, vertical: regular ? .sheet : .fullScreenCover
          )
          .presentationCornerRadius(regular ? 38 : nil)
          .presentationDragIndicator(.hidden)
          .interactiveDismissDisabled(needsSetup)
      }
      .environment(\.locale, store.locale)
      .environment(
        \.layoutDirection,
        store.locale.language.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight
      )
      .preferredColorScheme(preferredColorScheme)
      .tint(IOSTheme.accentText)
      .onChange(of: store.needsOnboarding) { _, needsSetup in
        if needsSetup { onboardingFlow = IOSOnboardingFlow() }
      }
  }

  @ViewBuilder
  private var persistenceBanner: some View {
    if store.storedPreferencesUnreadable {
      VStack(spacing: 8) {
        Label(
          IOSL10n.text(
            "Your saved settings could not be read.",
            arabic: "تعذّرت قراءة إعداداتك المحفوظة.", locale: store.locale),
          systemImage: "exclamationmark.triangle"
        )
        .font(.footnote)
        if store.persistenceFailed {
          Text(
            IOSL10n.text(
              "Changes could not be saved. Please try again.",
              arabic: "تعذر حفظ التغييرات. حاول مرة أخرى.", locale: store.locale)
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("persistence.error")
        }
        HStack(spacing: 16) {
          Button(IOSL10n.text("Try again", arabic: "حاول مجددًا", locale: store.locale)) {
            store.retryLoadingPreferences()
          }
          .accessibilityIdentifier("persistence.retryRead")
          Button(IOSL10n.text("Start over", arabic: "البدء من جديد", locale: store.locale)) {
            store.startOverFromUnreadablePreferences()
          }
          .accessibilityIdentifier("persistence.startOver")
        }
        .font(.footnote.weight(.semibold))
      }
      .padding(10)
      .frame(maxWidth: .infinity)
      .background(.regularMaterial)
      .accessibilityIdentifier("persistence.unreadable")
    } else if store.persistenceFailed {
      Label(
        IOSL10n.text(
          "Changes could not be saved. Please try again.",
          arabic: "تعذر حفظ التغييرات. حاول مرة أخرى.", locale: store.locale),
        systemImage: "exclamationmark.triangle"
      )
      .font(.footnote)
      .padding(8)
      .frame(maxWidth: .infinity)
      .background(.regularMaterial)
      .accessibilityIdentifier("persistence.error")
    }
  }

  private var appTabs: some View {
    @Bindable var store = store
    return TabView(selection: $store.selectedTab) {
      Tab(value: IOSTab.today) {
        NavigationStack { IOSTodayView() }.iosNowPlayingInset()
      } label: {
        Label(
          IOSL10n.text("Today", arabic: "اليوم", locale: store.locale),
          systemImage: "sun.horizon.fill"
        )
        .accessibilityIdentifier("tab.today")
      }
      Tab(value: IOSTab.times) {
        NavigationStack { IOSTimesView() }.iosNowPlayingInset()
      } label: {
        Label(
          IOSL10n.text("Times", arabic: "المواقيت", locale: store.locale),
          systemImage: "list.bullet"
        )
        .accessibilityIdentifier("tab.times")
      }
      Tab(value: IOSTab.qibla) {
        NavigationStack { IOSQiblaView() }.iosNowPlayingInset()
      } label: {
        Label(
          IOSL10n.text("Qibla", arabic: "القبلة", locale: store.locale),
          systemImage: "location.north.line.fill"
        )
        .accessibilityIdentifier("tab.qibla")
      }
      Tab(value: IOSTab.settings) {
        IOSSettingsNavigationView().iosNowPlayingInset()
      } label: {
        Label(
          IOSL10n.text("Settings", arabic: "الإعدادات", locale: store.locale),
          systemImage: "gearshape.fill"
        )
        .accessibilityIdentifier("tab.settings")
      }
    }
    .tabViewStyle(.sidebarAdaptable)
    .defaultAdaptableTabBarPlacement(.tabBar)
    .iosNowPlayingAccessory()
    .accessibilityIdentifier("app.tabs")
    .sheet(isPresented: $store.showsLocation) { locationSheet }
  }

  private var locationSheet: some View {
    NavigationStack {
      IOSLocationSettingsView()
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button(
              IOSL10n.text("Done", arabic: "تم", locale: store.locale), systemImage: "checkmark"
            ) {
              store.showsLocation = false
            }
            .labelStyle(.iconOnly)
            .accessibilityIdentifier("location.done")
          }
        }
    }
    .environment(\.locale, store.locale)
    .environment(
      \.layoutDirection,
      store.locale.language.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight
    )
    .preferredColorScheme(preferredColorScheme)
    .tint(IOSTheme.accentText)
  }

  private var preferredColorScheme: ColorScheme? {
    switch store.preferences.appearance {
    case .system: nil
    case .light: .light
    case .dark: .dark
    }
  }
}
