import SalahCalculation
import SalahTimes
import SalahUI
import SwiftUI

/// The quick choice of a calculation method: the one Salah suggests, one other, and the way to
/// every setting. Choosing changes the same settings as the Calculation pane.
struct CalculationMethodChoices: View {
  let session: OnboardingSession

  @State private var showsAll = false
  @Environment(\.locale) private var locale
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    OptionCard {
      let suggested = session.suggestedMethod
      // Without a place there's no method to name yet: the row is the setting itself.
      OptionButton(
        row: OptionRow(
          title: suggested.map(name) ?? text("settings.calc.autoDetect"),
          badge: suggested == nil ? nil : text("onboarding.calculation.suggested"),
          detail: suggested.map { detail($0) },
          spokenDetail: suggested.map { detail($0, spoken: true) },
          isSelected: session.usesSuggestion),
        identifier: "onboarding.calculation.suggestion", action: session.useSuggestion)
      OptionDivider(hasSymbol: false)
      OptionButton(
        row: OptionRow(
          title: name(session.otherMethod), detail: detail(session.otherMethod),
          spokenDetail: detail(session.otherMethod, spoken: true),
          isSelected: !session.usesSuggestion),
        identifier: "onboarding.calculation.other", action: session.useOtherMethod)
      OptionDivider(hasSymbol: false)
      Button {
        showsAll = true
      } label: {
        HStack {
          Text(verbatim: text("onboarding.calculation.all"))
          Spacer()
          Image(systemName: "chevron.forward")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(palette.labelTertiary.color)
            .accessibilityHidden(true)
        }
        .foregroundStyle(palette.labelPrimary.color)
        .padding(.horizontal, 14)
        .frame(minHeight: 38)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("onboarding.calculation.all")
    }
    .sheet(isPresented: $showsAll) {
      AllCalculationSettings(preferences: session.preferences)
    }
  }

  private var palette: SalahPalette {
    SalahPalette(isDark: scheme == .dark, increasedContrast: contrast == .increased)
  }

  private func text(_ key: String.LocalizationValue) -> String {
    localizedString(key, locale: locale)
  }

  private func name(_ method: MethodPreference) -> String {
    localizedString(dynamicKey: method.titleKey, locale: locale)
  }

  private func detail(_ method: MethodPreference, spoken: Bool = false) -> String {
    CalculationMethodText.detail(
      method.method?.parameters
        ?? session.preferences.calculationChoices.calculationSettings.parameters,
      spoken: spoken, locale: locale)
  }
}

/// The Calculation and Adjustments panes of Salah's window, in a sheet over the welcome.
struct AllCalculationSettings: View {
  let preferences: Preferences
  @Environment(\.dismiss) private var dismiss
  @Environment(\.locale) private var locale

  var body: some View {
    VStack(spacing: 0) {
      SettingsForm {
        CalculationContent(prefs: preferences)
        AdjustmentsContent(prefs: preferences)
      }
      // The panes sit below the window's toolbar; a sheet has none.
      .contentMargins(.top, 16, for: .scrollContent)
      Divider()
      HStack {
        Spacer()
        Button {
          dismiss()
        } label: {
          Text(verbatim: localizedString("onboarding.done", locale: locale))
            .foregroundStyle(WindowPalette.onAccent)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .tint(WindowPalette.accentFill)
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("onboarding.done")
      }
      .padding(16)
    }
    .frame(width: 440, height: 440)
  }
}

/// How the welcome explains a calculation method.
enum CalculationMethodText {
  /// Which method Salah suggests and for where, or that it will once it knows the place.
  static func message(suggested: MethodPreference?, country: String, locale: Locale) -> String {
    guard let suggested else {
      return localizedString("onboarding.calculation.message.noPlace", locale: locale)
    }
    let name = localizedString(dynamicKey: suggested.titleKey, locale: locale)
    guard !country.isEmpty else {
      return String(
        format: localizedString("onboarding.calculation.message.place", locale: locale),
        locale: locale, name)
    }
    return String(
      format: localizedString("onboarding.calculation.message.country", locale: locale),
      locale: locale, country, name)
  }

  /// "Fajr 18.5°, Isha 90 min after Maghrib": what the method calculates with. For
  /// VoiceOver it's `spoken`: "90 minutes".
  static func detail(
    _ parameters: CalculationParameters, spoken: Bool = false, locale: Locale
  ) -> String {
    func number(_ value: Double) -> String {
      value.formatted(.number.locale(locale).precision(.fractionLength(0...1)))
    }
    func text(_ key: String.LocalizationValue, _ value: Double) -> String {
      String(format: localizedString(key, locale: locale), locale: locale, number(value))
    }
    let fajr =
      switch parameters.fajr {
      case .angle(let degrees): text("onboarding.calculation.fajrAngle", degrees)
      case .moonsightingCommittee:
        localizedString("onboarding.calculation.fajrSeasonal", locale: locale)
      }
    let isha =
      switch parameters.isha {
      case .angle(let degrees): text("onboarding.calculation.ishaAngle", degrees)
      case .minutesAfterMaghrib(let minutes):
        text(
          spoken
            ? "onboarding.calculation.ishaMinutes.spoken" : "onboarding.calculation.ishaMinutes",
          Double(minutes))
      case .moonsightingCommittee:
        localizedString("onboarding.calculation.ishaSeasonal", locale: locale)
      }
    return LocationText.pair(fajr, isha, locale: locale)
  }
}
