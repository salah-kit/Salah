import Foundation
import SalahCore
import Testing

/// What the welcome's buttons do: when macOS is asked, what each page saves, and that Back
/// finds the choices as they were left.
@MainActor
@Suite("Onboarding session")
struct OnboardingSessionTests {
  init() { TestEnvironment.configure() }

  /// What the session asked macOS or told Salah.
  enum Call: Equatable {
    case askForLocation, askForNotifications, chooseCity
    case finish(OnboardingFlow.Destination)
  }

  /// The calls so far, and how macOS answers.
  final class System {
    var calls: [Call] = []
    var allowsLocation = true
    var answersNotifications = true

    func count(_ call: Call) -> Int { calls.filter { $0 == call }.count }
  }

  private let scratch = ScratchDefaults()
  private let system = System()

  private func makePreferences() -> Preferences { Preferences(defaults: scratch.defaults) }

  private func makeSession(
    _ preferences: Preferences, location: Bool = true, notifications: Bool = true,
    setsUp: Bool = true
  ) -> OnboardingSession {
    OnboardingSession(
      flow: OnboardingFlow(
        asksForLocation: location, asksForNotifications: notifications, setsUp: setsUp),
      preferences: preferences,
      askForLocation: { [system] in
        system.calls.append(.askForLocation)
        preferences.useCurrentLocation = true
        return system.allowsLocation
      },
      askForNotifications: { [system] in
        system.calls.append(.askForNotifications)
        return system.answersNotifications
      },
      chooseCity: { [system] in
        system.calls.append(.chooseCity)
        preferences.useCurrentLocation = false
      },
      finish: { [system] in system.calls.append(.finish($0)) })
  }

  /// Presses Continue until the last page has ended.
  private func finish(_ session: OnboardingSession) async {
    while session.flow.page != session.flow.pages.last { await session.goOn() }
    await session.goOn()
  }

  // MARK: - Location

  /// Continue on Welcome goes to the city search and asks macOS for nothing.
  @Test func choosingACityAsksForNoLocation() async {
    let preferences = makePreferences()
    let session = makeSession(preferences)
    await session.goOn()
    #expect(system.calls == [.chooseCity])
    #expect(!preferences.useCurrentLocation)
    #expect(session.needsCity)
    await finish(session)
    #expect(system.calls == [.chooseCity, .askForNotifications, .finish(.location)])
  }

  /// Only the choice of the current location leads to macOS's question.
  @Test func theCurrentLocationIsAskedForOnceChosen() async {
    let session = makeSession(makePreferences())
    session.flow.useCurrentLocation = true
    #expect(system.calls.isEmpty, "Choosing it asks nothing yet")
    await session.goOn()
    #expect(system.calls == [.askForLocation])
    #expect(!session.needsCity)
    await finish(session)
    #expect(system.calls == [.askForLocation, .askForNotifications, .finish(.today)])
  }

  /// A refused location leaves a city to choose: kept at once, and where the welcome ends.
  @Test func aRefusedLocationLeavesACityToChoose() async {
    system.allowsLocation = false
    let preferences = makePreferences()
    let session = makeSession(preferences)
    session.flow.useCurrentLocation = true
    await session.goOn()
    #expect(system.calls == [.askForLocation, .chooseCity])
    #expect(!preferences.useCurrentLocation)
    #expect(session.needsCity)
    await finish(session)
    #expect(system.calls.last == .finish(.location))
  }

  /// Back to Welcome, and the other choice: the last one counts.
  @Test func theLastChoiceOfAPlaceCounts() async {
    let preferences = makePreferences()
    let session = makeSession(preferences)
    await session.goOn()
    session.goBack()
    #expect(!session.flow.useCurrentLocation, "Back keeps the choice")
    session.flow.useCurrentLocation = true
    await session.goOn()
    #expect(system.calls == [.chooseCity, .askForLocation])
    #expect(preferences.useCurrentLocation)
    session.goBack()
    #expect(session.flow.useCurrentLocation, "Back keeps the choice")
    session.flow.useCurrentLocation = false
    await session.goOn()
    #expect(!preferences.useCurrentLocation)
    await finish(session)
    #expect(system.calls.last == .finish(.location))
  }

  /// A Mac that already chose a city, or whose location macOS answered, isn't asked again.
  @Test func aChosenCityIsLeftAlone() async {
    let preferences = makePreferences()
    preferences.findMakkah()
    preferences.useCurrentLocation = false
    let session = makeSession(preferences, location: false, notifications: false)
    #expect(!session.needsCity)
    await finish(session)
    #expect(system.calls == [.finish(.today)])
  }

  // MARK: - Notifications

