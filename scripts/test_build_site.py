"""Tests for build-site.sh and render-privacy.py.

A stand-in pandoc on PATH writes the privacy fragment, so these run without pandoc; the Site
workflow builds and checks the site with the real one. Run from the repository root (-B keeps
Python from writing a __pycache__ folder here):

    python3 -B -m unittest discover -s scripts
"""
import importlib.util
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPTS_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPTS_DIR.parent
SCRIPT = SCRIPTS_DIR / "build-site.sh"
PAGES = (
    "index.html",
    "ar/index.html",
    "support/index.html",
    "privacy/index.html",
    "site.css",
    "site.js",
    "app-icon.png",
    "assets/badges/app-store-en.svg",
    "assets/badges/app-store-ar.svg",
    "assets/fonts/markazi-text-latin.woff2",
    "assets/fonts/OFL.txt",
)
# Writes the fragment named by --output, recording the source it was given last.
FAKE_PANDOC = """#!/usr/bin/env python3
import sys
arguments = sys.argv[1:]
with open(arguments[arguments.index("--output") + 1], "w", encoding="utf-8") as page:
    page.write("<!doctype html><p>" + arguments[-1] + "</p>")
"""


def load_render_privacy():
    spec = importlib.util.spec_from_file_location("render_privacy", SCRIPTS_DIR / "render-privacy.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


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
        self.assertNotIn("{{", privacy)

    def test_a_relative_folder_is_relative_to_the_current_directory(self):
        status, output = self.build("nested/site", cwd=self.root)
        self.assertEqual(status, 0, output)
        self.assertBuilt(self.root / "nested" / "site")

    def test_store_download_copy_distinguishes_the_apple_tv_preview(self):
        site = self.root / "site"
        status, output = self.build(str(site))
        self.assertEqual(status, 0, output)
        for page, heading in (("index.html", "Apple TV preview"), ("ar/index.html", "معاينة إصدار Apple TV")):
            with self.subTest(page=page):
                html = (site / page).read_text(encoding="utf-8")
                lead = re.search(r'<p class="get-salah-lead">(.*?)</p>', html, re.DOTALL)
                self.assertIsNotNone(lead)
                self.assertNotIn("Apple TV", lead.group(1))
                self.assertTrue(f"<h3>{heading}</h3>" in html, f"Missing preview heading on {page}")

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


class RenderPrivacyTests(unittest.TestCase):
    def setUp(self):
        self.module = load_render_privacy()
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)

    def test_splits_effective_date_lead_toc_and_sections(self):
        fragment = (
            "<!-- leading comment -->\n"
            '<h1 id="salah-privacy-policy">Salah: Privacy Policy</h1>\n'
            "<p>Effective date: 2 December 2026</p>\n"
            "<p>Salah calculates prayer times on your device.</p>\n"
            '<h2 id="data-on-your-device">Data on your device</h2>\n'
            "<p>Stored locally.</p>\n"
            '<h2 id="apple-services-and-network-requests">Apple services and network\nrequests</h2>\n'
            "<p>Apple Maps.</p>\n"
            '<h2 id="on-mac">On Mac</h2>\n'
            "<p>Runs on your Mac.</p>\n"
        )
        effective, lead, toc, body = self.module.split_privacy_html(fragment)
        self.assertEqual(effective, '<p class="page-effective">Effective 2 December 2026</p>')
        self.assertEqual(lead, '<p class="page-lead">Salah calculates prayer times on your device.</p>')
        self.assertIn('href="#data-on-your-device" aria-current="true"', toc)
        self.assertIn(
            'href="#apple-services-and-network-requests">Apple services and network requests</a>',
            toc,
        )
        self.assertIn('href="#on-mac">On Mac</a>', toc)
        self.assertIn('<h2 id="data-on-your-device">Data on your device</h2>', body)
        self.assertIn('<h2 id="on-mac">On Mac</h2>', body)
        self.assertNotIn("Salah: Privacy Policy", body)

    def test_preserves_non_paragraph_preamble_and_handles_missing_ids(self):
        fragment = (
            "<h1>Salah: Privacy Policy</h1>\n"
            "<p>Effective date: 2 December 2026</p>\n"
            "<blockquote><p>Important summary.</p></blockquote>\n"
            "<ul>\n<li><p>First note.</p></li>\n</ul>\n"
            "<p>Lead after quote with <em>emphasis</em><br>and line break.</p>\n"
            "<h2>Data &lt;local&gt; Storage</h2>\n"
            "<p>Details.</p>\n"
        )
        effective, lead, toc, body = self.module.split_privacy_html(fragment)
        self.assertIn("Effective 2 December 2026", effective)
        self.assertIn("Lead after quote with <em>emphasis</em><br>and line break.", lead)
        self.assertNotIn("Lead after quote", body)
        self.assertIn("<blockquote><p>Important summary.</p></blockquote>", body)
        self.assertNotIn("Important summary.", lead)
        self.assertIn("<ul>\n<li><p>First note.</p></li>\n</ul>", body)
        self.assertNotIn("First note.", lead)
        self.assertIn('href="#data-local-storage"', toc)
        self.assertIn("Data &lt;local&gt; Storage", toc)
        self.assertIn('aria-labelledby="data-local-storage"', body)
        self.assertIn('<h2 id="data-local-storage">Data &lt;local&gt; Storage</h2>', body)

    def test_renders_real_template_without_leftover_placeholders(self):
        body_path = self.root / "fragment.html"
        out_path = self.root / "privacy" / "index.html"
        body_path.write_text(
            '<h1 id="salah-privacy-policy">Salah: Privacy Policy</h1>\n'
            "<p>Effective date: 2 December 2026</p>\n"
            "<p>Lead containing {{POLICY_BODY}} literally.</p>\n"
            '<h2 id="on-mac">On Mac</h2>\n'
            "<p>Mac details.</p>\n",
            encoding="utf-8",
        )
        status = self.module.main(
            [str(REPO_ROOT / "site" / "privacy.template.html"), str(body_path), str(out_path)]
        )
        self.assertEqual(status, 0)
        rendered = out_path.read_text(encoding="utf-8")
        self.assertIn("Effective 2 December 2026", rendered)
        self.assertIn('href="#on-mac" aria-current="true">On Mac</a>', rendered)
        # Single-pass replacement must not expand placeholder-like text inside lead content.
        self.assertIn("Lead containing {{POLICY_BODY}} literally.", rendered)
        self.assertNotIn("{{EFFECTIVE_DATE}}", rendered)
        self.assertNotIn("{{LEAD}}", rendered)
        self.assertNotIn("{{TOC}}", rendered)

    def test_fails_when_template_is_missing_a_placeholder(self):
        bad_template = self.root / "bad.html"
        bad_template.write_text("<html>{{EFFECTIVE_DATE}}{{LEAD}}{{POLICY_BODY}}</html>", encoding="utf-8")
        body_path = self.root / "fragment.html"
        body_path.write_text("<p>Body</p>", encoding="utf-8")
        out_path = self.root / "out.html"
        status = self.module.main([str(bad_template), str(body_path), str(out_path)])
        self.assertEqual(status, 1)
        self.assertFalse(out_path.exists())


if __name__ == "__main__":
    unittest.main()
