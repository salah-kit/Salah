import AVFoundation
import AppKit
import Foundation
import OSLog
import SalahCore

enum AudioPlaybackSource: Equatable {
  case prayerAlert
  case dua
  case preview
}

struct AudioPlaybackContext: Equatable {
  var prayer: PrayerKind?
  var source: AudioPlaybackSource
  var slot: PrayerNotificationSoundSlot?
  /// The prayer occurrence an alert's sound belongs to; `nil` for a Settings preview.
  var event: PrayerEvent?
  var prayerAlertOffsetMinutes: Int?

  init(
    prayer: PrayerKind? = nil,
    source: AudioPlaybackSource,
    slot: PrayerNotificationSoundSlot? = nil,
    event: PrayerEvent? = nil,
    prayerAlertOffsetMinutes: Int? = nil
  ) {
    self.prayer = prayer ?? event?.kind
    self.source = source
    self.slot = slot
    self.event = event
    self.prayerAlertOffsetMinutes = prayerAlertOffsetMinutes
  }
}

enum AudioPlaybackResource: Equatable {
  case url(URL)
  case data(Data)
  case speech(text: String, language: String)
}

struct AudioPlaybackRequest {
  var resource: AudioPlaybackResource
  var volume: Float
  var context: AudioPlaybackContext

  init(resource: AudioPlaybackResource, volume: Float, context: AudioPlaybackContext) {
    self.resource = resource
    self.volume = volume
    self.context = context
  }

  init(url: URL, volume: Float, context: AudioPlaybackContext) {
    self.init(resource: .url(url), volume: volume, context: context)
  }

  init(data: Data, volume: Float, context: AudioPlaybackContext) {
    self.init(resource: .data(data), volume: volume, context: context)
  }

  init(speechText: String, language: String, volume: Float, context: AudioPlaybackContext) {
    self.init(
      resource: .speech(text: speechText, language: language), volume: volume, context: context)
  }
}

enum AudioPlaybackState: Equatable {
  case idle
  case playing(AudioPlaybackContext)
}

