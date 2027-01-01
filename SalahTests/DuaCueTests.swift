import AVFoundation
import Foundation
import Testing

/// When the du'a after a recording starts, and when it doesn't. All four apps use the same cue.
@Suite("The cue for the du'a")
@MainActor
struct DuaCueTests {
  /// What a cue decided: whether the du'a starts.
  private final class Decisions { var all: [Bool] = [] }

  /// A cue whose lookup stays open, so the test gives the answer itself.
  private func cue(longestSilence: Duration = .seconds(60)) -> (DuaCue, Decisions) {
    let decisions = Decisions()
    let cue = DuaCue(
      longestSilence: longestSilence,
      findVoice: { _ in
        try? await Task.sleep(for: .seconds(120))
        return nil
      },
      decide: { decisions.all.append($0 != nil) })
    return (cue, decisions)
  }

  @Test func theDuaStartsAsTheRecordingEnds() {
    let (cue, decisions) = cue()
    #expect(!cue.isReady)
    cue.answered(.standIn)
    #expect(decisions.all.isEmpty && cue.isReady)
    cue.recordingEnded()
    #expect(decisions.all == [true])
    #expect(cue.silence == nil && !cue.isReady)
  }

  @Test func aVoiceFoundDuringTheSilenceStartsTheDua() {
    let (cue, decisions) = cue()
    cue.recordingEnded()
    #expect(decisions.all.isEmpty && cue.silence != nil)
    // In time or too late? Nobody knows yet.
    #expect(!cue.isReady)
    cue.answered(.standIn)
    #expect(decisions.all == [true])
    #expect(cue.silence == nil && !cue.isReady)
  }

  @Test(arguments: [true, false])
  func withoutAVoiceThereIsNoDua(whileTheRecordingPlays: Bool) {
    let (cue, decisions) = cue()
    if !whileTheRecordingPlays { cue.recordingEnded() }
    cue.answered(nil)
    #expect(decisions.all == [false] && !cue.isReady)
    cue.recordingEnded()
    #expect(decisions.all == [false])
  }

  @Test func theSilenceEndsWithoutTheDua() async {
    let (cue, decisions) = cue(longestSilence: .milliseconds(10))
    cue.recordingEnded()
    #expect(await eventually { !decisions.all.isEmpty })
    cue.answered(.standIn)
    #expect(decisions.all == [false])
  }

  /// iOS can suspend Salah during the silence, for hours. When it goes on, the answer and the
  /// end of the silence are both due, and the answer can come first.
  @Test func anAnswerAfterTheSilenceStartsNothingThoughTheTimerHasNotRun() {
    let (cue, decisions) = cue(longestSilence: .milliseconds(10))
    cue.recordingEnded()
    // Nothing else runs on the main actor meanwhile, so the timer can't.
    Thread.sleep(forTimeInterval: 0.05)
    #expect(decisions.all.isEmpty)
    cue.answered(.standIn)
    #expect(decisions.all == [false])
  }

  @Test(arguments: [true, false])
  func aCancelledCueDecidesNothing(whileTheRecordingPlays: Bool) async {
    let (cue, decisions) = cue(longestSilence: .milliseconds(10))
    if !whileTheRecordingPlays { cue.recordingEnded() }
    cue.cancel()
    try? await Task.sleep(for: .milliseconds(50))
    cue.answered(.standIn)
    #expect(!cue.isReady)
    cue.recordingEnded()
    #expect(decisions.all.isEmpty && cue.silence == nil)
  }

  @Test func aCancelledCueIsReadyNoLonger() {
    let (cue, decisions) = cue()
    cue.answered(.standIn)
    #expect(cue.isReady)
    cue.cancel()
    #expect(!cue.isReady)
    cue.recordingEnded()
    #expect(decisions.all.isEmpty)
  }

  @Test func theDuaIsSpokenInTheVoiceThatWasFound() {
    let utterance = SpeechVoice.standIn.utterance("text", volume: 0.5)
    #expect(utterance.voice != nil)
    #expect(utterance.speechString == "text" && utterance.volume == 0.5 && utterance.rate == 0.42)
  }

  @Test(.timeLimit(.minutes(1))) func theVoiceIsLookedUpWhileTheRecordingPlays() async {
    let (asked, ask) = AsyncStream<String>.makeStream()
    let decisions = Decisions()
    let cue = DuaCue(
      findVoice: {
        ask.yield($0)
        return .standIn
      },
      decide: { decisions.all.append($0 != nil) })
    var languages = asked.makeAsyncIterator()
    #expect(await languages.next() == "ar-SA")
    #expect(decisions.all.isEmpty)
    cue.recordingEnded()
    #expect(await eventually { decisions.all == [true] })
  }
}