  /// Adhan and Notification ask macOS on Continue, once: coming back changes the choice
  /// without asking again.
  @Test(arguments: [AlertMode.adhan, .notification])
  func anAlertAsksMacOSOnce(_ mode: AlertMode) async {
    let preferences = makePreferences()
    let session = makeSession(preferences)
    await session.goOn()
    #expect(session.flow.page == .notifications)
    preferences.chooseAlertMode(mode)
    #expect(system.count(.askForNotifications) == 0, "Choosing asks nothing yet")
    await session.goOn()
    #expect(session.flow.page == .reminders)
    session.goBack()
    #expect(preferences.alertMode == mode, "Back keeps the choice")
    await session.goOn()
    preferences.chooseAlertMode(.silent)
    session.goBack()
    preferences.chooseAlertMode(.adhan)
    await session.goOn()
    #expect(session.flow.page == .reminders)
    #expect(system.count(.askForNotifications) == 1)
  }

  /// Silent asks macOS for nothing, and a later Adhan does.
  @Test func silentAsksForNothing() async {
    let preferences = makePreferences()
    let session = makeSession(preferences)
    await session.goOn()
    preferences.chooseAlertMode(.silent)
    await session.goOn()
    #expect(session.flow.page == .reminders)
    #expect(system.count(.askForNotifications) == 0)
    #expect(!session.choseAlert)
    #expect(!preferences.notificationPromptDeferred, "Silent isn't Not Now")
    session.goBack()
    preferences.chooseAlertMode(.adhan)
    await session.goOn()
    #expect(system.count(.askForNotifications) == 1)
    #expect(session.choseAlert)
  }

  /// Not Now on Welcome asks for nothing and is kept, as the alerts are.
  @Test func notNowIsKeptOnContinue() async {
    let preferences = makePreferences()
    let session = makeSession(preferences)
    session.flow.defersNotifications = true
    #expect(!preferences.notificationPromptDeferred)
    await session.goOn()
    #expect(session.flow.page == .reminders)
    #expect(preferences.notificationPromptDeferred)
    #expect(preferences.notificationSettings == PrayerNotificationConfig.initialSettings)
    #expect(!session.choseAlert)
    session.goBack()
    session.flow.defersNotifications = false
    await session.goOn()
    #expect(session.flow.page == .notifications)
    #expect(!preferences.notificationPromptDeferred, "Taken back, Salah may ask")
    #expect(system.count(.askForNotifications) == 0)
  }

  /// When macOS can't be asked, the page says so and stays. Continue tries again, Back
  /// leaves, and Not Now goes on without.
  @Test func aFailedRequestStaysOnThePage() async {
    system.answersNotifications = false
    let preferences = makePreferences()
    let session = makeSession(preferences)
    await session.goOn()
    await session.goOn()
    #expect(session.flow.page == .notifications)
    #expect(session.requestFailed)
    await session.goOn()
    #expect(system.count(.askForNotifications) == 2)
    session.goBack()
    #expect(!session.requestFailed)
    await session.goOn()
    await session.goOn()
    #expect(session.requestFailed)
    session.skipNotifications()
    #expect(session.flow.page == .reminders)
    #expect(!session.requestFailed)
    #expect(preferences.notificationPromptDeferred)
  }

  /// Silent needs nothing from macOS, so it goes on after a failed request too. Not Now stays
  /// behind with the page it belongs to, and nothing counts as put off.
  @Test func silentGoesOnAfterAFailedRequest() async {
    system.answersNotifications = false
    let preferences = makePreferences()
    let session = makeSession(preferences)
    await session.goOn()
    await session.goOn()
    #expect(session.requestFailed)
    preferences.chooseAlertMode(.silent)
    await session.goOn()
    #expect(session.flow.page == .reminders)
    #expect(!session.requestFailed)
    #expect(!preferences.notificationPromptDeferred)
    #expect(system.count(.askForNotifications) == 1)
  }

  /// While macOS asks, the welcome waits: nothing asks twice or changes the page.
  @Test func nothingMovesWhileMacOSIsAsking() async {
    let answer = AsyncStream<Bool>.makeStream()
    var asked = 0
    let preferences = makePreferences()
    let session = OnboardingSession(
      flow: OnboardingFlow(asksForLocation: false, asksForNotifications: true, setsUp: true),
      preferences: preferences, askForLocation: { true },
      askForNotifications: {
        asked += 1
        for await isAnswered in answer.stream { return isAnswered }
        return false
      },
      chooseCity: {}, finish: { _ in })
    await session.goOn()
    let asking = Task { await session.goOn() }
    for _ in 0..<1_000 where !session.isAsking { await Task.yield() }
    #expect(session.isAsking)
    // Its own task: a press that did ask again would wait for an answer of its own.
    let again = Task { await session.goOn() }
    for _ in 0..<20 { await Task.yield() }
    session.goBack()
    #expect(session.flow.page == .notifications)
    #expect(asked == 1)
    answer.continuation.yield(true)
    answer.continuation.finish()
    await asking.value
    await again.value
    #expect(!session.isAsking)
    #expect(session.flow.page == .reminders)
  }