@MainActor @Observable
final class AudioPlaybackController: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
  /// The authentic Arabic du'a spoken after an adhan when du'a playback is enabled.
  nonisolated static let duaText =
    "اللَّهُمَّ رَبَّ هَذِهِ الدَّعْوَةِ التَّامَّةِ وَالصَّلَاةِ الْقَائِمَةِ آتِ مُحَمَّدًا الْوَسِيلَةَ وَالْفَضِيلَةَ وَابْعَثْهُ مَقَامًا مَحْمُودًا الَّذِي وَعَدْتَهُ"

  private static let speechMaximumDuration: Duration = .seconds(120)

  var state: AudioPlaybackState = .idle {
    didSet {
      guard oldValue != state else { return }
      pendingMusicPause?.cancel()
      pendingMusicPause = nil
      switch state {
      case .playing(let context):
        AppLog.audio.notice(
          "playback started source=\(String(describing: context.source), privacy: .public) slot=\(context.slot?.rawValue ?? "-", privacy: .public) event=\(context.event?.id ?? "-", privacy: .public)"
        )
      case .idle:
        AppLog.audio.notice("playback stopped")
      }
      // Post `self` as the object so observers can scope to a specific
      // controller. The Settings sound-preview uses a separate controller; the
      // widget mirror must only react to the prayer-alert controller's state.
      NotificationCenter.default.post(name: .salahAudioPlaybackStateDidChange, object: self)
    }
  }

  private struct RetiringSynthesizer {
    let synthesizer: AVSpeechSynthesizer
    let cleanup: Task<Void, Never>
  }

  /// What plays the recording. Readable so tests can end it.
  private(set) var audioPlayer: AVAudioPlayer?
  private var currentPlayerID: ObjectIdentifier?
  private var speechSynthesizer: AVSpeechSynthesizer?
  private var activeUtteranceID: ObjectIdentifier?
  private var retiringSynthesizers: [ObjectIdentifier: RetiringSynthesizer] = [:]
  private var speechTimeoutTask: Task<Void, Never>?
  private var followUpRequest: AudioPlaybackRequest?
  /// When the follow-up is speech: says when it can start.
  private var speechCue: DuaCue?
  /// Whether the du'a follows what plays now. A screen that announces it has to ask here: with
  /// the du'a turned on there can still be none, as on a Mac without an Arabic voice
  /// (https://github.com/salah-kit/Salah/issues/109).
  var hasQueuedDua: Bool { speechCue?.isReady == true }

  private let music: ExternalAudioPauser
  private let longestSilence: Duration
  @ObservationIgnored private(set) var pendingMusicPause: Task<Void, Never>?

  init(
    music: ExternalAudioPauser = ExternalAudioPauser(),
    longestSilence: Duration = DuaCue.longestSilence
  ) {
    self.music = music
    self.longestSilence = longestSilence
    super.init()
  }

  /// Exposed internally so tests can verify the retired-synthesizer callback path.
  var activeSpeechSynthesizer: AVSpeechSynthesizer? { speechSynthesizer }
  var retiringSpeechSynthesizerCount: Int { retiringSynthesizers.count }

  isolated deinit {
    pendingMusicPause?.cancel()
    speechCue?.cancel()
    speechTimeoutTask?.cancel()
    speechSynthesizer?.delegate = nil
    for entry in retiringSynthesizers.values {
      entry.cleanup.cancel()
      entry.synthesizer.delegate = nil
    }
  }

  /// Plays a recording, and then the follow-up. Speech can also play by itself; nothing
  /// follows it.
  func play(_ request: AudioPlaybackRequest, followUp: AudioPlaybackRequest? = nil) {
    stop()
    if case .speech = request.resource {
      state = .playing(request.context)
      queue(request)
      speechCue?.recordingEnded()
      return
    }
    guard startPlayback(request) else { return }
    if let followUp { queue(followUp) }
    if request.context.source == .prayerAlert {
      pendingMusicPause = music.pauseIfRunning()
    }
  }

  func stop() {
    retireActiveSpeechSynthesizer()
    audioPlayer?.delegate = nil
    audioPlayer?.stop()
    clearPlayback()
  }

  func cancelFollowUp() {
    followUpRequest = nil
    guard let speechCue else { return }
    speechCue.cancel()
    self.speechCue = nil
    // The recording had ended, so only the speech was left to play.
    if audioPlayer == nil { clearPlayback() }
  }

  func setVolume(_ volume: Float) {
    let clamped = max(0, min(volume, 1))
    audioPlayer?.volume = clamped
    followUpRequest?.volume = clamped
  }

  nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    let playerID = ObjectIdentifier(player)
    Task { @MainActor in
      self.handleFinishedPlaying(playerID: playerID, successfully: flag)
    }
  }

  nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
    let playerID = ObjectIdentifier(player)
    let message = error?.localizedDescription ?? "Unknown decode error"
    Task { @MainActor in
      self.handleDecodeError(message, playerID: playerID)
    }
  }

  nonisolated func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance
  ) {
    let synthesizerID = ObjectIdentifier(synthesizer)
    let utteranceID = ObjectIdentifier(utterance)
    Task { @MainActor in
      self.handleStartedSpeech(synthesizerID: synthesizerID, utteranceID: utteranceID)
    }
  }

  nonisolated func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance
  ) {
    let synthesizerID = ObjectIdentifier(synthesizer)
    let utteranceID = ObjectIdentifier(utterance)
    Task { @MainActor in
      self.handleFinishedSpeech(synthesizerID: synthesizerID, utteranceID: utteranceID)
    }
  }

  nonisolated func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance
  ) {
    let synthesizerID = ObjectIdentifier(synthesizer)
    let utteranceID = ObjectIdentifier(utterance)
    Task { @MainActor in
      self.handleFinishedSpeech(synthesizerID: synthesizerID, utteranceID: utteranceID)
    }
  }

  /// Keeps what follows. Speech has its voice looked up now, while the recording plays.
  private func queue(_ request: AudioPlaybackRequest) {
    followUpRequest = request
    guard case .speech(let text, let language) = request.resource else { return }
    speechCue = DuaCue(language: language, longestSilence: longestSilence) { [weak self] voice in
      guard let self, let request = self.followUpRequest else { return }
      self.speechCue = nil
      self.followUpRequest = nil
      if let voice {
        self.speak(text, in: voice, request: request)
      } else {
        AppLog.audio.error("No speech voice was ready for \(language, privacy: .public)")
        // A recording that still plays ends the playback itself.
        if self.audioPlayer == nil { self.clearPlayback() }
      }
    }
  }

  private func speak(_ text: String, in voice: SpeechVoice, request: AudioPlaybackRequest) {
    retireActiveSpeechSynthesizer()
    let synthesizer = AVSpeechSynthesizer()
    synthesizer.delegate = self
    speechSynthesizer = synthesizer
    let utterance = voice.utterance(text, volume: max(0, min(request.volume, 1)))
    let utteranceID = ObjectIdentifier(utterance)
    activeUtteranceID = utteranceID
    speechTimeoutTask?.cancel()
    speechTimeoutTask = Task { [weak self] in
      do { try await Task.sleep(for: Self.speechMaximumDuration) } catch { return }
      guard let self, self.activeUtteranceID == utteranceID else { return }
      self.stop()
    }
    state = .playing(request.context)
    synthesizer.speak(utterance)
  }

  @discardableResult
  private func startPlayback(_ request: AudioPlaybackRequest) -> Bool {
    do {
      let player =
        switch request.resource {
        case .url(let url):
          try AVAudioPlayer(contentsOf: url)
        case .data(let data):
          try AVAudioPlayer(data: data)
        case .speech:
          fatalError("Speech waits for its voice: queue(_:)")
        }
      player.volume = max(0, min(request.volume, 1))
      player.delegate = self
      player.prepareToPlay()

      audioPlayer = player
      currentPlayerID = ObjectIdentifier(player)

      if player.play() {
        state = .playing(request.context)
        return true
      }

      AppLog.audio.error("Audio player refused to play")
      clearPlayback()
      return false
    } catch {
      AppLog.audio.error(
        "Failed to start audio playback: \(error.localizedDescription, privacy: .public)"
      )
      clearPlayback()
      return false
    }
  }

  private func handleFinishedPlaying(playerID: ObjectIdentifier, successfully: Bool) {
    guard currentPlayerID == playerID else { return }

    guard successfully else {
      AppLog.audio.error("Audio playback finished unsuccessfully")
      clearPlayback()
      return
    }

    guard let nextRequest = followUpRequest else {
      clearPlayback()
      return
    }

    audioPlayer?.delegate = nil
    audioPlayer = nil
    currentPlayerID = nil

    if let speechCue {
      speechCue.recordingEnded()
    } else {
      followUpRequest = nil
      startPlayback(nextRequest)
    }
  }

  /// Moves any in-flight synthesizer out of the active slot and cancels it in isolation so a
  /// delayed `didStart` from `speechsynthesisd` can only silence the retired synthesizer and
  /// never kill a newer replacement utterance.
  private func retireActiveSpeechSynthesizer() {
    guard let synthesizer = speechSynthesizer else { return }
    let hadSpeech = activeUtteranceID != nil
    speechSynthesizer = nil
    activeUtteranceID = nil
    guard hadSpeech || synthesizer.isSpeaking else {
      synthesizer.delegate = nil
      return
    }
    let id = ObjectIdentifier(synthesizer)
    let cleanup = Task { [weak self, weak synthesizer] in
      do { try await Task.sleep(for: .seconds(5)) } catch { return }
      guard !Task.isCancelled, let self, let synthesizer, let entry = self.retiringSynthesizers[id],
        entry.synthesizer === synthesizer
      else { return }
      self.retiringSynthesizers.removeValue(forKey: id)
      entry.synthesizer.delegate = nil
    }
    retiringSynthesizers[id] = RetiringSynthesizer(synthesizer: synthesizer, cleanup: cleanup)
    synthesizer.stopSpeaking(at: .immediate)
  }

  /// Cancels any utterance on a retired synthesizer that finished starting after `stop()` or
  /// a newer `play(...)`, without disturbing a newer active synthesizer.
  private func handleStartedSpeech(
    synthesizerID: ObjectIdentifier, utteranceID: ObjectIdentifier
  ) {
    if let retiring = retiringSynthesizers[synthesizerID] {
      retiring.synthesizer.stopSpeaking(at: .immediate)
      return
    }
    guard speechSynthesizer.map(ObjectIdentifier.init) == synthesizerID,
      activeUtteranceID != utteranceID
    else { return }
    speechSynthesizer?.stopSpeaking(at: .immediate)
  }

  private func handleFinishedSpeech(
    synthesizerID: ObjectIdentifier, utteranceID: ObjectIdentifier
  ) {
    if let retiring = retiringSynthesizers.removeValue(forKey: synthesizerID) {
      retiring.cleanup.cancel()
      retiring.synthesizer.delegate = nil
      return
    }
    guard speechSynthesizer.map(ObjectIdentifier.init) == synthesizerID,
      activeUtteranceID == utteranceID
    else { return }
    speechSynthesizer?.delegate = nil
    speechSynthesizer = nil
    activeUtteranceID = nil
    clearPlayback()
  }

  private func handleDecodeError(_ message: String, playerID: ObjectIdentifier) {
    guard currentPlayerID == playerID else { return }

    AppLog.audio.error("Audio playback decode error: \(message, privacy: .public)")
    clearPlayback()
  }

  private func clearPlayback() {
    speechCue?.cancel()
    speechCue = nil
    speechTimeoutTask?.cancel()
    speechTimeoutTask = nil
    audioPlayer?.delegate = nil
    audioPlayer = nil
    currentPlayerID = nil
    activeUtteranceID = nil
    followUpRequest = nil
    state = .idle
  }
}

