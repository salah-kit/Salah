import AVFoundation
import Foundation
import SalahCore
import SwiftUI
import Testing

/// Speech du'a lifecycle, its voice's lookup, startup cancellation and a missing voice on macOS.
@Suite("Audio playback controller", .serialized)
@MainActor
struct AudioPlaybackControllerTests {
  init() { TestEnvironment.configure() }

  enum MusicDecision: CaseIterable {
    case allow, deny, stopBeforeAllow, replaceBeforeAllow
  }

  @Test(arguments: MusicDecision.allCases)
  func prayerPlaybackContinuesWhileMusicPermissionIsPending(_ decision: MusicDecision) async throws
  {
    let (requests, requested) = AsyncStream<pid_t>.makeStream()
    var answer: CheckedContinuation<Bool, Never>?
    var paused: [pid_t] = []
    let music = ExternalAudioPauser(
      runningPlayers: { [42] },
      requestPermission: { pid in
        await withCheckedContinuation {
          answer = $0
          requested.yield(pid)
        }
      },
      sendPause: { paused.append($0) })
    let controller = AudioPlaybackController(music: music)
    defer { controller.stop() }
    let url = try #require(BuiltInAdhanSound.adhan.bundledURL)
    let prayer = AudioPlaybackContext(
      source: .prayerAlert, slot: .alert, event: Fixture.event(.asr))
    controller.play(AudioPlaybackRequest(url: url, volume: 0, context: prayer))
    let pause = try #require(controller.pendingMusicPause)
    var pending = requests.makeAsyncIterator()
    #expect(await pending.next() == 42)
    #expect(controller.state == .playing(prayer))
    #expect(paused.isEmpty)

    if decision == .stopBeforeAllow { controller.stop() }
    if decision == .replaceBeforeAllow {
      let preview = AudioPlaybackContext(source: .preview)
      controller.play(AudioPlaybackRequest(url: url, volume: 0, context: preview))
      #expect(controller.state == .playing(preview))
    }
    answer?.resume(returning: decision != .deny)
    await pause.value
    #expect(paused == (decision == .allow ? [42] : []))
  }

  /// The system can take minutes to find the du'a's voice. The app goes on meanwhile: it says
  /// what plays, Stop works, and an answer that comes later starts nothing
  /// (https://github.com/salah-kit/Salah/issues/101).
  @Test(.timeLimit(.minutes(1))) func aVoiceLookupThatHangsHoldsUpNothing() async throws {
    let recording = try shortRecording()
    defer { try? FileManager.default.removeItem(at: recording) }
    let lookup = try HeldVoiceLookup()
    defer { lookup.end() }
    let controller = AudioPlaybackController(music: noMusic, longestSilence: .seconds(60))
    defer { controller.stop() }
    controller.play(
      AudioPlaybackRequest(url: recording, volume: 0, context: adhan), followUp: dua(.asr))
    // The recording lasts a tenth of a second. Its voice isn't there when it ends.
    #expect(await eventually { controller.audioPlayer == nil || lookup.mainThreadLookups > 0 })
    #expect(lookup.mainThreadLookups == 0)
    #expect(controller.state == .playing(adhan))
    controller.stop()
    #expect(controller.state == .idle)
    try await lookup.answerAndSettle()
    #expect(controller.state == .idle && controller.activeSpeechSynthesizer == nil)
  }

