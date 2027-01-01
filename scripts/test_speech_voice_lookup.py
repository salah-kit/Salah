"""Only SpeechVoice.swift may ask the system for a voice.

The system holds up whoever asks until a service answers, and that has taken minutes
(https://github.com/salah-kit/Salah/issues/101). SpeechVoice.find(for:) waits on a thread of
its own, so nothing else asks, tests included. CI runs this with the scripts' other tests.
"""

import os
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LOOKUP = "SalahIOS/Data/Audio/SpeechVoice.swift"
# The tests' stand-in for the system's side of a lookup.
STAND_IN = "SalahTests/Support/HeldVoiceLookup.swift"
# Git ignores these, and every folder whose name starts with a dot.
BUILD_PRODUCTS = {"DerivedData", "build"}

# The system's voices by name, and a voice made where Swift knows the type already.
LOOKS_UP = re.compile(
    r"\bAVSpeechSynthesisVoice\b"
    r"|\bNSSpeechSynthesizer\b"
    r"|\bspeechVoices\b"
    r"|(?<!\w)\.init\(\s*(?:language|identifier)\s*:"
)
# Outside the lookup's own file, also a voice that's handed to an utterance or a SpeechVoice.
ASKS = re.compile(LOOKS_UP.pattern + r"|\.voice\s*=(?!=)|\bSpeechVoice(?:\.init)?\s*\(")


def swift_files():
    for folder, folders, names in os.walk(ROOT):
        folders[:] = [
            name for name in folders if not name.startswith(".") and name not in BUILD_PRODUCTS
        ]
        for name in names:
            if name.endswith(".swift"):
                path = Path(folder, name)
                yield path.relative_to(ROOT).as_posix(), path.read_text(encoding="utf-8")


class SpeechVoiceLookupTests(unittest.TestCase):
    def test_nothing_else_asks_the_system_for_a_voice(self):
        asking = [
            f"{path}:{text.count(chr(10), 0, match.start()) + 1}"
            for path, text in swift_files()
            if path not in (LOOKUP, STAND_IN)
            for match in ASKS.finditer(text)
        ]
        self.assertEqual(
            asking,
            [],
            "Asking the system for a voice can hold up the app for minutes. Use "
            "SpeechVoice.find(for:) instead. If this isn't about a voice, name the type, as in "
            "Locale(identifier:).",
        )

    def test_the_lookup_itself_asks_only_on_its_own_thread(self):
        text = (ROOT / LOOKUP).read_text(encoding="utf-8")
        thread = "Thread.detachNewThread {"
        self.assertEqual(text.count(thread), 1, LOOKUP)
        start = end = text.index(thread) + len(thread)
        depth = 1
        while depth:
            depth += {"{": 1, "}": -1}.get(text[end], 0)
            end += 1
        self.assertRegex(text[start:end], LOOKS_UP)
        # Elsewhere the file may say that something is a voice, and nothing more.
        elsewhere = re.sub(r": AVSpeechSynthesisVoice(?=[)\n])", "", text[:start] + text[end:])
        self.assertNotRegex(
            elsewhere,
            LOOKS_UP,
            "Whoever asks the system for a voice stands still until it answers, so only the "
            "thread that find(for:) starts may ask.",
        )

    def test_the_stand_in_is_where_this_expects_it(self):
        self.assertRegex((ROOT / STAND_IN).read_text(encoding="utf-8"), ASKS)

    def test_ways_to_ask_are_seen(self):
        for line in (
            'AVSpeechSynthesisVoice(language: "ar-SA")',
            'AVSpeechSynthesisVoice.init(language: "ar-SA")',
            'AVSpeechSynthesisVoice(\n      language: "ar-SA")',
            'AVFAudio.AVSpeechSynthesisVoice(identifier: "voice")',
            "AVSpeechSynthesisVoice.speechVoices()",
            "typealias Voice = AVSpeechSynthesisVoice",
            'utterance.voice = .init(language: "ar-SA")',
            "utterance.voice = chosen ?? .init(identifier: id)",
            "utterance.voice = custom ? .init(\n      identifier: id) : nil",
            "utterance.voice = chosen",
            "utterance.voice.map { type(of: $0).speechVoices() }",
            'extension AVSpeechUtterance { func setUp() { voice = .init(language: "ar") } }',
            'speakDua(in: .init(.init(language: "ar-SA")!))',
            'SpeechVoice(.init(identifier: "voice")!)',
            'SpeechVoice.init(.init(identifier: "voice")!)',
            'let found: SpeechVoice = .init(.init(language: "ar-SA")!)',
            "NSSpeechSynthesizer(voice: nil)",
        ):
            self.assertRegex(line, ASKS)

    def test_other_code_is_left_alone(self):
        for line in (
            'await SpeechVoice.find(for: "ar-SA")',
            "private func speakDua(in voice: SpeechVoice) {",
            "if let voice { speak(text, in: voice) }",
            "if utterance.voice == nil { return }",
            "AVSpeechSynthesizer()",
            'AVSpeechUtterance(string: "old")',
            "zones.map(TimeZoneChoice.init(identifier:))",
            'Locale(identifier: "ar")',
            "Copy.init(language: .arabic)",
        ):
            self.assertNotRegex(line, ASKS)


if __name__ == "__main__":
    unittest.main()
