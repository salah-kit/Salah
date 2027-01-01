import AVFoundation
import Foundation
import Observation

/// Plays a prayer's sound while Salah is open on the watch: the bundled adhan, the soft tone,
/// and the optional du'a after an adhan, through the watch's speaker or its headphones.
/// Nothing plays once Salah leaves the screen.
@MainActor @Observable
final class WatchAudioService: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
  private(set) var isPlaying = false
  private(set) var isPlayingDua = false
  /// Whether the du'a follows what plays now. A screen that announces it has to ask here: with
  /// the du'a turned on there can still be none
  /// (https://github.com/salah-kit/Salah/issues/109).
  var hasQueuedDua: Bool { duaCue?.isReady == true }
  private(set) var errorMessage: String?
  @ObservationIgnored var onPlaybackChanged: ((Bool) -> Void)?

  private struct RetiringSynthesizer {
    let synthesizer: AVSpeechSynthesizer
    let cleanup: Task<Void, Never>
  }

  @ObservationIgnored private let files: IOSAudioFiles
  @ObservationIgnored private let session: IOSAudioSessionGate
  @ObservationIgnored private let longestSilence: Duration
  /// What plays the recording. Readable so tests can end it.
  @ObservationIgnored private(set) var player: AVAudioPlayer?
  private var duaCue: DuaCue?
  @ObservationIgnored private var speech: AVSpeechSynthesizer?
  @ObservationIgnored private var activeUtteranceID: ObjectIdentifier?
  @ObservationIgnored private var retiringSynthesizers: [ObjectIdentifier: RetiringSynthesizer] =
    [:]
  @ObservationIgnored private var duaTimeoutTask: Task<Void, Never>?
  @ObservationIgnored private var volume = 0.75
  @ObservationIgnored private var interruptionObserver: NSObjectProtocol?

  init(
    files: IOSAudioFiles = IOSAudioFiles(), session: IOSAudioSessionGate = .system,
    longestSilence: Duration = DuaCue.longestSilence
  ) {
    self.files = files
    self.session = session
    self.longestSilence = longestSilence
    super.init()
    interruptionObserver = NotificationCenter.default.addObserver(
      forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.stop() }
    }
  }

  isolated deinit {
    duaCue?.cancel()
    duaTimeoutTask?.cancel()
    speech?.delegate = nil
    for entry in retiringSynthesizers.values {
      entry.cleanup.cancel()
      entry.synthesizer.delegate = nil
    }
    if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
  }

  /// The sounds the watch plays: the bundled recordings and the tone. A system sound or an
  /// imported recording chosen on the iPhone plays the tone, as neither is on the watch.
  nonisolated static func playable(_ sound: IOSSound) -> IOSSound {
    switch sound {
    case .adhan, .adhan2, .fajrAdhan, .none: sound
    case .softTone, .system, .custom: .softTone
    }
  }

  /// Plays `sound` at `volume` (0–1). A du'a follows an adhan when asked. Returns whether
  /// anything started.
  @discardableResult
  func play(_ sound: IOSSound, volume: Double, duaAfter: Bool = false) -> Bool {
    // What was playing stops, but its session carries over to what starts now.
    halt()
    defer { if !isPlaying { session.deactivateLater() } }
    errorMessage = nil
    self.volume = min(1, max(0, volume.isFinite ? volume : 0.75))
    let sound = Self.playable(sound)
    if sound == .softTone { try? files.prepareSoftTone() }
    guard sound != .none else { return false }
    guard let url = files.playbackURL(for: sound) else {
      errorMessage = "This sound couldn’t be found."
      return false
    }
    do {
      let player = try AVAudioPlayer(contentsOf: url)
      try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
      try session.activate()
      player.delegate = self
      player.volume = Float(self.volume)
      player.prepareToPlay()
      guard player.play() else { throw IOSAudioImportError.unreadable }
      self.player = player
      updatePlaying(true)
      if duaAfter, sound != .softTone {
        duaCue = DuaCue(longestSilence: longestSilence) { [weak self] voice in
          if let voice { self?.speakDua(in: voice) } else { self?.endWithoutDua() }
        }
      }
      return true
    } catch {
      halt()
      errorMessage = "This sound couldn’t be played."
      return false
    }
  }

  func setVolume(_ value: Double) {
    volume = min(1, max(0, value.isFinite ? value : 0.75))
    player?.volume = Float(volume)
  }

  func stop() {
    halt()
    // Ending the session can take seconds, and Stop has already happened for the person.
    session.deactivateLater()
  }

  /// Stops the sound and clears what's playing, leaving the audio session as it is.
  private func halt() {
    duaCue?.cancel()
    duaCue = nil
    duaTimeoutTask?.cancel()
    duaTimeoutTask = nil
    player?.delegate = nil
    player?.stop()
    player = nil
    retireActiveSpeechSynthesizer()
    isPlayingDua = false
    updatePlaying(false)
  }

  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    guard self.player === player else { return }
    self.player?.delegate = nil
    self.player = nil
    guard flag, let duaCue else {
      stop()
      return
    }
    duaCue.recordingEnded()
  }

  private func speakDua(in voice: SpeechVoice) {
    duaCue = nil
    isPlayingDua = true
    duaTimeoutTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(IOSPlaybackSession.duaMaximumDuration)) } catch {
        return
      }
      guard let self, self.isPlayingDua else { return }
      self.stop()
    }
    let utterance = voice.utterance(Self.dua, volume: Float(volume))
    retireActiveSpeechSynthesizer()
    let synthesizer = AVSpeechSynthesizer()
    synthesizer.delegate = self
    speech = synthesizer
    activeUtteranceID = ObjectIdentifier(utterance)
    synthesizer.speak(utterance)
    onPlaybackChanged?(true)
  }

  /// There's no Arabic voice, or none was found in time.
  private func endWithoutDua() {
    duaCue = nil
    // A recording that still plays ends the playback itself.
    if player == nil { stop() }
  }

  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
    guard self.player === player else { return }
    stop()
    errorMessage = "This sound couldn’t be played."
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

  private func retireActiveSpeechSynthesizer() {
    guard let synthesizer = speech else { return }
    let hadSpeech = activeUtteranceID != nil
    speech = nil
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

  private func handleStartedSpeech(
    synthesizerID: ObjectIdentifier, utteranceID: ObjectIdentifier
  ) {
    if let retiring = retiringSynthesizers[synthesizerID] {
      retiring.synthesizer.stopSpeaking(at: .immediate)
      return
    }
    guard speech.map(ObjectIdentifier.init) == synthesizerID, activeUtteranceID != utteranceID
    else { return }
    speech?.stopSpeaking(at: .immediate)
  }

  private func handleFinishedSpeech(
    synthesizerID: ObjectIdentifier, utteranceID: ObjectIdentifier
  ) {
    if let retiring = retiringSynthesizers.removeValue(forKey: synthesizerID) {
      retiring.cleanup.cancel()
      retiring.synthesizer.delegate = nil
      return
    }
    guard player == nil, speech.map(ObjectIdentifier.init) == synthesizerID,
      activeUtteranceID == utteranceID
    else { return }
    speech?.delegate = nil
    speech = nil
    activeUtteranceID = nil
    stop()
  }

  private func updatePlaying(_ value: Bool) {
    guard isPlaying != value else { return }
    isPlaying = value
    onPlaybackChanged?(value)
  }

  /// The du'a after the adhan, as the iPhone app speaks it.
  nonisolated static let dua =
    "اللَّهُمَّ رَبَّ هَذِهِ الدَّعْوَةِ التَّامَّةِ وَالصَّلَاةِ الْقَائِمَةِ آتِ مُحَمَّدًا الْوَسِيلَةَ وَالْفَضِيلَةَ وَابْعَثْهُ مَقَامًا مَحْمُودًا الَّذِي وَعَدْتَهُ"
}