  // MARK: - The end

  /// An update that still has something to ask ends after the question, as it did before.
  @Test func anUpdateEndsAfterTheQuestions() async {
    let preferences = makePreferences()
    preferences.findMakkah()
    let session = makeSession(preferences, location: false, setsUp: false)
    await session.goOn()
    await session.goOn()
    #expect(system.calls == [.askForNotifications, .finish(.today)])
  }

  /// A welcome that closed after Choose a City… still has the city to choose at its end.
  @Test func aCityLeftOverFromAnEarlierWelcomeIsStillToChoose() async {
    let preferences = makePreferences()
    preferences.useCurrentLocation = false
    let session = makeSession(preferences, location: false, notifications: false)
    #expect(session.needsCity)
    #expect(session.display(at: Fixture.date(13, 19)) == nil, "No times for a default place")
    await finish(session)
    #expect(system.calls == [.finish(.location)])
  }

  /// Ready shows the next prayer as soon as there's a place, and nothing until then.
  @Test func readyShowsTheNextPrayerOfThePlace() async {
    let preferences = makePreferences()
    let session = makeSession(preferences)
    session.flow.useCurrentLocation = true
    await session.goOn()
    #expect(!session.hasPlace)
    #expect(session.display(at: Fixture.date(13, 19)) == nil)
    preferences.findMakkah()
    let next = session.display(at: Fixture.date(13, 19))?.prayerState?.nextPrayer
    #expect(next?.kind == .asr)
    #expect(next?.time == Fixture.time(.asr))
  }

  // MARK: - Calculation

  /// Without a place there's no method to name: the row is the setting itself.
  @Test func withoutAPlaceTheSuggestionIsTheSetting() {
    let preferences = makePreferences()
    let session = makeSession(preferences)
    #expect(session.suggestedMethod == nil)
    #expect(session.usesSuggestion)
    session.useOtherMethod()
    #expect(!session.usesSuggestion)
    #expect(!preferences.autoDetectMethod)
    #expect(preferences.methodPreference == .muslimWorldLeague)
    session.useSuggestion()
    #expect(session.usesSuggestion)
    #expect(preferences.autoDetectMethod)
  }

  /// The suggested method follows the place; another one is a choice of its own, as in the
  /// Calculation pane, and stays on offer when the person goes back to the suggestion.
  @Test func aMethodIsChosenAsInTheCalculationPane() {
    let preferences = makePreferences()
    preferences.findMakkah()
    let session = makeSession(preferences)
    #expect(session.suggestedMethod == .ummAlQura)
    #expect(session.usesSuggestion)
    #expect(session.otherMethod == .muslimWorldLeague)

    session.useOtherMethod()
    #expect(preferences.methodPreference == .muslimWorldLeague)
    #expect(!preferences.autoDetectMethod)
    #expect(session.otherMethod == .muslimWorldLeague)

    preferences.chooseMethod(.egyptian)
    #expect(session.otherMethod == .egyptian, "The sheet's choice shows in the row")
    session.useSuggestion()
    #expect(preferences.methodPreference == .ummAlQura)
    #expect(preferences.autoDetectMethod)
    #expect(session.otherMethod == .egyptian)
    session.useOtherMethod()
    #expect(preferences.methodPreference == .egyptian)
  }

  /// The two rows never offer the same method, wherever the person is.
  @Test(arguments: ["SA", "US", "EG", "TR", "GB", "PK", "ID", "MY", "IR", "FR", "BD"])
  func theOtherMethodIsNeverTheSuggestedOne(_ country: String) {
    let preferences = makePreferences()
    preferences.findMakkah(country: country)
    let session = makeSession(preferences)
    #expect(session.otherMethod != session.suggestedMethod, "\(country)")
    session.useOtherMethod()
    #expect(session.otherMethod != session.suggestedMethod, "\(country)")
    session.useSuggestion()
    #expect(session.otherMethod != session.suggestedMethod, "\(country)")
  }

  // MARK: - Settings

