import AVFoundation
import Foundation

/// Starts and ends the audio session, ending it off the main actor.
///
/// Deactivating the session waits for the system's audio to settle, which has taken seconds.
/// Stop asks for the ending and returns at once; the session ends on a queue of its own. A
/// start and an ending never overlap, so playback is never left without its session: a start
/// waits out an ending already under way, and an ending asked for before a start is dropped.
nonisolated final class IOSAudioSessionGate: Sendable {
  static let system = IOSAudioSessionGate(
    setActive: { active in
      try AVAudioSession.sharedInstance().setActive(
        active, options: active ? [] : .notifyOthersOnDeactivation)
    },
    later: { work in queue.async(execute: work) })

  private static let queue = DispatchQueue(label: "com.omarkhaled.salah.audio-session")
  private let setActive: @Sendable (Bool) throws -> Void
  private let later: @Sendable (@escaping @Sendable () -> Void) -> Void
  /// Guards the count only, so asking for an ending never waits.
  private let count = NSLock()
  /// Held while the session changes.
  private let session = NSLock()
  nonisolated(unsafe) private var activations = 0
  nonisolated(unsafe) private var isActive = false

  init(
    setActive: @escaping @Sendable (Bool) throws -> Void,
    later: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
  ) {
    self.setActive = setActive
    self.later = later
  }

  func activate() throws {
    count.withLock { activations += 1 }
    try session.withLock {
      try setActive(true)
      isActive = true
    }
  }

  func deactivateLater() {
    let seen = count.withLock { activations }
    later { [self] in
      session.withLock {
        guard isActive, count.withLock({ activations }) == seen else { return }
        isActive = false
        try? setActive(false)
      }
    }
  }
}
