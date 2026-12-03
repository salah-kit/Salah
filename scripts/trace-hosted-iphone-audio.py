"""Add timing markers to a disposable runner checkout before its native audio test."""

from pathlib import Path
import sys


def trace_region(path, start, end, markers):
    text = path.read_text()
    first = text.index(start)
    last = text.index(end, first)
    region = text[first:last]
    for anchor, name in markers:
        if region.count(anchor) != 1:
            raise ValueError(f"Expected one {anchor!r} in {start!r}")
        indent = anchor[: len(anchor) - len(anchor.lstrip())]
        region = region.replace(anchor, f'{indent}NSLog("SALAH_AUDIO_PHASE {name}")\n{anchor}')
    path.write_text(text[:first] + region + text[last:])


root = Path(sys.argv[1])
service = root / "SalahIOS/Data/Audio/IOSAudioService.swift"
tests = root / "SalahIOSTests/ServicePolicyTests.swift"
trace_region(tests, "  func nativePlaybackPublishesLocalizedDua", "  /// Ending the audio session", [
    ("    let files =", "test began"),
    ("    let filename =", "import fixture"),
    ("    let audio =", "init service"),
    ("    defer { audio.stop() }", "service created"),
    ("    audio.play(.custom(legacy", "try long recording"),
    ("    audio.play(.none", "try silent recording"),
    ("    audio.play(.custom(filename", "play adhan"),
    ("    #expect(audio.hasQueuedDua)", "adhan play returned"),
    ("    #expect(audio.errorMessage == nil)", "wait for dua returned"),
    ("    let staleSynthesizer =", "create stale synthesizer"),
    ("    let staleUtterance =", "stale synthesizer created"),
    ("    try await Task.sleep(for: .milliseconds(20))", "wait for stale callbacks"),
    ("    audio.stop()\n", "explicit stop"),
    ("    #expect(!audio.isPlaying && !audio.isPlayingDua", "explicit stop returned"),
])
text = tests.read_text()
start = text.index("  func nativePlaybackPublishesLocalizedDua")
end = text.index("  /// Ending the audio session", start)
assert text[start:end].count("    defer { audio.stop() }") == 1
tests.write_text(text[:start] + text[start:end].replace("    defer { audio.stop() }",
    '    defer {\n      NSLog("SALAH_AUDIO_PHASE deferred stop")\n      audio.stop()\n'
    '      NSLog("SALAH_AUDIO_PHASE deferred stop returned")\n    }') + text[end:])
trace_region(service, "  private func halt()", "  private func start(", [
    ("    player?.stop()", "player stop"),
    ("    retireActiveSpeechSynthesizer()", "retire active speech"),
    ("    MPNowPlayingInfoCenter", "clear now playing"),
    ("    updatePlayback(false)", "now playing cleared"),
])
trace_region(service, "  private func start(", "  func audioPlayerDidFinishPlaying", [
    ("      let player =", "open player"),
    ("      try AVAudioSession.sharedInstance()", "set audio category"),
    ("      try session.activate()", "activate session"),
    ("      player.prepareToPlay()", "prepare player"),
    ("      guard player.play()", "start player"),
    ("      hasQueuedDua =", "player running"),
])
trace_region(service, "  func audioPlayerDidFinishPlaying", "  func audioPlayerDecodeError", [
    ("    guard self.player === player", "player finished delegate"),
    ("      guard\n        let voice", "look up Arabic voice"),
    ("      hasQueuedDua = false", "Arabic voice available"),
    ("        MPNowPlayingInfoCenter", "publish dua now playing"),
    ("      let utterance =", "create dua utterance"),
    ("      let synthesizer =", "create dua synthesizer"),
    ("      synthesizer.delegate =", "dua synthesizer created"),
    ("      synthesizer.speak(utterance)", "speak dua"),
    ("      onPlaybackChanged?(true)", "speak returned"),
])
trace_region(service, "  private func retireActiveSpeechSynthesizer", "  private func handleStartedSpeech", [
    ("    synthesizer.stopSpeaking(at: .immediate)", "stop speaking"),
])
