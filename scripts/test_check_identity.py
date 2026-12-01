"""Tests for check-identity.py: each one builds bundles and entitlements in a scratch folder.

Run from the repository root (-B keeps Python from writing a __pycache__ folder here):

    python3 -B -m unittest discover -s scripts
"""
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "check-identity.py"
GROUP = "group.com.example.Salah"
APP = "com.example.Salah"


class CheckIdentityTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)

    def bundle(self, name, identifier, group=GROUP, mac=False, platforms=None):
        info = self.root / name / ("Contents/Info.plist" if mac else "Info.plist")
        info.parent.mkdir(parents=True, exist_ok=True)
        values = {"CFBundleIdentifier": identifier}
        if platforms is not None:
            values["CFBundleSupportedPlatforms"] = platforms
        if group:
            values["AppGroupIdentifier"] = group
        # Xcode writes a device bundle's Info.plist in the binary format.
        info.write_bytes(plistlib.dumps(values, fmt=plistlib.FMT_BINARY))
        return self.root / name

    def entitlements(self, name, groups):
        path = self.root / name
        path.write_bytes(plistlib.dumps({"com.apple.security.application-groups": groups}))
        return path

    def check(self, *arguments):
        result = subprocess.run(
            [sys.executable, "-B", "-I", str(SCRIPT), GROUP, *map(str, arguments)],
            capture_output=True,
            text=True,
        )
        return result.returncode, result.stdout.strip(), result.stderr.strip()

    def test_mac_can_request_permission_to_pause_music(self):
        path = SCRIPT.parent.parent / "Salah" / "Salah.entitlements"
        with path.open("rb") as source:
            entitlements = plistlib.load(source)
        self.assertIs(entitlements.get("com.apple.security.automation.apple-events"), True)
        self.assertEqual(
            entitlements["com.apple.security.scripting-targets"]["com.apple.Music"],
            ["com.apple.Music.playback"],
        )

    def test_bundles_and_entitlements_that_agree_pass(self):
        app = self.bundle("Salah.app", APP, mac=True)
        widgets = self.bundle("Widgets.appex", f"{APP}.Widgets")
        granted = self.entitlements("App.xcent", [GROUP])
        self.assertEqual(
            self.check(f"{app}={APP}", f"{widgets}={APP}.Widgets", granted), (0, "", "")
        )

    def test_another_bundle_identifier_fails(self):
        app = self.bundle("Salah.app", "com.omarkhaled.salah")
        self.assertEqual(
            self.check(f"{app}={APP}"), (1, "", f"{app} is com.omarkhaled.salah, not {APP}.")
        )

    def test_tvos_extension_has_one_component_after_its_containing_app(self):
        for platform in ("AppleTVOS", "AppleTVSimulator"):
            with self.subTest(platform=platform):
                app = self.bundle("SalahTV.app", APP, platforms=[platform])
                extension = self.bundle(
                    "SalahTV.app/PlugIns/TopShelf.appex", f"{APP}.TopShelf", platforms=[platform]
                )
                self.assertEqual(
                    self.check(f"{app}={APP}", f"{extension}={APP}.TopShelf"), (0, "", "")
                )

    def test_tvos_rejects_a_nested_or_wrong_extension_suffix_even_when_expected(self):
        self.bundle("SalahTV.app", APP, platforms=["AppleTVOS"])
        for identifier in (f"{APP}.tvOS.TopShelf", "com.example.Other.TopShelf", APP, f"{APP}."):
            with self.subTest(identifier=identifier):
                extension = self.bundle(
                    "SalahTV.app/PlugIns/TopShelf.appex", identifier, platforms=["AppleTVOS"]
                )
                self.assertEqual(
                    self.check(f"{extension}={identifier}"),
                    (1, "", f"{extension} must use a single-component suffix after its "
                     f"containing app identifier {APP}."),
                )

    def test_ios_requires_single_component_extension_suffix(self):
        for platform in ("iPhoneOS", "iPhoneSimulator"):
            with self.subTest(platform=platform):
                self.bundle("SalahIOS.app", APP, platforms=[platform])
                valid = self.bundle(
                    "SalahIOS.app/PlugIns/Widgets.appex", f"{APP}.Widgets",
                    platforms=[platform],
                )
                self.assertEqual(self.check(f"{valid}={APP}.Widgets"), (0, "", ""))
                nested = self.bundle(
                    "SalahIOS.app/PlugIns/NestedWidgets.appex", f"{APP}.iOS.Widgets",
                    platforms=[platform],
                )
                self.assertEqual(
                    self.check(f"{nested}={APP}.iOS.Widgets"),
                    (1, "", f"{nested} must use a single-component suffix after its "
                     f"containing app identifier {APP}."),
                )

    def test_macos_requires_single_component_extension_suffix(self):
        self.bundle("Salah.app", APP, mac=True)
        valid = self.bundle("Salah.app/Contents/PlugIns/Widgets.appex", f"{APP}.Widgets", mac=True)
        self.assertEqual(self.check(f"{valid}={APP}.Widgets"), (0, "", ""))
        nested = self.bundle(
            "Salah.app/Contents/PlugIns/Nested.appex", f"{APP}.macOS.Widgets", mac=True
        )
        self.assertEqual(
            self.check(f"{nested}={APP}.macOS.Widgets"),
            (1, "", f"{nested} must use a single-component suffix after its "
             f"containing app identifier {APP}."),
        )

    def test_a_bundle_that_names_another_group_or_none_fails(self):
        other = self.bundle("Other.app", APP, group="group.com.omarkhaled.salah")
        none = self.bundle("None.app", APP, group=None)
        self.assertEqual(
            self.check(f"{other}={APP}", f"{none}={APP}"),
            (
                1,
                "",
                f"{other} names the App Group group.com.omarkhaled.salah, not {GROUP}.\n"
                f"{none} names no App Group, not {GROUP}.",
            ),
        )

    def test_entitlements_without_the_group_fail(self):
        missing = self.entitlements("Missing.xcent", ["group.com.example.Other"])
        self.assertEqual(
            self.check(missing), (1, "", f"{missing} doesn't grant the App Group {GROUP}.")
        )

    def test_a_bundle_without_an_identifier_fails(self):
        info = self.root / "Bare.app" / "Info.plist"
        info.parent.mkdir()
        info.write_bytes(plistlib.dumps({"AppGroupIdentifier": GROUP}))
        self.assertEqual(
            self.check(f"{info.parent}={APP}"),
            (1, "", f"{info.parent} has no bundle identifier, not {APP}."),
        )

    def test_a_file_that_isnt_a_property_list_is_one_line_of_error(self):
        truncated = self.root / "Truncated.xcent"
        truncated.write_text('<?xml version="1.0"?><plist version="1.0"><dict><key>com.apple')
        binary = self.root / "Binary.xcent"
        binary.write_bytes(b"bplist00 truncated")
        array = self.root / "Array.xcent"
        array.write_bytes(plistlib.dumps([GROUP]))
        for path, problem in (
            (truncated, "isn't a property list: "),
            (binary, "isn't a property list: "),
            (array, "isn't a property list dictionary."),
        ):
            code, output, error = self.check(path)
            self.assertEqual((code, output), (1, ""))
            self.assertTrue(error.startswith(f"{path} {problem}"), error)
            self.assertEqual(len(error.splitlines()), 1, error)

    def test_a_missing_bundle_is_an_error(self):
        code, output, error = self.check(f"{self.root / 'Gone.app'}={APP}")
        self.assertEqual((code, output), (1, ""))
        self.assertIn("Gone.app", error)


if __name__ == "__main__":
    unittest.main()