/// Music and iTunes both publish the playback scripting command `hook/Paus`.
@MainActor
struct ExternalAudioPauser {
  nonisolated private static let suite: AEEventClass = 0x686F_6F6B  // hook
  nonisolated private static let pause: AEEventID = 0x5061_7573  // Paus
  nonisolated private static let permissionQueue = DispatchQueue(label: "Salah.MusicPermission")

  var runningPlayers: () -> [pid_t] = {
    #if DEBUG
      if UserDefaults.standard.bool(forKey: DebugOptions.withoutSystemPromptsKey) { return [] }
    #endif
    return ["com.apple.Music", "com.apple.iTunes"].flatMap {
      NSRunningApplication.runningApplications(withBundleIdentifier: $0).map(\.processIdentifier)
    }
  }

  var requestPermission: (pid_t) async -> Bool = { pid in
    await withCheckedContinuation { continuation in
      // macOS may wait indefinitely for a decision in its Automation prompt.
      permissionQueue.async {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, suite, pause, true)
        continuation.resume(returning: status == noErr)
      }
    }
  }

  var sendPause: (pid_t) -> Void = { pid in
    let event = NSAppleEventDescriptor(
      eventClass: suite, eventID: pause,
      targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
      returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
    )
    // The permission can change again. Posting must neither prompt nor wait for Music to reply.
    let noPrompt = NSAppleEventDescriptor.SendOptions(rawValue: UInt(kAEDoNotPromptForUserConsent))
    _ = try? event.sendEvent(options: [.noReply, .neverInteract, noPrompt], timeout: 1)
  }

  func pauseIfRunning() -> Task<Void, Never>? {
    let players = runningPlayers()
    guard !players.isEmpty else { return nil }
    return Task {
      for pid in players {
        guard !Task.isCancelled else { return }
        if await requestPermission(pid), !Task.isCancelled {
          sendPause(pid)
        }
      }
    }
  }
}
