"""Tests for check-site.py: each one builds a small site and sources in a scratch folder.

Run from the repository root (-B keeps Python from writing a __pycache__ folder here):

    python3 -B -m unittest discover -s scripts
"""
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "check-site.py"
SITE_URL = "https://salah-kit.github.io/Salah/"

# A page with the links every page of the real site has: home, the header's two pages, the
# stylesheet and the icon, each relative to the page's folder.
PAGE = (
    '<link rel="stylesheet" href="{root}site.css"><a href="{root}./">'
    '<img src="{root}app-icon.png" alt="">Salah</a>'
    '<a href="{root}support/">Support</a><a href="{root}privacy/">Privacy</a>'
)


class CheckSiteTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.site = self.root / "site"
        self.sources = self.root / "sources"
        self.sources.mkdir()
        self.write(self.site / "index.html", PAGE.format(root=""))
        self.write(self.site / "support" / "index.html", PAGE.format(root="../"))
        self.write(self.site / "privacy" / "index.html", PAGE.format(root="../"))
        self.write(self.site / "site.css", "body {}")
        self.write(self.site / "app-icon.png", "")

    def write(self, path, text):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def check(self):
        result = subprocess.run(
            [sys.executable, "-B", str(SCRIPT), str(self.site), "--sources", str(self.sources)],
            capture_output=True,
            text=True,
            check=False,
        )
        return result.returncode, result.stdout + result.stderr

    def assertPasses(self):
        status, output = self.check()
        self.assertEqual(status, 0, output)
        return output

    def assertFails(self, *messages):
        status, output = self.check()
        self.assertEqual(status, 1, output)
        for message in messages:
            self.assertIn(message, output)
        return output

    def test_a_complete_site_passes(self):
        output = self.assertPasses()
        self.assertIn("its 15 links resolve", output)

    def test_a_missing_page_fails_with_the_links_to_it(self):
        (self.site / "privacy" / "index.html").unlink()
        self.assertFails(
            "privacy/index.html: missing from the site",
            "index.html: privacy/ doesn't reach a file in the site",
            "support/index.html: ../privacy/ doesn't reach a file in the site",
        )

    def test_a_missing_stylesheet_or_icon_fails(self):
        (self.site / "site.css").unlink()
        (self.site / "app-icon.png").unlink()
        self.assertFails(
            "site.css: missing from the site",
            "app-icon.png: missing from the site",
            "support/index.html: ../app-icon.png doesn't reach a file in the site",
        )

    def test_a_link_to_a_missing_page_fails(self):
        self.write(self.site / "support" / "index.html", '<a href="../faq/">FAQ</a>')
        self.assertFails("support/index.html: ../faq/ doesn't reach a file in the site")

    def test_a_folder_without_an_index_is_not_a_page(self):
        (self.site / "faq").mkdir()
        self.write(self.site / "index.html", '<a href="faq/">FAQ</a>')
        self.assertFails("index.html: faq/ doesn't reach a file in the site")

    def test_a_final_slash_after_a_file_fails(self):
        self.write(self.site / "index.html", '<a href="site.css/">Styles</a>')
        self.assertFails("index.html: site.css/ doesn't reach a file in the site")

    def test_a_folder_without_its_final_slash_is_its_index(self):
        self.write(self.site / "index.html", '<a href="support">Support</a>')
        self.assertPasses()

    def test_a_link_that_leaves_the_site_fails(self):
        self.write(self.root / "outside.html", "")
        self.write(self.site / "privacy" / "index.html", '<a href="../../outside.html">Out</a>')
        self.assertFails("privacy/index.html: ../../outside.html doesn't reach a file in the site")

    def test_root_relative_links_need_the_base_path(self):
        self.write(self.site / "index.html", '<a href="/Salah/support/">S</a><a href="/support/">W</a>')
        output = self.assertFails("index.html: /support/ is outside /Salah/")
        self.assertNotIn("/Salah/support/ ", output)

    def test_fragments_queries_and_other_sites_are_left_alone(self):
        self.write(
            self.site / "index.html",
            '<a href="#top">Top</a><a href="?q=1">Query</a>'
            '<a href="https://example.com/missing/">Elsewhere</a>'
            '<a href="mailto:someone@example.com">Mail</a>',
        )
        self.assertPasses()

    def test_addresses_in_sources_that_are_pages_pass(self):
        self.write(
            self.sources / "App" / "Links.swift",
            f'let support = URL(string: "{SITE_URL}support/")\n'
            f'let privacy = "{SITE_URL}privacy"\n'
            f'let home = "{SITE_URL}"\n'
            f'let html = "<a href=\\"{SITE_URL}support/\\">Support</a>"\n',
        )
        self.write(self.sources / "README.md", f"See <{SITE_URL}privacy/#on-mac>, or {SITE_URL}.\n")
        output = self.assertPasses()
        self.assertIn("the 6 addresses", output)

    def test_an_address_in_a_source_that_isnt_a_page_fails(self):
        self.write(self.sources / "App" / "Links.swift", f'let faq = "{SITE_URL}faq/"\n')
        self.write(
            self.sources / "App" / "Localizable.xcstrings", f'{{"value": "{SITE_URL}help"}}\n'
        )
        self.assertFails(
            f"App/Links.swift: {SITE_URL}faq/ isn't a page on the site",
            f"App/Localizable.xcstrings: {SITE_URL}help isn't a page on the site",
        )

    def test_markdown_and_sentence_endings_end_an_address(self):
        self.write(
            self.sources / "README.md",
            f"Use `{SITE_URL}support/` or **{SITE_URL}privacy/**.\n"
            f"| Support | {SITE_URL}support/|\n"
            f"See {SITE_URL}privacy/! Or {SITE_URL}support/? Then {SITE_URL}support/;\n",
        )
        output = self.assertPasses()
        self.assertIn("the 6 addresses", output)

    def test_an_address_spelled_another_way_fails(self):
        self.write(
            self.sources / "App" / "Links.swift",
            'let a = "http://salah-kit.github.io/Salah/support/"\n'
            'let b = "https://salah-kit.github.io/salah/support/"\n',
        )
        self.assertFails(
            f"App/Links.swift: http://salah-kit.github.io/Salah/support/ should start with {SITE_URL}",
            f"App/Links.swift: https://salah-kit.github.io/salah/support/ should start with {SITE_URL}",
        )

    def test_names_must_match_in_case(self):
        # macOS's file system finds Support/ for support/; GitHub Pages doesn't.
        self.write(self.site / "index.html", '<a href="Support/">Support</a>')
        self.write(self.sources / "Links.swift", f'let a = "{SITE_URL}PRIVACY/"\n')
        self.assertFails(
            "index.html: Support/ doesn't reach a file in the site",
            f"Links.swift: {SITE_URL}PRIVACY/ isn't a page on the site",
        )

    def test_the_base_path_without_its_final_slash_is_the_home_page(self):
        self.write(self.site / "support" / "index.html", '<a href="/Salah">Home</a>')
        self.assertPasses()

    def test_build_products_are_not_sources(self):
        self.write(self.sources / ".build" / "Old.swift", f'"{SITE_URL}gone/"')
        self.write(self.sources / ".derived" / "Notes.md", f"{SITE_URL}gone/")
        self.write(self.sources / "build" / "Notes.md", f"{SITE_URL}gone/")
        self.write(self.sources / ".derivedData-ios" / "Notes.md", f"{SITE_URL}gone/")
        self.write(self.sources / ".baseline-failures" / "Notes.md", f"{SITE_URL}gone/")
        self.write(self.sources / "App" / "Notes.txt", f"{SITE_URL}gone/")
        self.assertPasses()

    def test_a_missing_site_folder_fails(self):
        shutil.rmtree(self.site)
        self.assertFails("isn't a folder; build the site with scripts/build-site.sh first")


if __name__ == "__main__":
    unittest.main()
