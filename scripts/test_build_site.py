"""Tests for build-site.sh's output folder: what it builds, and what it refuses to replace.

A stand-in pandoc on PATH writes each page, so these run without pandoc; the Site workflow
builds and checks the site with the real one. Run from the repository root (-B keeps Python
from writing a __pycache__ folder here):

    python3 -B -m unittest discover -s scripts
"""
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "build-site.sh"
PAGES = ("index.html", "support/index.html", "privacy/index.html", "site.css", "app-icon.png")
# Writes the page named by --output, recording the source it was given last.
FAKE_PANDOC = """#!/usr/bin/env python3
import sys
arguments = sys.argv[1:]
with open(arguments[arguments.index("--output") + 1], "w", encoding="utf-8") as page:
    page.write("<!doctype html><p>" + arguments[-1] + "</p>")
"""


class BuildSiteTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        tools = self.root / "tools"
        tools.mkdir()
        pandoc = tools / "pandoc"
        pandoc.write_text(FAKE_PANDOC, encoding="utf-8")
        pandoc.chmod(0o755)
        self.environment = dict(os.environ, PATH=f"{tools}{os.pathsep}{os.environ['PATH']}")

    def build(self, *arguments, cwd=None):
        result = subprocess.run(
            ["bash", str(SCRIPT), *arguments],
            cwd=cwd or self.root,
            env=self.environment,
            capture_output=True,
            text=True,
            check=False,
        )
        return result.returncode, result.stdout + result.stderr

    def assertBuilt(self, folder):
        for name in PAGES:
            self.assertTrue((folder / name).is_file(), f"{name} is missing from {folder}")

    def test_builds_every_page_into_a_new_folder(self):
        status, output = self.build(str(self.root / "site"))
        self.assertEqual(status, 0, output)
        self.assertBuilt(self.root / "site")
        privacy = (self.root / "site" / "privacy" / "index.html").read_text(encoding="utf-8")
        self.assertIn("docs/privacy.md", privacy)

    def test_a_relative_folder_is_relative_to_the_current_directory(self):
        status, output = self.build("nested/site", cwd=self.root)
        self.assertEqual(status, 0, output)
        self.assertBuilt(self.root / "nested" / "site")

    def test_builds_into_an_empty_folder(self):
        (self.root / "empty").mkdir()
        status, output = self.build(str(self.root / "empty"))
        self.assertEqual(status, 0, output)
        self.assertBuilt(self.root / "empty")

    def test_replaces_its_own_earlier_output(self):
        site = self.root / "site"
        status, output = self.build(str(site))
        self.assertEqual(status, 0, output)
        (site / "faq").mkdir()
        (site / "faq" / "index.html").write_text("a page taken out of the sources")
        status, output = self.build(str(site))
        self.assertEqual(status, 0, output)
        self.assertBuilt(site)
        self.assertFalse((site / "faq").exists())

    def test_refuses_a_folder_it_did_not_make(self):
        sources = self.root / "sources"
        sources.mkdir()
        (sources / "support.md").write_text("an edit that isn't committed yet")
        status, output = self.build(str(sources))
        self.assertEqual(status, 1, output)
        self.assertIn("has files that build-site.sh didn't make", output)
        self.assertEqual((sources / "support.md").read_text(), "an edit that isn't committed yet")

    def test_refuses_a_file(self):
        file = self.root / "site"
        file.write_text("not a folder")
        status, output = self.build(str(file))
        self.assertEqual(status, 1, output)
        self.assertIn("isn't a folder", output)
        self.assertEqual(file.read_text(), "not a folder")

    def test_refuses_a_link_to_a_folder_with_or_without_a_final_slash(self):
        # An empty target would pass the other checks, so only the link rule refuses it.
        target = self.root / "target"
        target.mkdir()
        (self.root / "site").symlink_to(target)
        for argument in (str(self.root / "site"), str(self.root / "site") + "/"):
            status, output = self.build(argument)
            self.assertEqual(status, 1, output)
            self.assertIn("isn't a folder", output)
            self.assertTrue(target.is_dir())
            self.assertTrue((self.root / "site").is_symlink())


if __name__ == "__main__":
    unittest.main()
