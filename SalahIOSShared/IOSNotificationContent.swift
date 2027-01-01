import Foundation
import SalahAlerts
import SalahCore
@preconcurrency import UserNotifications

/// What a prayer's alert settings ask for, in the app and its widget extension.
nonisolated enum IOSNotificationPolicy {
  /// - Parameter hasClip: Whether a sound's notification clip is ready.
  static func settings(
    for subject: AlertSubject, preferences: IOSPreferences, hasClip: (String) -> Bool
  ) -> AlertSettings {
    let value = preferences.alerts(for: subject.prayer, observance: subject.observance).normalized()
    func sound(_ sound: IOSSound) -> AlertSound {
      IOSNotificationClip.sound(for: sound, muted: preferences.muteSounds, hasClip: hasClip)
    }
    return AlertSettings(
      atTime: value.atTime,
      before: value.beforeEnabled ? .seconds(value.beforeMinutes * 60) : nil,
      after: value.afterEnabled ? .seconds(value.afterMinutes * 60) : nil,
      sound: sound(value.sound),
      beforeSound: sound(value.beforeSound),
      afterSound: sound(value.afterSound))
  }
}

/// The words of Salah's notifications, in the app's language.
nonisolated struct IOSPrayerNotificationContent: Sendable {
  /// The category of everything Salah sends, whose alerts tell Salah when one is cleared.
  static let category = "salah.prayer"
  static var categories: Set<UNNotificationCategory> {
    [
      UNNotificationCategory(
        identifier: category, actions: [], intentIdentifiers: [], options: .customDismissAction)
    ]
  }

  let locale: Locale
  let locationName: String
  let timeZone: TimeZone

  /// - Parameter systemLanguage: The language of a person who follows the device's. The widget
  ///   extension knows one chosen for Salah in the Settings app only from what the app published.
  init(preferences: IOSPreferences, systemLanguage: String? = Locale.preferredLanguages.first) {
    let locale =
      preferences.language == .system
      ? AppLanguage.resolvedSystemLocale(
        preferredLanguage: systemLanguage, base: .autoupdatingCurrent)
      : preferences.language.locale
    self.locale = locale
    locationName =
      preferences.placeName(languageCode: locale.language.languageCode?.identifier ?? "en") ?? ""
    timeZone = preferences.location?.timeZone ?? .current
  }

  func make(_ alert: PlannedAlert) -> UNMutableNotificationContent {
    let names = PrayerNames(locale: locale)
    let name = names.name(of: alert.event)
    let time = DateFormatter()
    time.locale = locale
    time.timeZone = timeZone
    time.dateStyle = .none
    time.timeStyle = .short
    let minutes = Int(abs(alert.fireDate.timeIntervalSince(alert.event.time) / 60).rounded())
    let isArabic = locale.language.languageCode?.identifier == "ar"
    let content = UNMutableNotificationContent()
    content.title = name
    content.subtitle = locationName
    switch alert.kind {
    case .atTime:
      content.body = IOSL10n.format(
        "It’s time for %@ (%@).", arabic: "حان وقت %@ (%@).", locale: locale,
        arguments: name, time.string(from: alert.event.time))
    case .before:
      // Arabic's noun follows the count ("دقيقتين", "٣ دقائق"), which `%lld` can't vary.
      content.body =
        isArabic
        ? String(
          format: "يحين وقت %@ بعد %@، الساعة %@.", name,
          IOSL10n.arabicMinutes(minutes, locale: locale), time.string(from: alert.event.time))
        : IOSL10n.format(
          "%@ in %lld minutes, at %@.", locale: locale,
          arguments: name, minutes, time.string(from: alert.event.time))
    case .after:
      content.body =
        isArabic
        ? String(format: "دخل وقت %@ منذ %@.", name, IOSL10n.arabicMinutes(minutes, locale: locale))
        : IOSL10n.format(
          "%@ began %lld minutes ago.", locale: locale, arguments: name, minutes)
    }
    content.sound = alert.sound.notificationSound
    content.categoryIdentifier = Self.category
    content.threadIdentifier = "salah.prayers.\(alert.event.scheduleDay)"
    content.userInfo = [
      "prayer": alert.event.kind.rawValue, "kind": alert.kind.rawValue,
      "owningDay": alert.event.scheduleDay.description, "offsetMinutes": minutes,
    ]
    content.interruptionLevel = alert.kind == .atTime ? .timeSensitive : .active
    content.relevanceScore = alert.kind == .atTime ? 1 : 0.5
    return content
  }

  /// The request to open Salah before its alerts run out (`IOSLastCall`).
  func lastCall(muted: Bool) -> UNMutableNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = IOSL10n.text(
      "Your prayer alerts are about to stop", arabic: "تنبيهات الصلاة على وشك التوقف",
      locale: locale)
    content.body = IOSL10n.text(
      "Open Salah to keep them coming.", arabic: "افتح تطبيق صلاة لتستمر.", locale: locale)
    content.sound = muted ? nil : .default
    content.categoryIdentifier = Self.category
    content.interruptionLevel = .timeSensitive
    content.relevanceScore = 1
    return content
  }
}
