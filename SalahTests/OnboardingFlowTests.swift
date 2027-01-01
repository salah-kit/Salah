import Testing

/// The way through the welcome: which pages come up, in which order, and where it ends.
@Suite("Onboarding")
struct OnboardingFlowTests {
  private typealias Page = OnboardingFlow.Page

  /// What a Mac can bring to the welcome: what macOS still has to ask, whether Salah is new.
  nonisolated struct Start: CustomTestStringConvertible {
    let location: Bool
    let notifications: Bool
    let setsUp: Bool
    let pages: [OnboardingFlow.Page]

    @MainActor var flow: OnboardingFlow {
      OnboardingFlow(
        asksForLocation: location, asksForNotifications: notifications, setsUp: setsUp)
    }
    var testDescription: String {
      "location \(location), notifications \(notifications), sets up \(setsUp)"
    }

    static let all = [
      Start(
        location: true, notifications: true, setsUp: true,
        pages: [.welcome, .notifications, .reminders, .calculation, .ready]),
      Start(
        location: false, notifications: true, setsUp: true,
        pages: [.welcome, .notifications, .reminders, .calculation, .ready]),
      Start(
        location: true, notifications: false, setsUp: true,
        pages: [.welcome, .reminders, .calculation, .ready]),
      Start(
        location: false, notifications: false, setsUp: true,
        pages: [.welcome, .reminders, .calculation, .ready]),
      Start(location: true, notifications: true, setsUp: false, pages: [.welcome, .notifications]),
      Start(
        location: false, notifications: true, setsUp: false, pages: [.welcome, .notifications]),
      Start(location: true, notifications: false, setsUp: false, pages: [.welcome]),
    ]
  }

  /// Goes on to the last page and returns the pages on the way.
  private func walk(_ flow: inout OnboardingFlow) -> [OnboardingFlow.Page] {
    var pages = [flow.page]
    while flow.advance() { pages.append(flow.page) }
    return pages
  }

  // MARK: - Pages

  /// The pages in order: what macOS has answered doesn't come up, and only a first install
  /// goes on to Reminders, Calculation and Ready.
  @Test(arguments: Start.all)
  func thePagesComeInOrder(_ start: Start) {
    var flow = start.flow
    #expect(flow.isNeeded)
    #expect(walk(&flow) == start.pages)
    #expect(flow.page == start.pages.last, "The last page stays until the welcome ends")
  }

  /// Back goes through the same pages in reverse, never to one that was left out, and stops
  /// on Welcome.
  @Test(arguments: Start.all, [false, true])
  func backReturnsTheWayItCame(_ start: Start, defersNotifications: Bool) {
    var flow = start.flow
    flow.defersNotifications = defersNotifications
    let pages = walk(&flow)
    var back = [flow.page]
    while flow.canGoBack {
      flow.goBack()
      back.append(flow.page)
    }
    #expect(back == pages.reversed())
    flow.goBack()
    #expect(flow.page == .welcome)
  }

  /// With both permissions answered, only a first install has anything to show.
  @Test func anUpdateWithNothingToAskShowsNothing() {
    #expect(
      !OnboardingFlow(asksForLocation: false, asksForNotifications: false, setsUp: false).isNeeded)
    #expect(
      OnboardingFlow(asksForLocation: false, asksForNotifications: false, setsUp: true).isNeeded)
  }

  /// Not Now leaves Notifications out, forwards and back, until the person takes it back.
  @Test func notNowLeavesNotificationsOut() {
    var flow = OnboardingFlow(asksForLocation: true, asksForNotifications: true, setsUp: true)
    flow.defersNotifications = true
    #expect(walk(&flow) == [.welcome, .reminders, .calculation, .ready])
    while flow.canGoBack { flow.goBack() }
    #expect(flow.page == .welcome)
    #expect(flow.defersNotifications, "Back keeps the choice")
    flow.defersNotifications = false
    #expect(walk(&flow) == Page.allCases)
  }

  /// The window takes the height of the tallest page there can be, whatever is chosen on
  /// Welcome, so it doesn't change size on the way.
  @Test func thePossiblePagesDontDependOnTheChoices() {
    var flow = OnboardingFlow(asksForLocation: true, asksForNotifications: true, setsUp: true)
    flow.defersNotifications = true
    #expect(flow.possiblePages == Page.allCases)
    flow = OnboardingFlow(asksForLocation: true, asksForNotifications: false, setsUp: true)
    #expect(!flow.possiblePages.contains(.notifications), "macOS answered: it can't come up")
  }

  // MARK: - Choices

  @Test func citySearchIsTheDefault() {
    let flow = OnboardingFlow(asksForLocation: true, asksForNotifications: true, setsUp: true)
    #expect(flow.choosesCity)
    #expect(!flow.requestsLocation)
  }

  @Test func currentLocationIsAnExplicitChoiceOnWelcome() {
    var flow = OnboardingFlow(asksForLocation: true, asksForNotifications: true, setsUp: true)
    flow.useCurrentLocation = true
    #expect(flow.requestsLocation)
    #expect(!flow.choosesCity)
  }

  @Test func previouslyDecidedPermissionsAreLeftAlone() {
    let flow = OnboardingFlow(asksForLocation: false, asksForNotifications: false, setsUp: true)
    #expect(!flow.choosesCity)
    #expect(!flow.requestsLocation)
    #expect(!flow.offersNotifications)
  }

  // MARK: - The end

  /// Finishing marks the welcome done. Choose a City… ends on the Location pane with Salah
  /// no longer following the location, so its city search shows and nothing asks later;
  /// otherwise Today.
  @Test @MainActor func finishingSetsWhereSalahOpens() {
    let scratch = ScratchDefaults()
    let preferences = Preferences(defaults: scratch.defaults)
    preferences.useCurrentLocation = true
    #expect(!preferences.onboardingCompleted)
    #expect(OnboardingFlow.complete(at: .today, preferences: preferences) == .today)
    #expect(preferences.onboardingCompleted)
    #expect(preferences.useCurrentLocation, "Allowing keeps following the location")
    #expect(OnboardingFlow.complete(at: .location, preferences: preferences) == .location)
    #expect(!preferences.useCurrentLocation, "Choose a City… stops following the location")
  }
}
