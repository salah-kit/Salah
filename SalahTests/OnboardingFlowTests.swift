import Testing

@Suite("Onboarding")
struct OnboardingFlowTests {
  @Test func citySearchIsTheDefault() {
    var flow = OnboardingFlow(asksForLocation: true, asksForNotifications: true)
    #expect(flow.choosesCity)
    #expect(!flow.requestsLocation)
    #expect(flow.advance() == nil)
    #expect(flow.page == .notifications)
    #expect(flow.advance() == .location)
  }

  @Test func currentLocationIsAnExplicitChoiceOnWelcome() {
    var flow = OnboardingFlow(asksForLocation: true, asksForNotifications: true)
    flow.useCurrentLocation = true
    #expect(flow.requestsLocation)
    #expect(!flow.choosesCity)
    #expect(flow.advance() == nil)
    #expect(flow.page == .notifications)
    #expect(flow.advance() == .today)
  }

  @Test func notNowSkipsTheNotificationPrompt() {
    var flow = OnboardingFlow(asksForLocation: true, asksForNotifications: true)
    flow.defersNotifications = true
    #expect(!flow.requestsLocation)
    #expect(flow.advance() == .location)

    flow.useCurrentLocation = true
    #expect(flow.requestsLocation)
    #expect(flow.advance() == .today)
  }

  @Test func previouslyDecidedPermissionsAreLeftAlone() {
    var existingLocation = OnboardingFlow(asksForLocation: false, asksForNotifications: true)
    #expect(!existingLocation.choosesCity)
    #expect(!existingLocation.requestsLocation)
    #expect(existingLocation.advance() == nil)
    #expect(existingLocation.page == .notifications)
    #expect(existingLocation.advance() == .today)

    var existingNotifications = OnboardingFlow(asksForLocation: true, asksForNotifications: false)
    #expect(!existingNotifications.showsNotificationPage)
    #expect(existingNotifications.advance() == .location)
    #expect(OnboardingFlow.isNeeded(asksForLocation: false, asksForNotifications: true))
    #expect(OnboardingFlow.isNeeded(asksForLocation: true, asksForNotifications: false))
    #expect(!OnboardingFlow.isNeeded(asksForLocation: false, asksForNotifications: false))
  }

  /// Finishing marks the welcome done. Choose a City… ends on the Location pane with Salah
  /// no longer following the location, so its city search shows and nothing asks later; a
  /// refused location ends there too; otherwise Today.
  @Test @MainActor func finishingSetsWhereSalahOpens() {
    let scratch = ScratchDefaults()
    let preferences = Preferences(defaults: scratch.defaults)
    preferences.useCurrentLocation = true
    #expect(!preferences.onboardingCompleted)
    #expect(
      OnboardingFlow.complete(at: .today, locationWasDenied: false, preferences: preferences)
        == .today)
    #expect(preferences.onboardingCompleted)
    #expect(preferences.useCurrentLocation, "Allowing keeps following the location")
    #expect(
      OnboardingFlow.complete(at: .today, locationWasDenied: true, preferences: preferences)
        == .location)
    #expect(
      OnboardingFlow.complete(at: .location, locationWasDenied: false, preferences: preferences)
        == .location)
    #expect(!preferences.useCurrentLocation, "Choose a City… stops following the location")
  }
}
