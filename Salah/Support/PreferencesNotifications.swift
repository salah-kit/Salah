import Foundation

extension Notification.Name {
  static let salahAudioPlaybackStateDidChange =
    Notification.Name("salahAudioPlaybackStateDidChange")
}

/// What a preference change requires downstream. Each state-affecting preference
/// declares its effects in `Preferences` (right where it persists), so the
/// "does this need a refresh?" decision lives with the data instead of in
/// whichever view happens to toggle it - adding a setting can no longer silently
/// skip a refresh.
nonisolated struct PreferenceRefresh: OptionSet, Sendable {
  let rawValue: Int

  /// Re-render the widget snapshot + menu bar only (no recompute): menu-bar
  /// format, location label, hijri offset, widget theme.
  static let display = PreferenceRefresh(rawValue: 1 << 0)
  /// Recompute prayer times (calc method / madhab / angles / adjustments /
  /// location / time zone) and reschedule notifications. Implies `display`.
  static let prayerTimes = PreferenceRefresh(rawValue: 1 << 1)
  /// Apply volume / du'ā' / silent to the live audio player.
  static let audioRuntime = PreferenceRefresh(rawValue: 1 << 2)
  /// Language changed: re-geocode the city label in the new locale. Implies
  /// `display` (every widget/menu string is rebuilt from the new language).
  static let localization = PreferenceRefresh(rawValue: 1 << 3)

  /// Reconcile the location sensor with the current automatic-location setting.
  static let locationMode = PreferenceRefresh(rawValue: 1 << 4)

  private static let name = Notification.Name("salahPreferencesDidChange")
  private static let effectsKey = "effects"

  /// A permission reply can request a refresh on any executor, without reading preferences.
  func post(to center: NotificationCenter = .default) {
    center.post(name: Self.name, object: nil, userInfo: [Self.effectsKey: rawValue])
  }

  /// Every consumer receives the same effects synchronously on the main actor.
  static func observe(
    in center: NotificationCenter = .default,
    _ receive: @escaping @MainActor @Sendable (Self) -> Void
  ) -> NSObjectProtocol {
    center.addObserver(forName: name, object: nil, queue: .main) { note in
      guard let raw = note.userInfo?[effectsKey] as? Int else { return }
      MainActor.assumeIsolated { receive(Self(rawValue: raw)) }
    }
  }
}
