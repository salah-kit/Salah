import AppKit
import SalahCore
import SalahUI
import SwiftUI

/// One page of the welcome, without the window's dots and buttons.
struct OnboardingPage: View {
  let page: OnboardingFlow.Page
  let session: OnboardingSession
  /// The title VoiceOver reads; `nil` for a page that only lends its height.
  var readTitle: AccessibilityFocusState<OnboardingFlow.Page?>.Binding?

  @Environment(\.locale) private var locale
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  /// The moment a still shows instead of now.
  @Environment(\.salahTimerPause) private var pause

  private var palette: SalahPalette {
    SalahPalette(isDark: scheme == .dark, increasedContrast: contrast == .increased)
  }

  var body: some View {
    switch page {
    case .welcome: welcome
    case .notifications: notifications
    case .reminders: reminders
    case .calculation: calculation
    case .ready: ready
    }
  }

  private func text(_ key: String.LocalizationValue) -> String {
    localizedString(key, locale: locale)
  }

  // MARK: - Pages

  private var welcome: some View {
    layout(title: text("onboarding.welcome.title"), message: text("onboarding.welcome.message")) {
      // The icon's art fills 96 pt: macOS draws it on 824 of the image's 1,024 points.
      Image(nsImage: NSApp.applicationIconImage)
        .resizable()
        .frame(width: 96 * 1024 / 824, height: 96 * 1024 / 824)
        .frame(width: 96, height: 96)
    } content: {
      WelcomeChoices(session: session)
    }
  }

  private var notifications: some View {
    layout(
      title: text("onboarding.notifications.title"),
      message: session.requestFailed
        ? text("settings.notif.permission.error") : text("onboarding.notifications.message")
    ) {
      symbol("bell.fill")
    } content: {
      AlertModeChoices(preferences: session.preferences)
    }
  }

  private var reminders: some View {
    layout(
      title: text("onboarding.reminders.title"), message: text("onboarding.reminders.message")
    ) {
      symbol("alarm.fill")
    } content: {
      ReminderKinds(choseAlert: session.choseAlert)
    }
  }

  private var calculation: some View {
    layout(
      title: text("onboarding.calculation.title"),
      message: CalculationMethodText.message(
        suggested: session.suggestedMethod,
        country: session.preferences.placeCountry(locale: locale), locale: locale)
    ) {
      symbol("function")
    } content: {
      CalculationMethodChoices(session: session)
    }
  }

  private var ready: some View {
    TimelineView(.everyMinute) { context in
      let display = session.display(at: pause ?? AppClock.shifted(context.date))
      let next = display?.prayerState?.nextPrayer
      if let display, let next {
        layout(
          title: text("onboarding.ready.title"), message: Self.nextPrayer(next, in: display),
          spoken: Self.nextPrayer(next, in: display, spoken: true)
        ) {
          // The sky is the time of day's now, as in the dropdown; the glyph is the prayer's.
          let colors = SalahColors(phase: display.phase, scheme: scheme, contrast: contrast)
          PrayerGlyph(kind: next.kind)
            .font(.system(size: 44))
            .foregroundStyle(colors.phase.tint.color)
            .frame(width: 88, height: 88)
            .background(Circle().fill(colors.sky))
        }
      } else if session.needsCity {
        layout(
          title: text("onboarding.ready.chooseCity.title"),
          message: text("onboarding.ready.chooseCity.message")
        ) {
          symbol("mappin.and.ellipse")
        }
      } else {
        layout(title: text("onboarding.ready.title"), message: text("onboarding.ready.saved")) {
          symbol("checkmark")
        }
      }
    }
  }

  /// "Next prayer: Asr at 3:35 PM, in 2:16.", at least a minute ahead. For VoiceOver it's
  /// `spoken`: "in 2 hours, 16 minutes".
  static func nextPrayer(
    _ event: PrayerEvent, in display: SalahDisplay, spoken: Bool = false
  ) -> String {
    String(
      format: localizedString("onboarding.ready.next", locale: display.locale),
      locale: display.locale, display.name(of: event), display.timeText(of: event),
      MenuDuration.until(
        max(60, event.time.timeIntervalSince(display.date)), spoken: spoken,
        locale: display.locale
      ).bidiIsolated)
  }

  // MARK: - Pieces

  /// VoiceOver says `spoken` instead of `message` when given.
  private func layout(
    title: String, message: String, spoken: String? = nil, @ViewBuilder art: () -> some View,
    @ViewBuilder content: () -> some View = { EmptyView() }
  ) -> some View {
    VStack(spacing: 14) {
      art().accessibilityHidden(true)
      heading(title)
      Text(message, in: locale)
        .font(.body)
        .foregroundStyle(palette.labelSecondary.color)
        .multilineTextAlignment(.center)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(Text(spoken ?? message, in: locale))
        .accessibilityIdentifier("onboarding.message")
      content()
    }
  }

