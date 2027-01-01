import AppIntents

/// An action for Shortcuts. A daily automation with it renews the alerts on a phone where iOS
/// never runs Salah by itself, and nobody has to do anything for that.
struct IOSRenewAlertsIntent: AppIntent {
  static var title: LocalizedStringResource { "Renew prayer alerts" }
  static var description: IntentDescription {
    "Schedules the alerts of the next days without opening Salah."
  }

  func perform() async throws -> some IntentResult {
    if let preferences = try IOSSharedPreferencesStore.live.load() {
      await IOSNotificationService.refreshFromPreferences(preferences)
    }
    return .result()
  }
}
