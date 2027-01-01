import AVFoundation
import Foundation
import MediaPlayer
import Observation

/// Plays a prayer's sound while Salah is open: the bundled adhan, the soft tone, and the
/// optional du'a after an adhan. Nothing plays once Salah leaves the screen.
@MainActor @Observable
final class TVAudioService: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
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
  @ObservationIgnored private var playbackLocale = Locale.current
  @ObservationIgnored private var commandTargets: [(MPRemoteCommand, Any)] = []
  @ObservationIgnored private var interruptionObserver: NSObjectProtocol?

  /// tvOS keeps only its defaults across launches, so the generated tone lives in the
  /// caches, where it is made again whenever the system clears them.
  init(
    files: IOSAudioFiles = TVAudioService.cachedFiles, session: IOSAudioSessionGate = .system,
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
    let commands = MPRemoteCommandCenter.shared()
    for command in [commands.stopCommand, commands.pauseCommand, commands.togglePlayPauseCommand] {
      command.isEnabled = true
      let target = command.addTarget { [weak self] _ in
        Task { @MainActor in self?.stop() }
        return .success
      }
      commandTargets.append((command, target))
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
    for (command, target) in commandTargets { command.removeTarget(target) }
  }

  nonisolated static var cachedFiles: IOSAudioFiles {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Audio", isDirectory: true)
    return IOSAudioFiles(
      audioDirectory: caches, soundsDirectory: caches,
      resourcesDirectory: AppResources.bundle.resourceURL)
  }

  /// The sounds an Apple TV can play: no system sound, and no imported recordings.
  nonisolated static let sounds: [IOSSound] = [.fajrAdhan, .adhan, .adhan2, .softTone, .none]

  /// Plays `sound` at `volume` (0–1). A du'a follows an adhan when asked. Returns whether
  /// anything started.
  @discardableResult
  func play(_ sound: IOSSound, volume: Double, duaAfter: Bool = false, locale: Locale) -> Bool {
    // What was playing stops, but its session carries over to what starts now.
    halt()
    defer { if !isPlaying { session.deactivateLater() } }
    errorMessage = nil
    self.volume = min(1, max(0, volume.isFinite ? volume : 0.75))
    playbackLocale = locale
    let url: URL?
    switch sound {
    case .adhan, .adhan2, .fajrAdhan:
      url = files.playbackURL(for: sound)
    case .softTone, .system, .custom:
      // An Apple TV has no system sounds or imported recordings; the tone stands in.
      try? files.prepareSoftTone()
      url = files.playbackURL(for: .softTone)
    case .none:
      return false
    }
    guard let url else {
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
      let queueDua: Bool
      switch sound {
      case .adhan, .adhan2, .fajrAdhan: queueDua = duaAfter
      default: queueDua = false
      }
      MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlaying(
        isDua: false, duration: player.duration)
      updatePlaying(true)
      if queueDua {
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
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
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
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlaying(isDua: true, duration: nil)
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

  private func nowPlaying(isDua: Bool, duration: TimeInterval?) -> [String: Any] {
    let copy = TVCopy(locale: playbackLocale)
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: isDua
        ? copy("Du’a after adhan", "الدعاء بعد الأذان") : copy("Adhan", "الأذان"),
      MPMediaItemPropertyArtist: copy("Salah", "صلاة"),
      MPNowPlayingInfoPropertyElapsedPlaybackTime: 0,
      MPNowPlayingInfoPropertyPlaybackRate: 1,
    ]
    if let duration { info[MPMediaItemPropertyPlaybackDuration] = duration }
    return info
  }

  /// The du'a after the adhan, as the iPhone app speaks it.
  nonisolated static let dua =
    "اللَّهُمَّ رَبَّ هَذِهِ الدَّعْوَةِ التَّامَّةِ وَالصَّلَاةِ الْقَائِمَةِ آتِ مُحَمَّدًا الْوَسِيلَةَ وَالْفَضِيلَةَ وَابْعَثْهُ مَقَامًا مَحْمُودًا الَّذِي وَعَدْتَهُ"
}
