import AppKit
import Foundation

extension OnboardingSession {
  /// A welcome over settings of its own, whose questions answer themselves: macOS allows the
  /// location, which is in Makkah, and the notifications unless it can't be asked.
  static func answered(
    _ preferences: Preferences, language: AppLanguage = .english, usesCurrentLocation: Bool = true,
    answersNotifications: Bool = true
  ) -> OnboardingSession {
    preferences.appLanguage = language
    var flow = OnboardingFlow(asksForLocation: true, asksForNotifications: true, setsUp: true)
    flow.useCurrentLocation = usesCurrentLocation
    return OnboardingSession(
      flow: flow, preferences: preferences,
      askForLocation: {
        preferences.useCurrentLocation = true
        preferences.findMakkah()
        return true
      },
      askForNotifications: { answersNotifications },
      chooseCity: { preferences.useCurrentLocation = false }, finish: { _ in })
  }
}

extension Preferences {
  /// The place macOS finds for the fixtures' time zone, or another country's suggestions.
  func findMakkah(country: String = "SA") {
    updateLocation(
      latitude: 21.4225, longitude: 39.8262, city: "Makkah", state: "Makkah Province",
      country: country,
      countryName: appLanguage.locale.localizedString(forRegionCode: country) ?? country,
      timeZone: "Asia/Riyadh")
  }
}

extension OnboardingPresenter {
  /// A presenter over a store of its own, for a macOS that still has to ask or not.
  static func make(
    _ preferences: Preferences, defaults: UserDefaults, locationUndetermined: Bool,
    notificationsUndetermined: Bool, presence: PresenceCounter = PresenceCounter()
  ) -> OnboardingPresenter {
    let coordinator = AppWindowCoordinator(
      presence: presence, defaults: defaults, startOnboarding: { $0() })
    return OnboardingPresenter(
      preferences: preferences, coordinator: { coordinator },
      locationUndetermined: { locationUndetermined },
      notificationsUndetermined: { notificationsUndetermined })
  }
}

@MainActor
final class PresenceCounter: AppPresenceControlling {
  var presences: [AppLifecycle.Presence] = []
  var bringForwards = 0

  func setPresence(_ presence: AppLifecycle.Presence) {
    if presences.last != presence { presences.append(presence) }
  }
  func bringForward() { bringForwards += 1 }
  func terminate() {}
}

/// App Store 1.0.0 as an update finds it: every key that version saves at its first launch,
/// written out here so that a change of today's keys can't change it along.
enum AppStore100 {
  static func store(welcomeFinished: Bool) -> [String: Any] {
    [
      "salah.adjustmentAsr": 0, "salah.adjustmentDhuhr": 0, "salah.adjustmentFajr": 0,
      "salah.adjustmentIsha": 0, "salah.adjustmentMaghrib": 0, "salah.adjustmentShuruq": 0,
      "salah.alertVolume": 50, "salah.appLanguage": "system", "salah.appearance": "system",
      "salah.autoDetectHighLatitudeRule": true, "salah.autoDetectMethod": true,
      "salah.autoLocation": true, "salah.city": "Makkah", "salah.country": "SA",
      "salah.countryName": "Saudi Arabia", "salah.customFajrAngle": 18,
      "salah.customIshaAngle": 17.5, "salah.delayedIshaInRamadan": true,
      "salah.displayIcon": true, "salah.displayNextPrayer": true,
      "salah.displayNextPrayerName": 0, "salah.displayNextPrayerType": 0,
      "salah.duaEnabled": true, "salah.followsTimeOfDay": true, "salah.highLatitudeRule": 0,
      "salah.hijriOffset": 0, "salah.jumuahOverrideEnabled": false, "salah.latitude": 21.4167,
      "salah.longitude": 39.8167, "salah.madhab": 0, "salah.method": 4,
      "salah.notificationPromptDeferred": false,
      "salah.notificationSettings": try! JSONEncoder().encode(
        PrayerNotificationConfig.initialSettings),
      "salah.onboardingCompleted": welcomeFinished, "salah.silentMode": false,
      "salah.state": "Makkah", "salah.timeZone": "Asia/Riyadh",
    ]
  }
}