  /// A tenth of a second of silence.
  private func shortRecording() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).caf")
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2_205))
    buffer.frameLength = buffer.frameCapacity
    let writer = try AVAudioFile(forWriting: url, settings: format.settings)
    try writer.write(from: buffer)
    return url
  }

  /// The system's own lookup. Every Mac speaks English, and none a language that doesn't exist.
  /// Not every Mac may speak Arabic.
  @Test func theSystemFindsItsVoices() async {
    var found: [String: String] = [:]
    for language in ["en-US", "ar-SA", "xx-INVALID"] {
      Task {
        let voice = await SpeechVoice.find(for: language)
        found[language] = voice?.utterance("text", volume: 0).voice?.language ?? "none"
      }
    }
    #expect(await eventually(within: .seconds(60)) { found.count == 3 })
    #expect(found["en-US"] == "en-US" && found["xx-INVALID"] == "none")
    #expect(found["ar-SA"]?.hasPrefix("ar") == true || found["ar-SA"] == "none")
  }

  /// When the region has no voice of its own, any Arabic voice will do.
  @Test(arguments: [["ar-SA"], ["ar"], []] as [Set<String>])
  func aVoiceIsTheRegionsOwnOrElseTheLanguages(voices: Set<String>) async throws {
    let lookup = try HeldVoiceLookup(voices: voices)
    defer { lookup.end() }
    lookup.answer()
    let voice = await SpeechVoice.find(for: "ar-SA")
    #expect((voice != nil) == !voices.isEmpty)
    #expect(lookup.languages == (voices.contains("ar-SA") ? ["ar-SA"] : ["ar-SA", "ar"]))
    #expect(lookup.mainThreadLookups == 0)
  }

  /// A lookup that's never answered costs its own du'a and not the next prayer's.
  @Test func aLookupThatNeverEndsHoldsUpNoOther() async throws {
    let lookup = try HeldVoiceLookup(holds: 1)
    defer { lookup.end() }
    var found: [Int] = []
    for (number, language) in [(1, "ar-SA"), (2, "ar")] {
      Task { if await SpeechVoice.find(for: language) != nil { found.append(number) } }
      #expect(await eventually { lookup.languages.count == number })
    }
    #expect(await eventually { found == [2] })
    lookup.answer()
    #expect(await eventually { found == [2, 1] })
  }

  /// Stopping a speech request before `didStart` fires clears playback immediately and
  /// handles late `didStart` / `didFinish` callbacks without leaving state stuck.
  @Test func stoppingSpeechClearsStateAndIgnoresStaleCallbacks() async throws {
    let lookup = try HeldVoiceLookup()
    defer { lookup.end() }
    lookup.answer()
    let controller = AudioPlaybackController(music: noMusic)
    controller.play(dua(.asr))
    #expect(controller.state == .playing(dua(.asr).context))
    #expect(await eventually { controller.activeSpeechSynthesizer != nil })
    let firstSynthesizer = try #require(controller.activeSpeechSynthesizer)

    // Replacing active playback retires the first synthesizer and allocates an isolated
    // second synthesizer so delayed callbacks from the retired synthesizer never kill active playback.
    controller.play(dua(.maghrib))
    #expect(controller.state == .playing(dua(.maghrib).context))
    #expect(controller.retiringSpeechSynthesizerCount == 1)
    #expect(await eventually { controller.activeSpeechSynthesizer != nil })
    let secondSynthesizer = try #require(controller.activeSpeechSynthesizer)
    #expect(firstSynthesizer !== secondSynthesizer)

    // Exercise the actual retired-synthesizer `didStart` and `didCancel` cleanup paths.
    let staleUtterance = AVSpeechUtterance(string: "stale")
    controller.speechSynthesizer(firstSynthesizer, didStart: staleUtterance)
    controller.speechSynthesizer(firstSynthesizer, didCancel: staleUtterance)
    #expect(await eventually { controller.retiringSpeechSynthesizerCount == 0 })
    #expect(controller.state == .playing(dua(.maghrib).context))

    controller.stop()
    #expect(controller.state == .idle)
  }

  /// Speech without a voice ends the playback, and no unrelated voice speaks it.
  @Test func speechWithUnavailableVoiceEndsIdle() async throws {
    let lookup = try HeldVoiceLookup(voices: [])
    defer { lookup.end() }
    lookup.answer()
    let controller = AudioPlaybackController(music: noMusic)
    controller.play(dua(.asr))
    #expect(await eventually { controller.state == .idle })
    #expect(controller.activeSpeechSynthesizer == nil)
  }

  /// The adhan ends before the voice is found: the du'a waits for it, and not for long.
  @Test(arguments: [true, false])
  func theDuaWaitsForItsVoiceForAShortTime(foundInTime: Bool) async throws {
    let lookup = try HeldVoiceLookup()
    defer { lookup.end() }
    let controller = AudioPlaybackController(
      music: noMusic, longestSilence: foundInTime ? .seconds(60) : .milliseconds(20))
    defer { controller.stop() }
    try playAdhan(in: controller)
    try endRecording(in: controller)
    #expect(await eventually { controller.audioPlayer == nil })
    if foundInTime {
      #expect(controller.state == .playing(adhan) && controller.activeSpeechSynthesizer == nil)
      lookup.answer()
      #expect(await eventually { controller.state == .playing(dua(.asr).context) })
    } else {
      #expect(await eventually { controller.state == .idle })
      try await lookup.answerAndSettle()
      #expect(controller.state == .idle && controller.activeSpeechSynthesizer == nil)
    }
    #expect(lookup.speech == (foundInTime ? ["speak"] : []))
  }

  /// A voice that's found early waits for the adhan to end. Without one the adhan plays on.
  @Test(arguments: [true, false])
  func theAdhanPlaysToItsEndBeforeTheDua(hasVoice: Bool) async throws {
    let lookup = try HeldVoiceLookup(voices: hasVoice ? ["ar-SA"] : [])
    defer { lookup.end() }
    let controller = AudioPlaybackController(music: noMusic)
    defer { controller.stop() }
    try playAdhan(in: controller)
    try await lookup.answerAndSettle()
    #expect(controller.state == .playing(adhan) && controller.activeSpeechSynthesizer == nil)
    try endRecording(in: controller)
    #expect(
      await eventually { controller.state == (hasVoice ? .playing(dua(.asr).context) : .idle) })
    #expect(lookup.speech == (hasVoice ? ["speak"] : []))
  }

  /// Turning the du'a off leaves the adhan playing, and ends a playback that only waits.
  @Test(arguments: [true, false])
  func turningTheDuaOffCancelsIt(whileTheAdhanPlays: Bool) async throws {
    let lookup = try HeldVoiceLookup()
    defer { lookup.end() }
    let controller = AudioPlaybackController(music: noMusic)
    defer { controller.stop() }
    try playAdhan(in: controller)
    if !whileTheAdhanPlays {
      try endRecording(in: controller)
      #expect(await eventually { controller.audioPlayer == nil })
    }
    controller.cancelFollowUp()
    #expect(controller.state == (whileTheAdhanPlays ? .playing(adhan) : .idle))
    try await lookup.answerAndSettle()
    if whileTheAdhanPlays {
      #expect(controller.state == .playing(adhan))
      try endRecording(in: controller)
    }
    #expect(await eventually { controller.state == .idle })
    #expect(lookup.speech.isEmpty)
  }

  /// Another adhan cancels the du'a of the one before it. Its own still follows, if it has one.
  @Test(arguments: DuaMoment.allCases, [true, false])
  func anotherAdhanCancelsTheDuaBeforeIt(_ moment: DuaMoment, hasItsOwnDua: Bool) async throws {
    let lookup = try HeldVoiceLookup()
    defer { lookup.end() }
    let controller = AudioPlaybackController(music: noMusic, longestSilence: .seconds(60))
    defer { controller.stop() }
    try playAdhan(in: controller)
    switch moment {
    case .beforeTheAnswer: break
    case .inTheSilence:
      try endRecording(in: controller)
      #expect(await eventually { controller.audioPlayer == nil })
    case .onceTheVoiceIsFound:
      lookup.answer()
      #expect(await eventually { controller.hasQueuedDua })
    }
    let maghrib = try playAdhan(.maghrib, duaAfter: hasItsOwnDua, in: controller)
    try await lookup.answerAndSettle()
    if hasItsOwnDua { #expect(await eventually { controller.hasQueuedDua }) }
    #expect(controller.hasQueuedDua == hasItsOwnDua)
    #expect(controller.state == .playing(maghrib) && controller.activeSpeechSynthesizer == nil)
    try endRecording(in: controller)
    let next: AudioPlaybackState = hasItsOwnDua ? .playing(dua(.maghrib).context) : .idle
    #expect(await eventually { controller.state == next })
    #expect(lookup.speech == (hasItsOwnDua ? ["speak"] : []))
  }

  /// The menu's card says that the du'a follows only when it does: once its voice is found, and
  /// for as long as the adhan plays (https://github.com/salah-kit/Salah/issues/109).
  @Test(arguments: [true, false])
  func theMenuAnnouncesTheDuaOnceItsVoiceIsFound(hasVoice: Bool) async throws {
    let lookup = try HeldVoiceLookup(voices: hasVoice ? ["ar-SA"] : [])
    defer { lookup.end() }
    let controller = AudioPlaybackController(music: noMusic)
    defer { controller.stop() }
    let menu = menu(of: controller)
    defer { menu.close() }
    try playAdhan(in: controller)
    #expect(await eventually { menu.says("Playing adhan") })
    #expect(!menu.says("The du’a follows"))
    try await lookup.answerAndSettle()
    if hasVoice { #expect(await eventually { menu.says("The du’a follows") }) }
    #expect(menu.says("The du’a follows") == hasVoice)
    try endRecording(in: controller)
    #expect(await eventually { !menu.says("Playing adhan") })
    #expect(!menu.says("The du’a follows"))
  }

  /// The adhan has ended without a voice. Until one is found, nobody knows whether the du'a comes.
  @Test func theMenuAnnouncesNoDuaInTheSilence() async throws {
    let lookup = try HeldVoiceLookup()
    defer { lookup.end() }
    let controller = AudioPlaybackController(music: noMusic, longestSilence: .seconds(60))
    defer { controller.stop() }
    let menu = menu(of: controller)
    defer { menu.close() }
    try playAdhan(in: controller)
    try endRecording(in: controller)
    #expect(await eventually { controller.audioPlayer == nil && menu.says("Playing adhan") })
    #expect(!menu.says("The du’a follows"))
  }

  /// The setting can be on and still no du'a follow: after a soft tone, or when it was turned on
  /// as the adhan already played. Turned off, it takes its announcement with it.
  @Test(arguments: [true, false])
  func theMenuAnnouncesNoDuaThatIsNotQueued(turnedOff: Bool) async throws {
    let lookup = try HeldVoiceLookup()
    defer { lookup.end() }
    lookup.answer()
    let controller = AudioPlaybackController(music: noMusic)
    defer { controller.stop() }
    let menu = menu(of: controller)
    defer { menu.close() }
    try playAdhan(duaAfter: turnedOff, in: controller)
    #expect(await eventually { menu.says("Playing adhan") })
    if turnedOff {
      #expect(await eventually { menu.says("The du’a follows") })
      controller.cancelFollowUp()
      #expect(await eventually { !menu.says("The du’a follows") })
    } else {
      #expect(!menu.says("The du’a follows"))
    }
    #expect(menu.says("Playing adhan"))
  }

  /// The menu while `controller` plays, drawn from what the app draws it from. The app's is also
  /// drawn anew every minute. That would hide a menu that doesn't notice what the playback does.
  private func menu(of controller: AudioPlaybackController) -> HostedScreen {
    let source = MenuSource(audioPlaybackController: controller)
    return HostedScreen(
      TimelineView(.explicit([.now])) { _ in
        MenuDropdownContent(display: source.display(at: Fixture.time(.asr).adding(minutes: 1)))
      }, width: 300, height: 800)
  }

  private struct MenuSource: SalahDisplaySource {
    let settings = SalahDisplayTests.settings()
    var schedule: PrayerSchedule { settings.schedule }
    let audioPlaybackController: AudioPlaybackController
  }

  /// Looks for no music player, so macOS has nothing to ask permission for.
  private let noMusic = ExternalAudioPauser(runningPlayers: { [] })
  private let adhan = AudioPlaybackContext(
    source: .prayerAlert, slot: .alert, event: Fixture.event(.asr))

  /// Numbers in place of the du'a: the tests' voice speaks any language's for a minute, and
  /// falls silent at once over Arabic words.
  private func dua(_ prayer: PrayerKind) -> AudioPlaybackRequest {
    AudioPlaybackRequest(
      speechText: (1...100).map(String.init).joined(separator: ", "), language: "ar-SA", volume: 0,
      context: AudioPlaybackContext(source: .dua, slot: .alert, event: Fixture.event(prayer)))
  }

  /// Plays a prayer's adhan, which its du'a follows as a rule.
  @discardableResult
  private func playAdhan(
    _ prayer: PrayerKind = .asr, duaAfter: Bool = true, in controller: AudioPlaybackController
  ) throws -> AudioPlaybackContext {
    let adhan = AudioPlaybackContext(
      source: .prayerAlert, slot: .alert, event: Fixture.event(prayer))
    let url = try #require(BuiltInAdhanSound.adhan.bundledURL)
    controller.play(
      AudioPlaybackRequest(url: url, volume: 0, context: adhan),
      followUp: duaAfter ? dua(prayer) : nil)
    #expect(controller.state == .playing(adhan))
    return adhan
  }

  /// Ends the recording as its player would, without playing it through.
  private func endRecording(in controller: AudioPlaybackController) throws {
    controller.audioPlayerDidFinishPlaying(
      try #require(controller.audioPlayer), successfully: true)
  }

  /// About panel credits read the bundled NOTICE and include the CC BY 4.0 copyright notice.
  @Test func aboutCreditsExposeBundledAudioNotice() throws {
    let url = try #require(AppResources.bundle.url(forResource: "NOTICE", withExtension: nil))
    let notice = try String(contentsOf: url, encoding: .utf8)
    #expect(notice.contains("Ahmed Khalaf"))
    #expect(notice.contains("copyright 2026"))
    #expect(notice.contains("CC BY 4.0"))
  }
}
