import SalahCore

/// What happens at prayer time, chosen once for every prayer in the welcome, as on the
/// iPhone. It isn't stored: the alert settings of the Notifications pane are the choice.
enum AlertMode: String, CaseIterable {
  /// The adhan at each prayer, the Fajr adhan at Fajr: what Salah starts with.
  case adhan
  /// A notification with the system's usual sound.
  case notification
  /// No alerts or reminders at all.
  case silent

  var symbol: String {
    switch self {
    case .adhan: "speaker.wave.2.fill"
    case .notification: "bell.fill"
    case .silent: "bell.slash.fill"
    }
  }
}

extension Preferences {
  /// The mode every prayer's alerts amount to, or `nil` when they're a mix of the person's
  /// own. Reminders don't count, except that Silent has none.
  var alertMode: AlertMode? {
    AlertMode.allCases.first { mode in
      alertConfigs.allSatisfy { prayer, config in config.amounts(to: mode, for: prayer) }
    }
  }

  /// Sets what happens at prayer time for every prayer. Adhan and Notification alert at the
  /// prayers that do on a fresh install; Silent turns every alert and reminder off. Minutes
  /// and reminder sounds stay as they were, for when the person turns one back on.
  func chooseAlertMode(_ mode: AlertMode) {
    var settings = notificationSettings
    for prayer in PrayerKind.allCases {
      settings[prayer.settingsKey] = config(for: prayer).applying(mode, for: prayer)
    }
    settings[PrayerKind.jumuahSettingsKey] =
      settings[PrayerKind.jumuahSettingsKey]?.applying(mode, for: .dhuhr)
    notificationSettings = settings
  }

  /// Whether any prayer alerts or reminds, so there's something to ask macOS for.
  var hasAlerts: Bool {
    alertConfigs.contains { _, config in
      config.alertEnabled || config.preReminderEnabled || config.postReminderEnabled
    }
  }

  /// The settings in use, Friday's own among them while they replace Dhuhr's.
  private var alertConfigs: [(PrayerKind, PrayerNotificationConfig)] {
    PrayerKind.allCases.map { ($0, config(for: $0)) }
      + (jumuahOverrideEnabled ? [(.dhuhr, jumuahConfig)] : [])
  }
}

extension PrayerNotificationConfig {
  private static func initial(for prayer: PrayerKind) -> PrayerNotificationConfig {
    initialSettings[prayer.settingsKey] ?? defaultConfig(for: prayer)
  }

  fileprivate func applying(_ mode: AlertMode, for prayer: PrayerKind) -> PrayerNotificationConfig {
    var config = self
    let initial = Self.initial(for: prayer)
    switch mode {
    case .adhan, .notification:
      config.alertEnabled = initial.alertEnabled
      config.alertSound = mode == .adhan ? initial.alertSound : .system
      // A before-reminder starts out with the prayer's own sound. It keeps following it, so
      // that no adhan plays before a prayer once the person chose none.
      if preReminderSound == alertSound { config.preReminderSound = config.alertSound }
    case .silent:
      config.alertEnabled = false
      config.preReminderEnabled = false
      config.postReminderEnabled = false
    }
    return config
  }

  fileprivate func amounts(to mode: AlertMode, for prayer: PrayerKind) -> Bool {
    let initial = Self.initial(for: prayer)
    return switch mode {
    case .adhan:
      alertEnabled == initial.alertEnabled && (!alertEnabled || alertSound == initial.alertSound)
    case .notification:
      alertEnabled == initial.alertEnabled && (!alertEnabled || alertSound == .system)
    case .silent:
      !alertEnabled && !preReminderEnabled && !postReminderEnabled
    }
  }
}
