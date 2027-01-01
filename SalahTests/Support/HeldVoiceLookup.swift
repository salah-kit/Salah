import AVFoundation
import Foundation
import Testing
import os

/// Keeps the system's voice lookup waiting, as its service can for minutes
/// (https://github.com/salah-kit/Salah/issues/101), and notes what is spoken.
///
/// It takes the place of the system's own methods, so it sees every lookup by language and every
/// speech in the test's process, whichever code makes them. A lookup that holds up the main
/// thread goes on after a second: the test then fails on `mainThreadLookups` instead of hanging.
///
/// The voices it finds are empty ones, which the synthesizer speaks with for half a second or
/// so. The system has each method only once, so the tests that use this run one at a time.
nonisolated final class HeldVoiceLookup: @unchecked Sendable {
  private typealias Lookup = @convention(block) (AnyObject, NSString?) -> AVSpeechSynthesisVoice?
  private typealias Speak = @convention(block) (AVSpeechSynthesizer, AVSpeechUtterance) -> Void
  private typealias Silence = @convention(block) (AVSpeechSynthesizer, AVSpeechBoundary) -> Bool

  private static let isTaken = OSAllocatedUnfairLock(initialState: false)
  private let waiting = DispatchGroup()
  /// Guards the values below.
  private let lock = NSLock()
  private var heldUpMainThread = 0
  private var asked: [String] = []
  /// Who asked. Each search for a voice has a thread of its own, and asks there once more when
  /// the first language has no voice.
  private var searches: [Thread] = []
  private var speakers: [AVSpeechSynthesizer] = []
  private var requests: [String] = []
  private var isAnswered = false
  private var originals: [(method: Method, body: IMP)] = []

  /// How many lookups held up the main thread.
  var mainThreadLookups: Int { lock.withLock { heldUpMainThread } }
  /// The languages a voice was looked up for, in order.
  var languages: [String] { lock.withLock { asked } }
  /// What the synthesizers were asked for, in order: "speak", or to "stop" that speech.
  var speech: [String] { lock.withLock { requests } }

  /// From now on lookups wait, the first `holds` of them. In the end only `voices` have one.
  init(voices: Set<String> = ["ar-SA", "ar"], holds: Int = .max) throws {
    let isFree = Self.isTaken.withLock { isTaken in
      defer { isTaken = true }
      return !isTaken
    }
    try #require(isFree, "Another test holds the lookup. Serialize the two.")
    let findVoice = try #require(
      class_getClassMethod(
        AVSpeechSynthesisVoice.self, NSSelectorFromString("voiceWithLanguage:")))
    waiting.enter()
    let lookup: Lookup = { [self] _, language in
      let language = language as String? ?? ""
      let onMainThread = Thread.isMainThread
      let isHeld = lock.withLock {
        asked.append(language)
        searches.append(.current)
        if onMainThread { heldUpMainThread += 1 }
        return asked.count <= holds
      }
      if onMainThread { Thread.sleep(forTimeInterval: 1) } else if isHeld { waiting.wait() }
      return voices.contains(language) ? AVSpeechSynthesisVoice() : nil
    }
    replace(findVoice, with: lookup)
    try noteSpeech()
  }

  /// The synthesizers still do what they're asked for.
  private func noteSpeech() throws {
    let speaking = #selector(AVSpeechSynthesizer.speak(_:))
    let speak = try #require(class_getInstanceMethod(AVSpeechSynthesizer.self, speaking))
    let speakNow = unsafeBitCast(
      method_getImplementation(speak),
      to: (@convention(c) (AVSpeechSynthesizer, Selector, AVSpeechUtterance) -> Void).self)
    let noteAndSpeak: Speak = { [self] synthesizer, utterance in
      let hasDelegate = synthesizer.delegate != nil
      lock.withLock {
        speakers.append(synthesizer)
        requests.append(hasDelegate ? "speak" : "speak, and nobody notices the end")
      }
      speakNow(synthesizer, speaking, utterance)
    }
    replace(speak, with: noteAndSpeak)

    let stopping = #selector(AVSpeechSynthesizer.stopSpeaking(at:))
    let stop = try #require(class_getInstanceMethod(AVSpeechSynthesizer.self, stopping))
    let stopNow = unsafeBitCast(
      method_getImplementation(stop),
      to: (@convention(c) (AVSpeechSynthesizer, Selector, AVSpeechBoundary) -> Bool).self)
    let noteAndStop: Silence = { [self] synthesizer, boundary in
      // An earlier test's synthesizer can still be stopped now. That's none of this test's.
      lock.withLock { if speakers.contains(synthesizer) { requests.append("stop") } }
      return stopNow(synthesizer, stopping, boundary)
    }
    replace(stop, with: noteAndStop)
  }

  private func replace(_ method: Method, with block: Any) {
    let body = method_setImplementation(method, imp_implementationWithBlock(block))
    lock.withLock { originals.append((method, body)) }
  }

  /// Answers the lookups that wait, and from now on every other one at once.
  func answer() {
    let isFirst = lock.withLock {
      defer { isAnswered = true }
      return !isAnswered
    }
    if isFirst { waiting.leave() }
  }

  /// Answers, and gives whoever asked time to act on it. On a busy machine that time can be too
  /// short, so wait with `eventually` for what has to come. What must not come is checked once
  /// after this: a wait for it to be gone would be over before it could appear.
  func answerAndSettle() async throws {
    answer()
    // The app asks only once the test waits. So there has to be a search before it can be over.
    #expect(
      await eventually { lock.withLock { !searches.isEmpty && searches.allSatisfy(\.isFinished) } })
    try await Task.sleep(for: .milliseconds(200))
  }

  /// Answers, and gives the system its own methods back.
  func end() {
    answer()
    let originals = lock.withLock {
      defer {
        self.originals = []
        // The system crashes when a synthesizer outlives a delegate it still has.
        speakers = []
      }
      return self.originals
    }
    guard !originals.isEmpty else { return }
    for (method, body) in originals { method_setImplementation(method, body) }
    Self.isTaken.withLock { $0 = false }
  }
}

/// How far a playback is when something cuts it short.
nonisolated enum DuaMoment: CaseIterable {
  /// The adhan plays, and nobody knows yet whether its du'a follows.
  case beforeTheAnswer
  /// The adhan has ended, and its du'a still waits for a voice.
  case inTheSilence
  /// The adhan plays, and its du'a follows.
  case onceTheVoiceIsFound
}

nonisolated extension SpeechVoice {
  /// A voice nobody had to look up.
  static let standIn = SpeechVoice(AVSpeechSynthesisVoice())
}

/// Waits until `condition` holds, as long as `limit` at most, and returns whether it does.
///
/// A lookup that waits can't be cancelled, so a test that awaits one itself hangs when it's
/// never answered. With this it fails.
@MainActor
func eventually(within limit: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
  for _ in 0..<Int(limit / .milliseconds(10)) {
    if condition() { return true }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return condition()
}