  /// What the pages save is there at the next launch, where Settings reads it.
  @Test func theChoicesAreSavedAsTheyAreMade() {
    let preferences = makePreferences()
    preferences.findMakkah()
    let session = makeSession(preferences)
    preferences.chooseAlertMode(.notification)
    session.useOtherMethod()
    let next = makePreferences()
    #expect(next.alertMode == .notification)
    #expect(next.methodPreference == .muslimWorldLeague)
    #expect(!next.autoDetectMethod)
    #expect(next.firstWelcomePending, "Unfinished, it comes up again")
  }
}

/// What happens at prayer time, chosen once for every prayer.
@MainActor
@Suite("Alert mode")
struct AlertModeTests {
  init() { TestEnvironment.configure() }

  private let scratch = ScratchDefaults()

  /// A fresh install has the adhan chosen, and choosing it changes nothing.
  @Test func adhanIsWhatAFreshInstallHas() {
    let preferences = Preferences(defaults: scratch.defaults)
    #expect(preferences.notificationSettings == PrayerNotificationConfig.initialSettings)
    #expect(preferences.alertMode == .adhan)
    preferences.chooseAlertMode(.adhan)
    #expect(preferences.notificationSettings == PrayerNotificationConfig.initialSettings)
  }

  /// Each mode, prayer by prayer: the five prayers alert and Sunrise doesn't.
  @Test func eachModeSetsEveryPrayer() {
    let preferences = Preferences(defaults: scratch.defaults)
    for mode in AlertMode.allCases {
      preferences.chooseAlertMode(mode)
      #expect(preferences.alertMode == mode)
      #expect(preferences.hasAlerts == (mode != .silent))
      for prayer in PrayerKind.allCases {
        let config = preferences.config(for: prayer)
        #expect(
          config.alertEnabled == (mode != .silent && prayer != .sunrise), "\(mode) \(prayer)")
        #expect(!config.preReminderEnabled && !config.postReminderEnabled, "\(mode) \(prayer)")
        guard config.alertEnabled else { continue }
        #expect(
          config.alertSound
            == (mode == .adhan
              ? PrayerNotificationConfig.defaultConfig(for: prayer).alertSound : .system),
          "\(mode) \(prayer)")
      }
    }
  }

  /// Silent and back again gives the alerts of a fresh install.
  @Test func silentCanBeTakenBack() {
    let preferences = Preferences(defaults: scratch.defaults)
    preferences.chooseAlertMode(.notification)
    preferences.chooseAlertMode(.silent)
    preferences.chooseAlertMode(.adhan)
    #expect(preferences.notificationSettings == PrayerNotificationConfig.initialSettings)
  }

  /// Silent turns reminders off too; their minutes and sounds stay for later. The other
  /// modes leave them on.
  @Test func remindersKeepTheirMinutesAndSounds() {
    let preferences = Preferences(defaults: scratch.defaults)
    var config = preferences.config(for: .asr)
    config.preReminderEnabled = true
    config.preReminderOffset = 25
    config.postReminderEnabled = true
    config.postReminderOffset = 15
    preferences.notificationSettings[PrayerKind.asr.settingsKey] = config

    preferences.chooseAlertMode(.notification)
    #expect(preferences.alertMode == .notification, "A reminder of one's own is no other mode")
    #expect(preferences.config(for: .asr).preReminderEnabled)
    #expect(
      preferences.config(for: .asr).preReminderSound == .system,
      "No adhan plays before a prayer for somebody who chose none")

    preferences.chooseAlertMode(.silent)
    let silent = preferences.config(for: .asr)
    #expect(!silent.preReminderEnabled && !silent.postReminderEnabled)
    #expect(silent.preReminderOffset == 25 && silent.postReminderOffset == 15)
    #expect(!preferences.hasAlerts)
  }

  /// Friday's own settings follow Dhuhr's while they replace them.
  @Test func jumuahFollowsTheMode() {
    let preferences = Preferences(defaults: scratch.defaults)
    preferences.jumuahOverrideEnabled = true
    for mode in AlertMode.allCases {
      preferences.chooseAlertMode(mode)
      #expect(preferences.alertMode == mode)
      #expect(preferences.jumuahConfig.alertEnabled == (mode != .silent))
    }
    preferences.chooseAlertMode(.adhan)
    #expect(preferences.jumuahConfig.alertSound == preferences.config(for: .dhuhr).alertSound)
  }

  /// Alerts set prayer by prayer are no mode: no row has the checkmark.
  @Test func aMixOfOnesOwnIsNoMode() {
    let preferences = Preferences(defaults: scratch.defaults)
    preferences.notificationSettings[PrayerKind.isha.settingsKey]?.alertEnabled = false
    #expect(preferences.alertMode == nil)
    #expect(preferences.hasAlerts)
    preferences.chooseAlertMode(.adhan)
    #expect(preferences.alertMode == .adhan)
  }
}
