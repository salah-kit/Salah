import SalahUI
import SwiftUI

/// The welcome's pages as they stand in its window. The dots and buttons around them, and
/// Welcome's pickers, aren't drawn: macOS draws its own controls only in a window.
enum BaselineWelcome {
  /// The moment Ready shows, with Asr next.
  static let moment = BaselinePipeline.moment(for: .idle)

  static func view(for baseline: Baseline) -> AnyView {
    let page = WelcomePage(rawValue: baseline.state)!
    let language = BaselinePipeline.appLanguage(baseline.language)
    let session = session(page, language: language)
    let locale = language.locale
    let palette = SalahPalette(isDark: baseline.appearance == .dark, increasedContrast: false)
    return AnyView(
      OnboardingPage(page: page.page, session: session)
        // The window's width, and room around the page.
        .frame(width: 400)
        .padding(.horizontal, 40)
        .padding(.vertical, 20)
        .background(palette.elevated.color)
        .environment(\.locale, locale)
        .environment(\.layoutDirection, locale.preferredLayoutDirection))
  }

  /// The session once the page is reached: with the place macOS found, or without a city.
  private static func session(_ page: WelcomePage, language: AppLanguage) -> OnboardingSession {
    let preferences = Preferences(defaults: ScratchDefaults().defaults)
    let hasPlace = page != .readyWithoutCity
    let session = OnboardingSession.answered(
      preferences, language: language, usesCurrentLocation: hasPlace)
    if hasPlace { preferences.findMakkah() }
    return session
  }
}

extension WelcomePage {
  fileprivate var page: OnboardingFlow.Page {
    switch self {
    case .notifications: .notifications
    case .reminders: .reminders
    case .calculation: .calculation
    case .ready, .readyWithoutCity: .ready
    }
  }
}
