import Foundation
import Testing

/// Who walks through the pages that set Salah up: somebody new to it, told by what the store
/// holds when Salah launches. Whoever used Salah before is only asked what macOS still has to
/// ask, as in the version they come from.
@MainActor
@Suite("Onboarding first install", .serialized)
struct OnboardingFirstInstallTests {
  init() { TestEnvironment.configure() }

  private let scratch = ScratchDefaults()

  /// Launches Salah on the store and decides what its welcome shows.
  private func launch(
    asksForLocation: Bool = true, asksForNotifications: Bool = true
  ) async -> (preferences: Preferences, flow: OnboardingFlow?) {
    let preferences = Preferences(defaults: scratch.defaults)
    let presenter = OnboardingPresenter.make(
      preferences, defaults: scratch.defaults, locationUndetermined: asksForLocation,
      notificationsUndetermined: asksForNotifications)
    return (preferences, await presenter.decide())
  }

  private func save(_ store: [String: Any]) {
    for (key, value) in store { scratch.defaults.set(value, forKey: key) }
  }

  // MARK: - First installs

  /// An empty store is a first install, which always has pages to show: also on a Mac where
  /// macOS has answered both permissions, as after removing Salah and its settings.
  @Test func anEmptyStoreIsAFirstInstall() async {
    let (preferences, flow) = await launch()
    #expect(preferences.firstWelcomePending)
    #expect(flow?.pages == [.welcome, .notifications, .reminders, .calculation, .ready])
  }

  @Test func aFirstInstallShowsItsPagesWithBothPermissionsAnswered() async {
    let (preferences, flow) = await launch(asksForLocation: false, asksForNotifications: false)
    #expect(flow?.pages == [.welcome, .reminders, .calculation, .ready])
    #expect(!preferences.onboardingCompleted)
  }

  /// Closed early, the welcome comes up again at the second launch and the third, although
  /// the store holds every setting by then. Finished, it never does.
  @Test func aFirstWelcomeComesBackUntilItsFinished() async {
    for number in 1...3 {
      let (preferences, flow) = await launch()
      #expect(preferences.firstWelcomePending, "launch \(number)")
      #expect(flow?.setsUp == true, "launch \(number)")
    }
    Preferences(defaults: scratch.defaults).onboardingCompleted = true
    let (preferences, flow) = await launch()
    #expect(flow == nil)
    #expect(!preferences.firstWelcomePending)
    #expect(scratch.defaults.bool(forKey: "salah.firstWelcomePending") == false)
  }

  // MARK: - Updates

  /// Somebody who finished 1.0.0's welcome never sees this one.
  @Test(arguments: [false, true], [false, true])
  func anUpdateWithAFinishedWelcomeShowsNothing(location: Bool, notifications: Bool) async {
    save(AppStore100.store(welcomeFinished: true))
    let (preferences, flow) = await launch(
      asksForLocation: location, asksForNotifications: notifications)
    #expect(!preferences.firstWelcomePending)
    #expect(flow == nil)
  }

  /// Somebody who closed 1.0.0's welcome early is asked what's left to ask, as in 1.0.0. With
  /// both permissions answered, nothing shows and the welcome is done.
  @Test(arguments: [
    (true, true, [OnboardingFlow.Page.welcome, .notifications]),
    (false, true, [.welcome, .notifications]),
    (true, false, [.welcome]),
    (false, false, nil),
  ])
  func anUpdateWithAWelcomeClosedEarlyOnlyAsks(
    location: Bool, notifications: Bool, pages: [OnboardingFlow.Page]?
  ) async {
    save(AppStore100.store(welcomeFinished: false))
    for number in 1...2 {
      let (preferences, flow) = await launch(
        asksForLocation: location, asksForNotifications: notifications)
      #expect(!preferences.firstWelcomePending, "launch \(number)")
      #expect(flow?.pages == pages, "launch \(number)")
      #expect(preferences.onboardingCompleted == (pages == nil), "launch \(number)")
    }
  }

  /// Settings that can't be read belong to somebody who used Salah.
  @Test(arguments: ["salah.notificationSettings", "salah.onboardingCompleted"])
  func unreadableSettingsAreNoFirstInstall(_ key: String) async {
    save([key: Data("not a setting".utf8)])
    let (preferences, flow) = await launch()
    #expect(!preferences.firstWelcomePending)
    #expect(flow?.setsUp == false)
  }

  // MARK: - Launch arguments

  /// Arguments stand in front of what a store holds, and say nothing about it: a first
  /// install stays one and an update too.
  @Test func launchArgumentsDontTell() throws {
    let standard = UserDefaults.standard
    let arguments = standard.volatileDomain(forName: UserDefaults.argumentDomain)
    defer { standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
    standard.setVolatileDomain(
      arguments.merging([
        "salah.notificationSettings": "{}", "salah.onboardingCompleted": "NO",
      ]) { $1 }, forName: UserDefaults.argumentDomain)

    try #require(
      scratch.defaults.object(forKey: "salah.notificationSettings") != nil,
      "The empty store seems to hold a setting")
    #expect(Preferences(defaults: scratch.defaults).firstWelcomePending)

    let used = ScratchDefaults()
    for (key, value) in AppStore100.store(welcomeFinished: false) {
      used.defaults.set(value, forKey: key)
    }
    #expect(!Preferences(defaults: used.defaults).firstWelcomePending)
  }
}
