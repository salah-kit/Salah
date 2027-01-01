import AppKit
import SalahUI
import SwiftUI

/// The welcome's window: the page, the dots that say how far along it is, and the buttons.
/// macOS asks for the permissions itself.
struct OnboardingView: View {
  var session: OnboardingSession
  /// Gets the height the welcome needs, first and whenever it changes. It doesn't depend on
  /// the window's height, so a window that follows it never changes it in turn.
  var heightChanged: (CGFloat) -> Void = { _ in }

  @AccessibilityFocusState private var readTitle: OnboardingFlow.Page?
  @Environment(\.locale) private var locale
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast

  private var palette: SalahPalette {
    SalahPalette(isDark: scheme == .dark, increasedContrast: contrast == .increased)
  }

  var body: some View {
    VStack(spacing: 14) {
      // The pages with a card, the tall ones, keep their symbol and title in one place.
      // Welcome and Ready stand in the middle.
      ZStack(alignment: session.flow.page.hasCard ? .top : .center) {
        // The pages not shown only lend their height: the window and its buttons stay where
        // they are from page to page.
        ForEach(session.flow.possiblePages.filter { $0 != session.flow.page }, id: \.self) {
          OnboardingPage(page: $0, session: session).hidden()
        }
        OnboardingPage(page: session.flow.page, session: session, readTitle: $readTitle)
      }
      if session.flow.pages.count > 1 { pageDots }
      OnboardingButtons(session: session).padding(.top, 10)
    }
    .padding(.horizontal, 40)
    // The design's 16 and 24, plus the 1 pt its window border takes at each edge.
    .padding(.top, 17)
    .padding(.bottom, 25)
    .frame(width: 480)
    .fixedSize(horizontal: false, vertical: true)
    .onGeometryChange(for: CGFloat.self, of: \.size.height, action: heightChanged)
    .frame(maxHeight: .infinity, alignment: .top)
    .disabled(session.isAsking)
    // VoiceOver stays on the button that was pressed, which says nothing about the new page.
    .onChange(of: session.flow.page) { readTitle = $1 }
  }

  private var pageDots: some View {
    let pages = session.flow.pages
    return HStack(spacing: 6) {
      ForEach(pages, id: \.self) { page in
        Circle()
          .fill((page == session.flow.page ? palette.labelPrimary : palette.fillSecondary).color)
          .frame(width: 6, height: 6)
      }
    }
    .frame(height: 12, alignment: .bottom)
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isStaticText)
    .accessibilityLabel(
      String(
        format: localizedString("onboarding.step", locale: locale), locale: locale,
        Int64((pages.firstIndex(of: session.flow.page) ?? 0) + 1), Int64(pages.count))
    )
    .accessibilityIdentifier("onboarding.step")
  }
}

/// Back, and Continue until the last page's Start or Choose a City…. Not Now joins them when
/// macOS couldn't be asked to post notifications.
struct OnboardingButtons: View {
  let session: OnboardingSession

  @Environment(\.locale) private var locale
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    HStack(spacing: 10) {
      if session.flow.canGoBack {
        Button(text("onboarding.back")) { session.goBack() }
          .buttonStyle(.bordered)
          .keyboardShortcut("[", modifiers: .command)
          .accessibilityIdentifier("onboarding.back")
      }
      Spacer(minLength: 0)
      if session.requestFailed {
        Button(text("onboarding.notifications.notNow")) { session.skipNotifications() }
          .buttonStyle(.bordered)
          .keyboardShortcut(.cancelAction)
      }
      continueButton
    }
    .controlSize(.large)
    .buttonBorderShape(.capsule)
  }

  private var continueButton: some View {
    let palette = SalahPalette(isDark: scheme == .dark, increasedContrast: contrast == .increased)
    return Button {
      // Pressed again at once, Continue would leave the next page unread, and Notifications
      // would bring up macOS's question.
      if NSApp.currentEvent?.isRepeatedPress() == true { return }
      Task { await session.goOn() }
    } label: {
      Text(verbatim: continueTitle).foregroundStyle(palette.labelOnAccent.color)
    }
    .buttonStyle(.borderedProminent)
    .tint(palette.accentFill.color)
    .keyboardShortcut(.defaultAction)
    .accessibilityIdentifier("onboarding.continue")
  }

  private var continueTitle: String {
    guard session.flow.page == .ready else { return text("onboarding.continue") }
    return session.needsCity
      ? text("onboarding.location.chooseCity") : text("onboarding.ready.start")
  }

  private func text(_ key: String.LocalizationValue) -> String {
    localizedString(key, locale: locale)
  }
}

extension NSEvent {
  /// Whether this is a further click of a double-click, or a key held down. The app's current
  /// event stays the last one it got, so an old one says nothing about a press that VoiceOver
  /// makes without any.
  func isRepeatedPress(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
    guard uptime - timestamp < NSEvent.doubleClickInterval else { return false }
    return switch type {
    case .leftMouseDown, .leftMouseUp: clickCount > 1
    case .keyDown: isARepeat
    default: false
    }
  }
}
