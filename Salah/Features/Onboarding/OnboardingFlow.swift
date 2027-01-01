import Foundation

/// The way through the welcome: its pages, and the choices on Welcome that decide which of
/// them show. First-run setup offers city search by default. Only an explicit choice of
/// current location on Welcome leads to the macOS location prompt.
struct OnboardingFlow: Equatable {
  /// Every page, in order.
  enum Page: Int, CaseIterable, Comparable {
    case welcome, notifications, reminders, calculation, ready

    static func < (first: Page, second: Page) -> Bool { first.rawValue < second.rawValue }

    /// Whether the page offers or explains something in a card below its message.
    var hasCard: Bool { self != .welcome && self != .ready }
  }

  /// Where the welcome leaves Salah's window.
  enum Destination: Equatable {
    case today
    /// The Location pane, to choose a city.
    case location
  }

  /// Only offer choices for permissions macOS hasn't already decided.
  let offersLocation: Bool
  let offersNotifications: Bool
  /// Whether the pages that set Salah up follow: Reminders, Calculation and Ready.
  let setsUp: Bool
  var useCurrentLocation = false
  var defersNotifications = false
  private(set) var page = Page.welcome

  init(asksForLocation: Bool, asksForNotifications: Bool, setsUp: Bool) {
    offersLocation = asksForLocation
    offersNotifications = asksForNotifications
    self.setsUp = setsUp
  }

  var requestsLocation: Bool { offersLocation && useCurrentLocation }
  var choosesCity: Bool { offersLocation && !useCurrentLocation }

  /// Whether the welcome shows at all: while there's a permission to ask for or Salah to set
  /// up. A Mac that answered both already, after an update, goes straight to Today.
  var isNeeded: Bool { offersLocation || offersNotifications || setsUp }

  // MARK: - Pages

  /// The pages the person walks through, in order.
  var pages: [Page] {
    possiblePages.filter { $0 != .notifications || !defersNotifications }
  }

  /// The pages that some choice on Welcome leads to. The window is as tall as the tallest.
  var possiblePages: [Page] {
    Page.allCases.filter { page in
      switch page {
      case .welcome: true
      case .notifications: offersNotifications
      case .reminders, .calculation, .ready: setsUp
      }
    }
  }

  var canGoBack: Bool { pages.contains { $0 < page } }

  /// Moves to the next page, or returns `false` on the last one, where the welcome ends.
  mutating func advance() -> Bool {
    guard let next = pages.first(where: { $0 > page }) else { return false }
    page = next
    return true
  }

  /// Returns to the page before, never to one that was left out.
  mutating func goBack() {
    if let previous = pages.last(where: { $0 < page }) { page = previous }
  }

  // MARK: - The end

  /// Marks the welcome done and returns the pane Salah's window opens on. Choose a City…
  /// stops Salah following the location, so nothing asks for it later and the Location pane
  /// shows the city search.
  @MainActor
  static func complete(at destination: Destination, preferences: Preferences) -> WindowPane {
    preferences.onboardingCompleted = true
    guard destination == .location else { return .today }
    preferences.useCurrentLocation = false
    return .location
  }

  /// Whether Salah may follow the location on its own, which can bring up macOS's prompt:
  /// once the welcome is done, or once macOS has answered. Until then the welcome's location
  /// choice is the only way to ask.
  static func mayFollowLocation(onboardingCompleted: Bool, locationDecided: Bool) -> Bool {
    onboardingCompleted || locationDecided
  }
}
