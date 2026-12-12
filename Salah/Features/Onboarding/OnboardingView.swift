import AppKit
import SalahUI
import SwiftUI

/// Welcome holds the setup choices. macOS handles location permission directly.
struct OnboardingView: View {
  @State var flow: OnboardingFlow
  /// Asks macOS for the location, and returns once it has answered.
  let allowLocation: @MainActor () async -> Void
  /// Asks macOS to alert, and returns once it has answered.
  let allowNotifications: @MainActor () async -> Bool
  /// Choose a City… on Welcome.
  let chooseCity: () -> Void
  /// Not Now on Welcome.
  let deferNotifications: () -> Void
  /// The welcome is over; Salah's window opens on the destination.
  let finish: (OnboardingFlow.Destination) -> Void

  @State private var isAsking = false
  @State private var requestFailed = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast

  private var palette: SalahPalette {
    SalahPalette(isDark: scheme == .dark, increasedContrast: contrast == .increased)
  }

  var body: some View {
    VStack(spacing: 14) {
      art
      Text(title)
        .accessibilityAddTraits(.isHeader)
        .font(.system(size: 22))
        .foregroundStyle(palette.labelPrimary.color)
        .multilineTextAlignment(.center)
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
      Text(message)
        .font(.body)
        .foregroundStyle(palette.labelSecondary.color)
        .multilineTextAlignment(.center)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
      if flow.page == .welcome { choices }
      if flow.showsNotificationPage { pageDots }
      HStack(spacing: 10) {
        if requestFailed {
          Button("onboarding.notifications.notNow") {
            deferNotifications()
            advance()
          }
          .buttonStyle(.bordered)
          .keyboardShortcut(.cancelAction)
        }
        continueButton
      }
      .controlSize(.large)
      .buttonBorderShape(.capsule)
      .frame(maxWidth: .infinity, alignment: .trailing)
      .padding(.top, 10)
    }
    .padding(.horizontal, 40)
    // The design's 16 and 24, plus the 1 pt its window border takes at each edge.
    .padding(.top, 17)
    .padding(.bottom, 25)
    .frame(width: 480)
    .disabled(isAsking)
  }

  // MARK: Pieces

  @ViewBuilder
  private var art: some View {
    switch flow.page {
    case .welcome:
      // The icon's art fills 96 pt: macOS draws it on 824 of the image's 1,024 points.
      Image(nsImage: NSApp.applicationIconImage)
        .resizable()
        .frame(width: 96 * 1024 / 824, height: 96 * 1024 / 824)
        .frame(width: 96, height: 96)
        .accessibilityHidden(true)
    case .notifications:
      Image(systemName: "bell.fill")
        .font(.system(size: 30))
        .foregroundStyle(palette.accent.color)
        .frame(width: 88, height: 88)
        .background(Circle().fill(palette.accentSubtle.color))
        .accessibilityHidden(true)
    }
  }

  private var pageDots: some View {
    HStack(spacing: 6) {
      ForEach([OnboardingFlow.Page.welcome, .notifications], id: \.self) { page in
        Circle()
          .fill(
            (page == flow.page ? palette.labelPrimary : palette.fillSecondary).color
          )
          .frame(width: 6, height: 6)
      }
    }
    .frame(height: 12, alignment: .bottom)
    .accessibilityHidden(true)
  }

  private var choices: some View {
    Form {
      if flow.offersLocation {
        Picker("settings.tab.location", selection: $flow.useCurrentLocation) {
          Text("onboarding.location.chooseCity").tag(false)
          Text("settings.location.current").tag(true)
        }
      }
      if flow.offersNotifications {
        Picker("settings.tab.notifications", selection: $flow.defersNotifications) {
          Text("settings.notif.section.atPrayerTime").tag(false)
          Text("onboarding.notifications.notNow").tag(true)
        }
      }
    }
    .formStyle(.columns)
    .pickerStyle(.segmented)
  }

  private var continueButton: some View {
    Button(action: continueSetup) {
      Text("onboarding.continue").foregroundStyle(palette.labelOnAccent.color)
    }
    .buttonStyle(.borderedProminent)
    .tint(palette.accentFill.color)
    .keyboardShortcut(.defaultAction)
  }

  private func continueSetup() {
    guard !isAsking else { return }
    switch flow.page {
    case .welcome:
      if flow.choosesCity { chooseCity() }
      if flow.defersNotifications { deferNotifications() }
      if flow.requestsLocation {
        ask {
          await allowLocation()
          return true
        }
      } else {
        advance()
      }
    case .notifications:
      ask(allowNotifications)
    }
  }

  private func ask(_ request: @escaping @MainActor () async -> Bool) {
    isAsking = true
    requestFailed = false
    Task {
      let answered = await request()
      isAsking = false
      if answered { advance() } else { requestFailed = true }
    }
  }

  private func advance() {
    if let destination = flow.advance() { finish(destination) }
  }

  // MARK: Text

  private var title: LocalizedStringKey {
    switch flow.page {
    case .welcome: "onboarding.welcome.title"
    case .notifications: "onboarding.notifications.title"
    }
  }

  private var message: LocalizedStringKey {
    switch flow.page {
    case .welcome: "onboarding.welcome.message"
    case .notifications:
      requestFailed ? "settings.notif.permission.error" : "onboarding.notifications.message"
    }
  }
}
