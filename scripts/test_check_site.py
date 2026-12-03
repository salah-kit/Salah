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

# A page with the links every page of the real site has: home, the header's pages,
# the stylesheet, script and icon, each relative to the page's folder.
PAGE = (
    '<link rel="stylesheet" href="{root}site.css"><a href="{root}./">'
    '<img src="{root}app-icon.png" alt="">Salah</a>'
    '<a href="{root}support/">Support</a><a href="{root}privacy/">Privacy</a>'
    '<a href="{root}ar/">العربية</a><script src="{root}site.js" defer></script>'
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
        self.write(self.site / "ar" / "index.html", PAGE.format(root="../"))
        self.write(self.site / "support" / "index.html", PAGE.format(root="../"))
        self.write(self.site / "privacy" / "index.html", PAGE.format(root="../"))
        self.write(self.site / "site.css", "body {}")
        self.write(self.site / "site.js", "")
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
        self.assertIn("its 28 links resolve", output)

    def test_a_missing_page_fails_with_the_links_to_it(self):
        (self.site / "privacy" / "index.html").unlink()
        self.assertFails(
            "privacy/index.html: missing from the site",
            "index.html: privacy/ doesn't reach a file in the site",
            "support/index.html: ../privacy/ doesn't reach a file in the site",
        )

    def test_a_missing_arabic_page_or_script_fails(self):
        (self.site / "ar" / "index.html").unlink()
        (self.site / "site.js").unlink()
        self.assertFails(
            "ar/index.html: missing from the site",
            "site.js: missing from the site",
            "index.html: ar/ doesn't reach a file in the site",
        )

    def test_a_missing_stylesheet_or_icon_fails(self):
        (self.site / "site.css").unlink()
        (self.site / "app-icon.png").unlink()
        self.assertFails(
            "site.css: missing from the site",
            "app-icon.png: missing from the site",
            "support/index.html: ../app-icon.png doesn't reach a file in the site",
        )

    def test_srcset_and_css_urls_pass_when_present_and_fail_when_broken(self):
        self.write(self.site / "assets" / "a-1x.webp", "")
        self.write(self.site / "assets" / "a-2x.webp", "")
        self.write(self.site / "assets" / "photo (1).webp", "")
        self.write(self.site / "assets" / "o'clock.webp", "")
        self.write(
            self.site / "index.html",
            '<picture><source srcset="assets/a-1x.webp 1x, assets/a-2x.webp 2x">'
            '<img src="app-icon.png"></picture>',
        )
        self.write(
            self.site / "site.css",
            '/* url("assets/commented-out.woff2") */\n'
            '.a { background: url("assets/photo (1).webp"); }\n'
            ".b { background: url('assets/a-1x.webp'); }\n"
            '.c { background: url("assets/o\'clock.webp"); }\n'
            '.d { background: url("data:image/gif;base64,R0lGODlhAQABAAAAACw="); }\n',
        )
        self.assertPasses()

        self.write(
            self.site / "index.html",
            '<picture><source srcset="assets/a-1x.webp 1x, assets/missing-dark.webp 2x">'
            '<img src="app-icon.png"></picture>',
        )
        self.write(
            self.site / "site.css",
            '@font-face { src: url("assets/fonts/missing (1).woff2") format("woff2"); }',
        )
        self.assertFails(
            "index.html: assets/missing-dark.webp doesn't reach a file in the site",
            "site.css: assets/fonts/missing (1).woff2 doesn't reach a file in the site",
        )

    def test_absolute_self_site_urls_in_html_are_validated(self):
        self.write(
            self.site / "index.html",
            f'<link rel="canonical" href="{SITE_URL}">'
            f'<link rel="alternate" hreflang="ar" href="{SITE_URL}ar/">'
            '<a href="https://salah-kit.github.io/SalahTimes/">Sibling repo</a>',
        )
        self.assertPasses()

        self.write(
            self.site / "index.html",
            '<link rel="canonical" href="http://salah-kit.github.io/Salah/">'
            f'<link rel="alternate" hreflang="ar" href="{SITE_URL}arabic/">'
            '<a href="https://salah-kit.github.io/Salah">No slash</a>'
            '<a href="https://salah-kit.github.io/salah/support/">Wrong case</a>'
            '<a href="https://salah-kit.github.io//Salah/support/">Double slash</a>'
            '<a href="https://salah-kit.github.io:443/Salah/missing/">Port</a>'
            '<a href="//salah-kit.github.io/Salah/missing/">Scheme relative</a>',
        )
        self.assertFails(
            f"index.html: http://salah-kit.github.io/Salah/ should start with {SITE_URL}",
            f"index.html: {SITE_URL}arabic/ isn't a page on the site",
            f"index.html: https://salah-kit.github.io/Salah should start with {SITE_URL}",
            f"index.html: https://salah-kit.github.io/salah/support/ should start with {SITE_URL}",
            f"index.html: https://salah-kit.github.io//Salah/support/ should start with {SITE_URL}",
            f"index.html: https://salah-kit.github.io:443/Salah/missing/ should start with {SITE_URL}",
            f"index.html: //salah-kit.github.io/Salah/missing/ should start with {SITE_URL}",
        )

    def test_funding_links_are_allowed_on_home_only(self):
        self.write(
            self.site / "index.html",
            '<a href="https://www.buymeacoffee.com/omar.hanafy">Coffee</a>',
        )
        self.write(
            self.site / "ar" / "index.html",
            '<a href="https://www.buymeacoffee.com/omar.hanafy">قهوة</a>',
        )
        # Non-funding GitHub paths with a similar prefix must not be rejected.
        self.write(
            self.site / "support" / "index.html",
            '<a href="https://github.com/sponsorships">Docs</a>',
        )
        self.assertPasses()

        # Any non-home page (including future pages like ar/support/) must reject funding links,
        # including ports, subdomains, trailing dots, whitespace, and double slashes.
        self.write(
            self.site / "support" / "index.html",
            '<a href=" https://buymeacoffee.com:443/omar.hanafy ">A</a>'
            '<a href="https://app.buymeacoffee.com./omar.hanafy">B</a>',
        )
        self.write(
            self.site / "privacy" / "index.html",
            '<a href="https://github.com//sponsors/omar-hanafy">C</a>'
            '<a href="https://sponsors.github.com/omar-hanafy">D</a>',
        )
        self.write(
            self.site / "ar" / "support" / "index.html",
            '<a href="https://m.patreon.com/omar">E</a>',
        )
        self.assertFails(
            "support/index.html: funding link  https://buymeacoffee.com:443/omar.hanafy  is not allowed on this page",
            "support/index.html: funding link https://app.buymeacoffee.com./omar.hanafy is not allowed on this page",
            "privacy/index.html: funding link https://github.com//sponsors/omar-hanafy is not allowed on this page",
            "privacy/index.html: funding link https://sponsors.github.com/omar-hanafy is not allowed on this page",
            "ar/support/index.html: funding link https://m.patreon.com/omar is not allowed on this page",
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
            f'let arabic = "{SITE_URL}ar/"\n'
            f'let home = "{SITE_URL}"\n'
            f'let html = "<a href=\\"{SITE_URL}support/\\">Support</a>"\n',
        )
        self.write(self.sources / "README.md", f"See <{SITE_URL}privacy/#on-mac>, or {SITE_URL}.\n")
        output = self.assertPasses()
        self.assertIn("the 7 addresses", output)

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
