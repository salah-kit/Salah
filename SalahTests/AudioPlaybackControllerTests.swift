import AVFoundation
import Foundation
import SalahCore
import Testing

/// Speech du'a lifecycle, startup cancellation and voice fallback on macOS.
@Suite("Audio playback controller")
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

  /// Stopping a speech request before `didStart` fires clears playback immediately and
  /// handles late `didStart` / `didFinish` callbacks without leaving state stuck.
  @Test func stoppingSpeechClearsStateAndIgnoresStaleCallbacks() async throws {
    let controller = AudioPlaybackController()
    let context = AudioPlaybackContext(source: .dua, slot: .alert, event: Fixture.event(.asr))
    let request = AudioPlaybackRequest(
      speechText: AudioPlaybackController.duaText, language: "ar-SA", volume: 0, context: context)

    controller.play(request)
    if AVSpeechSynthesisVoice(language: "ar-SA") != nil
      || AVSpeechSynthesisVoice(language: "ar") != nil
    {
      #expect(controller.state == .playing(context))
      let firstSynthesizer = try #require(controller.activeSpeechSynthesizer)

      // Replacing active playback retires the first synthesizer and allocates an isolated
      // second synthesizer so delayed callbacks from the retired synthesizer never kill active playback.
      let secondContext = AudioPlaybackContext(
        source: .dua, slot: .alert, event: Fixture.event(.maghrib))
      let secondRequest = AudioPlaybackRequest(
        speechText: AudioPlaybackController.duaText, language: "ar-SA", volume: 0,
        context: secondContext)
      controller.play(secondRequest)
      #expect(controller.state == .playing(secondContext))
      let secondSynthesizer = try #require(controller.activeSpeechSynthesizer)
      #expect(firstSynthesizer !== secondSynthesizer)
      #expect(controller.retiringSpeechSynthesizerCount == 1)

      // Exercise the actual retired-synthesizer `didStart` and `didCancel` cleanup paths.
      let staleUtterance = AVSpeechUtterance(string: "stale")
      controller.speechSynthesizer(firstSynthesizer, didStart: staleUtterance)
      controller.speechSynthesizer(firstSynthesizer, didCancel: staleUtterance)
      try await Task.sleep(for: .milliseconds(20))
      #expect(controller.retiringSpeechSynthesizerCount == 0)
      #expect(controller.state == .playing(secondContext))

      controller.stop()
      #expect(controller.state == .idle)
    } else {
      #expect(controller.state == .idle)
    }
  }

  /// An unknown speech language never enters `.playing` or falls back to an unrelated voice.
  @Test func speechWithUnavailableVoiceStaysIdle() {
    let controller = AudioPlaybackController()
    let context = AudioPlaybackContext(source: .dua, slot: .alert, event: Fixture.event(.asr))
    let request = AudioPlaybackRequest(
      speechText: "test", language: "xx-INVALID", volume: 0, context: context)
    controller.play(request)
    #expect(controller.state == .idle)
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