  @ViewBuilder
  private func heading(_ title: String) -> some View {
    let heading = Text(title, in: locale)
      .font(.system(size: 22))
      .foregroundStyle(palette.labelPrimary.color)
      .multilineTextAlignment(.center)
      .frame(width: 400)
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityAddTraits(.isHeader)
      .accessibilityIdentifier("onboarding.title")
    if let readTitle {
      heading.accessibilityFocused(readTitle, equals: page)
    } else {
      heading
    }
  }

  private func symbol(_ name: String) -> some View {
    Image(systemName: name)
      .font(.system(size: 30))
      .foregroundStyle(palette.accent.color)
      .frame(width: 88, height: 88)
      .background(Circle().fill(palette.accentSubtle.color))
  }
}

/// Welcome's two choices, each only while macOS hasn't decided it.
struct WelcomeChoices: View {
  @Bindable var session: OnboardingSession
  @Environment(\.locale) private var locale
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast

  /// The gold behind the chosen segment. macOS writes white on it in every appearance and
  /// draws it lighter in dark, so dark takes the darker gold to keep the text at 4.5:1.
  static func selectedSegment(isDark: Bool, increasedContrast: Bool) -> ThemeColor {
    SalahPalette(isDark: false, increasedContrast: isDark || increasedContrast).accent
  }

  var body: some View {
    if session.flow.offersLocation || session.flow.offersNotifications {
      Form {
        if session.flow.offersLocation {
          Picker(text("settings.tab.location"), selection: $session.flow.useCurrentLocation) {
            Text(verbatim: text("onboarding.location.chooseCity")).tag(false)
            Text(verbatim: text("settings.location.current")).tag(true)
          }
        }
        if session.flow.offersNotifications {
          Picker(
            text("settings.tab.notifications"), selection: $session.flow.defersNotifications
          ) {
            Text(verbatim: text("settings.notif.section.atPrayerTime")).tag(false)
            Text(verbatim: text("onboarding.notifications.notNow")).tag(true)
          }
        }
      }
      .formStyle(.columns)
      .pickerStyle(.segmented)
      .tint(
        Self.selectedSegment(isDark: scheme == .dark, increasedContrast: contrast == .increased)
          .color)
    }
  }

  private func text(_ key: String.LocalizationValue) -> String {
    localizedString(key, locale: locale)
  }
}

/// What happens at prayer time. Choosing changes the alert settings at once, as Settings does.
private struct AlertModeChoices: View {
  let preferences: Preferences
  @Environment(\.locale) private var locale

  var body: some View {
    OptionCard {
      ForEach(AlertMode.allCases, id: \.self) { mode in
        OptionButton(
          row: OptionRow(
            symbol: mode.symbol, title: title(mode), detail: detail(mode),
            isSelected: preferences.alertMode == mode),
          identifier: "onboarding.alerts.\(mode.rawValue)"
        ) {
          preferences.chooseAlertMode(mode)
        }
        if mode != AlertMode.allCases.last { OptionDivider(hasSymbol: true) }
      }
    }
  }

  private func title(_ mode: AlertMode) -> String {
    switch mode {
    case .adhan: localizedString("onboarding.alerts.adhan", locale: locale)
    case .notification: localizedString("onboarding.alerts.notification", locale: locale)
    case .silent: localizedString("onboarding.alerts.silent", locale: locale)
    }
  }

  private func detail(_ mode: AlertMode) -> String {
    switch mode {
    case .adhan: localizedString("onboarding.alerts.adhan.detail", locale: locale)
    case .notification: localizedString("onboarding.alerts.notification.detail", locale: locale)
    case .silent: localizedString("onboarding.alerts.silent.detail", locale: locale)
    }
  }
}

/// The three moments a prayer can alert at. Nothing here is chosen: Settings has the controls.
private struct ReminderKinds: View {
  let choseAlert: Bool
  @Environment(\.locale) private var locale
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    VStack(spacing: 10) {
      OptionCard {
        OptionRow(
          symbol: "alarm", title: text("onboarding.reminders.before"),
          detail: text("onboarding.reminders.before.detail"))
        OptionDivider(hasSymbol: true)
        OptionRow(
          symbol: "bell.fill", title: text("onboarding.reminders.atTime"),
          detail: choseAlert
            ? text("onboarding.reminders.atTime.chosen")
            : text("onboarding.reminders.atTime.detail"))
        OptionDivider(hasSymbol: true)
        OptionRow(
          symbol: "bell.badge.fill", title: text("onboarding.reminders.after"),
          detail: text("onboarding.reminders.after.detail"))
      }
      Text(text("onboarding.reminders.settings"), in: locale)
        .font(.subheadline)
        .foregroundStyle(
          SalahPalette(isDark: scheme == .dark, increasedContrast: contrast == .increased)
            .labelSecondary.color
        )
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func text(_ key: String.LocalizationValue) -> String {
    localizedString(key, locale: locale)
  }
}
