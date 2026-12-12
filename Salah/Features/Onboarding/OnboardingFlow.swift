import Foundation

/// First-run setup offers city search by default. Only an explicit choice of
/// current location on Welcome leads to the macOS location prompt.
struct OnboardingFlow: Equatable {
  enum Page: Equatable {
    case welcome
    case notifications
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
  private let resumesCitySearch: Bool
  var useCurrentLocation = false
  var defersNotifications = false
  private(set) var page = Page.welcome

  init(asksForLocation: Bool, asksForNotifications: Bool, resumesCitySearch: Bool = false) {
    offersLocation = asksForLocation
    offersNotifications = asksForNotifications
    self.resumesCitySearch = resumesCitySearch
  }

  var requestsLocation: Bool { offersLocation && useCurrentLocation }
  var choosesCity: Bool { offersLocation && !useCurrentLocation }
  var showsNotificationPage: Bool { offersNotifications && !defersNotifications }

  /// Whether the welcome shows at all: only while there's a permission to ask for. A Mac
  /// that answered both already, after an update, goes straight to Today.
  static func isNeeded(asksForLocation: Bool, asksForNotifications: Bool) -> Bool {
    asksForLocation || asksForNotifications
  }

  /// Moves to the next page, or returns where to go when the welcome ends.
  mutating func advance() -> Destination? {
    if page == .welcome && showsNotificationPage {
      page = .notifications
      return nil
    }
    return choosesCity || resumesCitySearch ? .location : .today
  }

  /// Marks the welcome done and returns the pane Salah's window opens on. Choose a City…
  /// stops Salah following the location, so nothing asks for it later and the Location pane
  /// shows the city search; a refused location ends there too, to choose a city.
  @MainActor
  static func complete(
    at destination: Destination, locationWasDenied: Bool, preferences: Preferences
  ) -> WindowPane {
    preferences.onboardingCompleted = true
    if destination == .location { preferences.useCurrentLocation = false }
    return destination == .location || locationWasDenied ? .location : .today
  }

  /// Whether Salah may follow the location on its own, which can bring up macOS's prompt:
  /// once the welcome is done, or once macOS has answered. Until then the welcome's location
  /// choice is the only way to ask.
  static func mayFollowLocation(onboardingCompleted: Bool, locationDecided: Bool) -> Bool {
    onboardingCompleted || locationDecided
  }
}
