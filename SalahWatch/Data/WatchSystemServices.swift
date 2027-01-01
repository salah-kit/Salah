import Foundation
import SalahWidgets
@preconcurrency import UserNotifications
import WidgetKit

/// Publishes the settings the complications read: the mirror of the preferences, in the
/// watch's own App Group, which the complications' timelines are calculated from.
@MainActor
struct WatchComplicationPublisher {
  var value: SharedValue<SalahSettings> = .settings
  /// Whether a complication has run out. It's true for two openings of Salah each time one did,
  /// because watchOS can stop the first reload.
  var claimRunOut: () -> Bool = { SalahWidgetRunOut().claim() }
  var reload: (_ kind: String) -> Void = { WidgetCenter.shared.reloadTimelines(ofKind: $0) }

  /// Saves the mirror and reloads the complications when a change shows on them. Before the
  /// iPhone sends any preferences there's no mirror, and the complications ask for the iPhone.
  ///
  /// Without such a change they reload only once one has run out, since that one asks the person
  /// to open Salah. So only the publication `afterOpening` looks for one. watchOS can turn down what
  /// Salah asks for in the background, and the complication would go on asking.
  @discardableResult
  func publish(
    _ settings: SalahSettings?, afterOpening: Bool = false, at now: Date = .now
  ) throws -> Bool {
    let published = value.load()
    let changed = try value.save(settings)
    let looksTheSame =
      if let published, let settings {
        published.looksTheSame(as: settings, at: now)
      } else {
        !changed
      }
    let hasRunOut = afterOpening && claimRunOut()
    if !looksTheSame || hasRunOut { reload(WatchComplicationKind.prayer) }
    return changed
  }
}

/// The iPhone's alerts reach the watch on their own, and the watch schedules none of its own.
/// When one arrives while Salah is the frontmost app, watchOS asks Salah how to present it:
/// as anywhere else, unless the watch is already playing that prayer's adhan.
final class WatchNotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
  /// Whether an adhan plays now, read on the main actor.
  private let isPlaying: @MainActor () -> Bool

  init(isPlaying: @escaping @MainActor () -> Bool) {
    self.isPlaying = isPlaying
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    await MainActor.run { isPlaying() } ? [.list] : [.banner, .list, .sound]
  }
}
