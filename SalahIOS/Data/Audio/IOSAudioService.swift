import AVFoundation
import AudioToolbox
import Foundation
import MediaPlayer
import Observation
import UIKit

/// Full playback starts only from an explicit action; previews stop on backgrounding.
@MainActor @Observable
final class IOSAudioService: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
  private(set) var isPlaying = false
  private(set) var isPlayingDua = false
  /// Whether the du'a follows what plays now. A screen that announces it has to ask here: with
  /// the du'a turned on there can still be none
  /// (https://github.com/salah-kit/Salah/issues/109).
  var hasQueuedDua: Bool { duaCue?.isReady == true }
  private(set) var currentSound: IOSSound?
  private(set) var playbackStartedAt: Date?
  private(set) var expectedPlaybackEnd: Date?
  private(set) var errorMessage: String?
  var onPlaybackChanged: ((Bool) -> Void)?

  /// Does `work`, and until it's done iOS lets Salah run in the background.
  typealias StayAwake = @MainActor (_ name: String, _ work: () async -> Void) async -> Void

  private struct RetiringSynthesizer {
    let synthesizer: AVSpeechSynthesizer
    let cleanup: Task<Void, Never>
  }

  @ObservationIgnored private let files: IOSAudioFiles
  @ObservationIgnored private let session: IOSAudioSessionGate
  @ObservationIgnored private let longestSilence: Duration
  @ObservationIgnored private let stayAwake: StayAwake
  /// What plays the recording. Readable so tests can end it.
  @ObservationIgnored private(set) var player: AVAudioPlayer?
  private var duaCue: DuaCue?
  @ObservationIgnored private var speech: AVSpeechSynthesizer?
  @ObservationIgnored private var activeUtteranceID: ObjectIdentifier?
  @ObservationIgnored private var retiringSynthesizers: [ObjectIdentifier: RetiringSynthesizer] =
    [:]
  @ObservationIgnored private var duaTimeoutTask: Task<Void, Never>?
  @ObservationIgnored private var volume = 1.0
  @ObservationIgnored private var playbackLocale = Locale.current
  @ObservationIgnored private var isPreview = false
  @ObservationIgnored private var observers: [NSObjectProtocol] = []
  @ObservationIgnored private var commandTargets: [(MPRemoteCommand, Any)] = []

  init(
    files: IOSAudioFiles = IOSAudioFiles(), session: IOSAudioSessionGate = .system,
    longestSilence: Duration = DuaCue.longestSilence,
    stayAwake: @escaping StayAwake = IOSBackgroundTime.extend
  ) {
    self.files = files
    self.session = session
    self.longestSilence = longestSilence
    self.stayAwake = stayAwake
    super.init()
    do { try files.prepareSounds() } catch {
      errorMessage = "Sound files could not be prepared. Try reopening Salah."
    }
    observers.append(
      NotificationCenter.default.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor in if self?.isPreview == true { self?.stop() } }
      })
    for name in [AVAudioSession.interruptionNotification] {
      observers.append(
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
          [weak self] _ in
          Task { @MainActor in self?.stop() }
        })
    }
    observers.append(
      NotificationCenter.default.addObserver(
        forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
      ) { [weak self] notification in
        let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else {
          return
        }
        Task { @MainActor in self?.stop() }
      })
    let commands = MPRemoteCommandCenter.shared()
    for command in [commands.stopCommand, commands.pauseCommand] {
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
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    for (command, target) in commandTargets { command.removeTarget(target) }
  }

  func importAudio(from url: URL) async throws -> IOSSound {
    let files = files
    do {
      let filename = try await Task.detached(priority: .userInitiated) {
        try files.importAudio(from: url)
      }.value
      return .custom(filename)
    } catch let error as IOSAudioImportError {
      throw error
    } catch {
      throw IOSAudioImportError.unreadable
    }
  }

  func preview(_ sound: IOSSound, volume: Double) {
    play(sound, volume: volume)
    isPreview = true
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
  }

  func play(
    _ sound: IOSSound, volume: Double, duaAfter: Bool = false,
    locale: Locale = .current
  ) {
    // What was playing stops, but its session carries over to what starts now: ending it
    // here would race the new playback's own start.
    halt()
    defer { if !isPlaying { session.deactivateLater() } }
    errorMessage = nil
    self.volume = Self.clampedVolume(volume)
    playbackLocale = locale
    isPreview = false
    let queueDua: Bool
    switch sound {
    case .adhan, .adhan2, .fajrAdhan, .custom: queueDua = duaAfter
    default: queueDua = false
    }
    if sound == .none { return }
    if sound == .system {
      AudioServicesPlaySystemSound(1007)
      // A system preview is short and has no controllable playback session or du'a.
      return
    }
    start(sound, queueDua: queueDua)
  }

  func setVolume(_ value: Double) {
    volume = Self.clampedVolume(value)
    player?.volume = Float(volume)
  }

  func stop() {
    halt()
    // Ending the session can take seconds. Stop has already happened for the person, so the
    // session ends behind the main actor's back.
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
    currentSound = nil
    isPlayingDua = false
    playbackStartedAt = nil
    expectedPlaybackEnd = nil
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    updatePlayback(false)
  }

  private func start(_ sound: IOSSound, queueDua: Bool) {
    do {
      guard let url = files.playbackURL(for: sound) else { throw IOSAudioImportError.unreadable }
      let player = try AVAudioPlayer(contentsOf: url)
      let duration = try IOSAudioDurationPolicy.sessionDuration(
        recordingDuration: player.duration, hasQueuedDua: queueDua)
      try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
      try session.activate()
      player.delegate = self
      player.volume = Float(volume)
      player.prepareToPlay()
      self.player = player
      guard player.play() else { throw IOSAudioImportError.unreadable }
      currentSound = sound
      let startedAt = Date()
      playbackStartedAt = startedAt
      expectedPlaybackEnd = startedAt.addingTimeInterval(duration)
      if !isPreview {
        let labels = IOSAudioMetadata(locale: playbackLocale, isDua: false)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
          MPMediaItemPropertyTitle: labels.title,
          MPMediaItemPropertyArtist: labels.artist,
          MPMediaItemPropertyPlaybackDuration: player.duration,
          MPNowPlayingInfoPropertyElapsedPlaybackTime: 0,
          MPNowPlayingInfoPropertyPlaybackRate: 1,
        ]
      }
      updatePlayback(true)
      if queueDua {
        duaCue = DuaCue(longestSilence: longestSilence) { [weak self] voice in
          if let voice { self?.speakDua(in: voice) } else { self?.endWithoutDua() }
        }
      }
    } catch let error as IOSAudioImportError {
      halt()
      errorMessage = error.errorDescription
    } catch {
      halt()
      errorMessage = "This audio could not be played."
    }
  }

  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    guard self.player === player else { return }
    self.player?.delegate = nil
    self.player = nil
    guard flag, let duaCue else {
      stop()
      return
    }
    // In the background iOS may suspend an app that plays nothing. So Salah asks for time: for
    // the longest silence, and for the du’a to start after it or the Live Activity to end.
    Task { [stayAwake, longestSilence] in
      await stayAwake("Du’a after the adhan") {
        try? await Task.sleep(for: longestSilence + .seconds(5))
      }
    }
    duaCue.recordingEnded()
  }

  private func speakDua(in voice: SpeechVoice) {
    duaCue = nil
    isPlayingDua = true
    let now = Date()
    let latestEnd = (playbackStartedAt ?? now).addingTimeInterval(
      IOSPlaybackSession.maximumDuration)
    let end = min(now.addingTimeInterval(IOSPlaybackSession.duaMaximumDuration), latestEnd)
    expectedPlaybackEnd = end
    duaTimeoutTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) } catch {
        return
      }
      guard let self, self.isPlayingDua else { return }
      self.stop()
    }
    if !isPreview {
      let labels = IOSAudioMetadata(locale: playbackLocale, isDua: true)
      MPNowPlayingInfoCenter.default().nowPlayingInfo = [
        MPMediaItemPropertyTitle: labels.title,
        MPMediaItemPropertyArtist: labels.artist,
        MPNowPlayingInfoPropertyElapsedPlaybackTime: 0,
        MPNowPlayingInfoPropertyPlaybackRate: 1,
      ]
    }
    let utterance = voice.utterance(
      "اللَّهُمَّ رَبَّ هَذِهِ الدَّعْوَةِ التَّامَّةِ وَالصَّلَاةِ الْقَائِمَةِ آتِ مُحَمَّدًا الْوَسِيلَةَ وَالْفَضِيلَةَ وَابْعَثْهُ مَقَامًا مَحْمُودًا الَّذِي وَعَدْتَهُ",
      volume: Float(volume))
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
    // A recording that still plays ends the playback itself. Until then nothing is reported: a
    // change right after Play can keep the playback's Live Activity from starting.
    if player == nil { stop() }
  }

  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
    guard self.player === player else { return }
    stop()
    errorMessage = "This audio could not be played."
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

  private func updatePlayback(_ value: Bool) {
    guard isPlaying != value else { return }
    isPlaying = value
    onPlaybackChanged?(value)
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

  nonisolated static func clampedVolume(_ value: Double) -> Double {
    value.isFinite ? max(0, min(1, value)) : 1
  }
}

/// Selected-language metadata is shared by the adhan and its following du'a phase.
nonisolated struct IOSAudioMetadata: Equatable, Sendable {
  let title: String
  let artist: String

  init(locale: Locale, isDua: Bool) {
    title =
      isDua
      ? IOSL10n.text("Du’a after adhan", arabic: "الدعاء بعد الأذان", locale: locale)
      : IOSL10n.text("Adhan", arabic: "الأذان", locale: locale)
    artist = IOSL10n.text("Salah", arabic: "صلاة", locale: locale)
  }
}
