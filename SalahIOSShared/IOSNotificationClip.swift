import Foundation
import SalahAlerts

/// The short sound files notifications play, which the app prepares in its own container.
nonisolated enum IOSNotificationClip {
  static let softToneName = "salah-soft-tone.caf"

  /// The sound a notification plays for a choice: its clip once that's ready, and the system's
  /// until then.
  static func sound(
    for sound: IOSSound, muted: Bool, hasClip: (String) -> Bool
  ) -> AlertSound {
    guard !muted, sound != .none else { return .none }
    guard let name = name(for: sound), hasClip(name) else { return .system }
    return .named(name)
  }

  /// The clip's file name; `nil` for the system's sound, for none, and for a name that isn't
  /// one of Salah's files.
  static func name(for sound: IOSSound) -> String? {
    switch sound {
    case .none, .system: nil
    case .adhan, .adhan2, .fajrAdhan: builtInFilename(for: sound).map(name(forRecording:))
    case .softTone: softToneName
    case .custom(let filename):
      isManagedFilename(filename) ? name(forRecording: filename) : nil
    }
  }

  static func name(forRecording filename: String) -> String {
    URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent + "-notification.caf"
  }

  static func isManagedFilename(_ name: String) -> Bool {
    !name.isEmpty && name == URL(fileURLWithPath: name).lastPathComponent && !name.contains("..")
      && !name.contains("/") && !name.contains("\\")
  }

  static func builtInFilename(for sound: IOSSound) -> String? {
    switch sound {
    case .adhan: "adhan-ahmed-khalaf.mp3"
    case .adhan2: "adhan-ahmed-khalaf-2.mp3"
    case .fajrAdhan: "fajr-adhan-ahmed-khalaf.mp3"
    default: nil
    }
  }
}
