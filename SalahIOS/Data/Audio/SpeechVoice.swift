import AVFoundation
import Foundation
import Observation

/// A voice the system speaks with.
///
/// The system looks voices up in a service and holds up the caller until that answers. On a
/// simulator that has taken minutes, and the app stood still, because it asked on the main
/// thread (https://github.com/salah-kit/Salah/issues/101). So `find(for:)` is the one way to a
/// voice, and no other file asks the system: `scripts/test_speech_voice_lookup.py` checks that.
nonisolated struct SpeechVoice: Sendable {
  private let voice: AVSpeechSynthesisVoice

  init(_ voice: AVSpeechSynthesisVoice) { self.voice = voice }

  /// The system's voice for a language such as `ar-SA`, or else for the language without its
  /// region. `nil` when the system has neither.
  ///
  /// Each lookup waits on a thread of its own. Swift's threads are few and shared, so waiting
  /// on one would hold up other work, and a lookup that never ends mustn't hold up the next.
  static func find(for language: String) async -> SpeechVoice? {
    await withCheckedContinuation { continuation in
      Thread.detachNewThread {
        let base = String(language.prefix { $0 != "-" && $0 != "_" })
        let voice =
          AVSpeechSynthesisVoice(language: language)
          ?? (base == language ? nil : AVSpeechSynthesisVoice(language: base))
        continuation.resume(returning: voice.map(SpeechVoice.init))
      }
    }
  }

  /// `text` in this voice, at the pace of the du'a.
  func utterance(_ text: String, volume: Float) -> AVSpeechUtterance {
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = voice
    utterance.volume = volume
    utterance.rate = 0.42
    return utterance
  }
}

/// Starts the du'a after a recording: once the recording has ended and the voice is found.
///
/// The voice is looked up while the recording plays, so nobody waits for it as a rule. Each
/// playback has a cue of its own and cancels it when it stops, so a late answer starts nothing.
@MainActor @Observable
final class DuaCue {
  typealias FindVoice = @Sendable (_ language: String) async -> SpeechVoice?

  /// The longest silence between a recording and its du'a. After that the playback ends
  /// without a du'a. It has to fit into the time iOS gives an app in the background, which is
  /// about 30 seconds.
  nonisolated static let longestSilence: Duration = .seconds(10)

  private enum State {
    case recording
    /// The voice is found, and the recording still plays.
    case ready(SpeechVoice)
    /// The recording has ended, and the voice isn't found yet.
    case silent(until: ContinuousClock.Instant)
    case over
  }

  private var state = State.recording
  private let longestSilence: Duration
  private let decide: (SpeechVoice?) -> Void
  /// The silence after the recording, while it lasts.
  @ObservationIgnored private(set) var silence: Task<Void, Never>?

  /// Whether the du'a follows the recording that plays. Until the voice is found nobody knows.
  var isReady: Bool {
    if case .ready = state { true } else { false }
  }

  /// Looks the voice up now. `decide` gets it when the du'a can start, or `nil` as soon as it's
  /// clear that there will be none. It's called once at most, and never after `cancel()`.
  init(
    language: String = "ar-SA", longestSilence: Duration = DuaCue.longestSilence,
    findVoice: @escaping FindVoice = SpeechVoice.find(for:),
    decide: @escaping (SpeechVoice?) -> Void
  ) {
    self.longestSilence = longestSilence
    self.decide = decide
    Task { [weak self] in
      let voice = await findVoice(language)
      self?.answered(voice)
    }
  }

  /// The recording played to its end.
  func recordingEnded() {
    switch state {
    case .recording:
      let end = ContinuousClock.now + longestSilence
      state = .silent(until: end)
      silence = Task { [weak self] in
        do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
        self?.finish(nil)
      }
    case .ready(let voice): finish(voice)
    case .silent, .over: break
    }
  }

  func cancel() {
    state = .over
    silence?.cancel()
    silence = nil
  }

  /// The system answered. iOS can suspend the app during the silence, and when it goes on, this
  /// can run before `silence` notices that its time is up. So the clock decides, and not which
  /// of the two comes first.
  func answered(_ voice: SpeechVoice?) {
    switch state {
    case .recording:
      if let voice { state = .ready(voice) } else { finish(nil) }
    case .silent(let end): finish(ContinuousClock.now < end ? voice : nil)
    case .ready, .over: break
    }
  }

  private func finish(_ voice: SpeechVoice?) {
    if case .over = state { return }
    cancel()
    decide(voice)
  }
}
