import Foundation
import SalahCore

/// One showing of the welcome: where the person is in it, and what its buttons do. The
/// choices on its pages are the preferences that Settings changes, written as they're made,
/// so Back finds them as they were left. It asks macOS only through its two closures.
@Observable
final class OnboardingSession {
  let preferences: Preferences
  var flow: OnboardingFlow
  /// macOS is asking; the page waits for the answer.
  private(set) var isAsking = false
  /// macOS couldn't be asked to post notifications. The page says so and offers Not Now.
  private(set) var requestFailed = false

  /// Asks macOS for the location, and returns whether Salah may use it once it has answered.
  @ObservationIgnored private let askForLocation: () async -> Bool
  /// Asks macOS to alert, and returns whether it has answered.
  @ObservationIgnored private let askForNotifications: () async -> Bool
  /// Choose a City… on Welcome.
  @ObservationIgnored private let chooseCity: () -> Void
  /// The welcome is over; Salah's window opens on the destination.
  @ObservationIgnored private let finish: (OnboardingFlow.Destination) -> Void
  /// macOS has answered about notifications during this welcome: coming back to the page
  /// changes the choice without asking again.
  @ObservationIgnored private var notificationsAnswered = false
  /// The method last chosen instead of the suggestion, so it stays on offer beside it.
  private var lastOtherMethod: MethodPreference?

  init(
    flow: OnboardingFlow, preferences: Preferences,
    askForLocation: @escaping () async -> Bool,
    askForNotifications: @escaping () async -> Bool,
    chooseCity: @escaping () -> Void,
    finish: @escaping (OnboardingFlow.Destination) -> Void
  ) {
    self.flow = flow
    self.preferences = preferences
    self.askForLocation = askForLocation
    self.askForNotifications = askForNotifications
    self.chooseCity = chooseCity
    self.finish = finish
  }

  // MARK: - Moving

  /// Continue, or Start on the last page: keeps what the page chose, asks macOS when that
  /// choice needs it, and moves on.
  func goOn() async {
    guard !isAsking else { return }
    switch flow.page {
    case .welcome: await leaveWelcome()
    case .notifications: await leaveNotifications()
    case .reminders, .calculation, .ready: advance()
    }
  }

  /// Back: the page before, with its choice as it was left.
  func goBack() {
    guard !isAsking else { return }
    requestFailed = false
    flow.goBack()
  }

  /// Not Now, once macOS couldn't be asked: goes on without notifications.
  func skipNotifications() {
    requestFailed = false
    preferences.notificationPromptDeferred = true
    advance()
  }

  private func leaveWelcome() async {
    if flow.offersNotifications {
      preferences.notificationPromptDeferred = flow.defersNotifications
    }
    if flow.choosesCity {
      chooseCity()
    } else if flow.requestsLocation {
      isAsking = true
      // A refused location leaves a city to choose.
      flow.useCurrentLocation = await askForLocation()
      isAsking = false
      if flow.choosesCity { chooseCity() }
    }
    advance()
  }

  private func leaveNotifications() async {
    // With every alert off, as Silent leaves them, there's nothing to ask for.
    if preferences.hasAlerts, !notificationsAnswered {
      isAsking = true
      requestFailed = false
      notificationsAnswered = await askForNotifications()
      isAsking = false
      requestFailed = !notificationsAnswered
      if requestFailed { return }
    }
    advance()
  }

  private func advance() {
    guard !flow.advance() else { return }
    finish(needsCity ? .location : .today)
  }

  // MARK: - The place

  /// Whether a city is still to be chosen when the welcome ends. It's also left over from a
  /// welcome that closed after Choose a City…, before the city search opened.
  var needsCity: Bool {
    flow.choosesCity || (!flow.requestsLocation && preferences.awaitsCity)
  }

  /// Whether Salah knows a place of the person's: until then it keeps its default one, whose
  /// country and times say nothing about them.
  var hasPlace: Bool { !preferences.isDefaultPlace }

  // MARK: - Reminders

  /// Whether the person just chose an alert for prayer time, which Reminders then refers to.
  var choseAlert: Bool {
    flow.pages.contains(.notifications) && preferences.hasAlerts
  }

  // MARK: - Calculation

  /// The method Salah suggests for the place, or `nil` without one.
  var suggestedMethod: MethodPreference? { hasPlace ? preferences.suggestedMethod : nil }

  /// Whether the suggestion is in use: the suggested method itself, or, until there's a
  /// place, that Salah will follow its suggestion.
  var usesSuggestion: Bool {
    suggestedMethod.map { $0 == preferences.methodPreference } ?? preferences.autoDetectMethod
  }

  /// The method on offer beside the suggestion: the one the person chose instead, else a
  /// widely used one.
  var otherMethod: MethodPreference {
    guard usesSuggestion else { return preferences.methodPreference }
    if let lastOtherMethod, lastOtherMethod != suggestedMethod { return lastOtherMethod }
    return suggestedMethod == .muslimWorldLeague ? .northAmerica : .muslimWorldLeague
  }

  /// Follows the suggestion, now and after a move, as "Suggest from location" does.
  func useSuggestion() {
    lastOtherMethod = otherMethod
    preferences.batchUpdates {
      preferences.autoDetectMethod = true
      preferences.updateAutoDetectedSettings()
    }
  }

  func useOtherMethod() { preferences.chooseMethod(otherMethod) }

  // MARK: - Ready

  /// What Salah shows at `date`, or `nil` without a place to show it for.
  func display(at date: Date) -> SalahDisplay? {
    guard hasPlace, !needsCity else { return nil }
    let settings = preferences.mirroredSettings
    return SalahDisplay(date: date, settings: settings, schedule: settings.schedule)
  }
}

extension Preferences {
  /// Whether Salah waits for a city: it doesn't follow the location, and still keeps the
  /// place it came with.
  var awaitsCity: Bool { !useCurrentLocation && isDefaultPlace }
}
