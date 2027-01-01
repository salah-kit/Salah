import Foundation
import SalahCore

extension SalahPlayback {
  /// What the prayer-alert controller's state shows the widget: an alert's sound or the
  /// du'a after it. Nothing for idle, or for a sound previewed in Settings.
  init?(_ state: AudioPlaybackState) {
    guard case .playing(let context) = state,
      context.source == .prayerAlert || context.source == .dua,
      let event = context.event, let slot = context.slot
    else { return nil }
    self.init(
      event: event, slot: Slot(slot), isDua: context.source == .dua,
      offsetMinutes: context.prayerAlertOffsetMinutes)
  }
}

/// What the Mac app's screens are drawn from. The app's own is `PrayerManager`. A test brings
/// another one, because that one looks for the location and writes the widget's settings.
protocol SalahDisplaySource {
  var settings: SalahSettings { get }
  var schedule: PrayerSchedule { get }
  var audioPlaybackController: AudioPlaybackController { get }
}

extension SalahDisplaySource {
  /// What a surface shows at `now`: the current settings, the schedule's state then, what's
  /// playing and whether the du'a follows it.
  func display(at now: Date) -> SalahDisplay {
    SalahDisplay(
      date: now, settings: settings, schedule: schedule,
      playback: SalahPlayback(audioPlaybackController.state),
      hasQueuedDua: audioPlaybackController.hasQueuedDua)
  }
}

extension SalahPlayback.Slot {
  init(_ slot: PrayerNotificationSoundSlot) {
    switch slot {
    case .alert: self = .alert
    case .preReminder: self = .preReminder
    case .postReminder: self = .postReminder
    }
  }
}
