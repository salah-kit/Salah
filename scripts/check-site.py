#!/usr/bin/env python3
"""Checks the website that build-site.sh built. The Site workflow runs it on every pull
request and push to main.

    python3 -B scripts/check-site.py [site-directory] [--sources directory]

It checks that:
- the home, support and privacy pages, the stylesheet and the icon are there;
- every relative link and image in the pages reaches a file in the site;
- every address on the site that the repository's Swift sources, string catalogs and
  Markdown name is spelled https://salah-kit.github.io/Salah/... and is a page the site has,
  so an app or a document can't link to a page that doesn't exist.

Names must match in case, as GitHub Pages matches them, even on a file system that ignores
case. The site directory defaults to .build/site in the repository, and --sources to the
repository; a relative path is relative to the current directory. It needs only the standard
library.
"""

from __future__ import annotations

import argparse
import os
import posixpath
import re
import sys
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parent.parent
SITE_URL = "https://salah-kit.github.io/Salah/"
# The site's base path when GitHub Pages serves it, which a root-relative link starts with.
BASE_PATH = "/Salah/"
REQUIRED = ("index.html", "support/index.html", "privacy/index.html", "site.css", "app-icon.png")
# Any spelling of an address on the site, so http:// or another case is caught too. An address
# ends at whitespace, a quote, a bracket, a backslash (an escaped quote in Swift), or one of
# Markdown's `, * and |.
SITE_ADDRESS = re.compile(
    r"https?://salah-kit\.github\.io/salah/[^\s\"'<>()\[\]\\`*|]*", re.IGNORECASE
)
# Punctuation that can end a sentence right after an address.
TRAILING_PUNCTUATION = ".,;:!?"
SOURCE_SUFFIXES = {".swift", ".xcstrings", ".md"}
# Build products, test output, dependencies and version control, which hold none of the
# repository's sources (.gitignore lists them).
SKIPPED_DIRECTORIES = {
    ".git",
    ".build",
    "build",
    ".derived",
    "DerivedData",
    ".baseline-failures",
    ".swiftpm",
    "node_modules",
}
SKIPPED_PREFIXES = (".derivedData",)


class LinkCollector(HTMLParser):
    """Collects every href and src in a page."""

    def __init__(self) -> None:
        super().__init__()
        self.links: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        for name, value in attrs:
            if name in ("href", "src") and value is not None:
                self.links.append(value)


def spelled_as_on_disk(site: Path, target: Path) -> bool:
    """Whether every name from the site's folder down to target exists, spelled as on disk."""
    folder = site
    for name in target.relative_to(site).parts:
        if not folder.is_dir() or name not in os.listdir(folder):
            return False
        folder = folder / name
    return True


def page_for(site: Path, path: str) -> Path | None:
    """The file GitHub Pages serves for a path inside the site, or None when there's none.

    A path that names a folder, with or without its final slash, is served as the folder's
    index.html, as GitHub Pages does. A path with a final slash must name a folder.
    """
    target = (site / path).resolve()
    if target != site and site not in target.parents:
        return None
    if not spelled_as_on_disk(site, target):
        return None
    if target.is_dir():
        index = target / "index.html"
        return index if index.is_file() else None
    if path.endswith("/"):
        return None
    return target if target.is_file() else None


def check_pages(site: Path, problems: list[str]) -> int:
    """Checks the required files and each page's relative links; returns the links checked."""
    for required in REQUIRED:
        if page_for(site, required) is None:
            problems.append(f"{required}: missing from the site")

    checked = 0
    for page in sorted(site.rglob("*.html")):
        collector = LinkCollector()
        collector.feed(page.read_text(encoding="utf-8"))
        name = page.relative_to(site).as_posix()
        folder = page.parent.relative_to(site).as_posix()
        for link in collector.links:
            parts = urlsplit(link)
            if parts.scheme or parts.netloc:
                continue  # Another site: this check covers the links inside this one.
            checked += 1
            path = unquote(parts.path)
            if not path:
                continue  # A fragment or a query on the page itself.
            if path.startswith("/"):
                if path == BASE_PATH.rstrip("/"):
                    relative = ""  # GitHub Pages redirects the base path to the home page.
                elif path.startswith(BASE_PATH):
                    relative = path[len(BASE_PATH) :]
                else:
                    problems.append(f"{name}: {link} is outside {BASE_PATH}")
                    continue
            else:
                # posixpath.join keeps a final slash, which page_for needs.
                relative = posixpath.join(folder, path)
            if page_for(site, relative) is None:
                problems.append(f"{name}: {link} doesn't reach a file in the site")
    return checked


def source_files(sources: Path):
    """The repository's files that can name an address on the site, in a stable order."""
    for folder, directories, files in os.walk(sources):
        # Pruned in place, so the walk never enters a build product's folder.
        directories[:] = sorted(
            directory
            for directory in directories
            if directory not in SKIPPED_DIRECTORIES and not directory.startswith(SKIPPED_PREFIXES)
        )
        for file in sorted(files):
            path = Path(folder) / file
            if path.suffix in SOURCE_SUFFIXES:
                yield path


def check_addresses(site: Path, sources: Path, problems: list[str]) -> int:
    """Checks each address on the site that the sources name; returns how many there were."""
    checked = 0
    for path in source_files(sources):
        text = path.read_text(encoding="utf-8", errors="replace")
        name = path.relative_to(sources).as_posix()
        for match in SITE_ADDRESS.finditer(text):
            address = match.group(0).rstrip(TRAILING_PUNCTUATION)
            checked += 1
            if not address.startswith(SITE_URL):
                problems.append(f"{name}: {address} should start with {SITE_URL}")
                continue
            relative = unquote(urlsplit(address).path)[len(BASE_PATH) :]
            if page_for(site, relative) is None:
                problems.append(f"{name}: {address} isn't a page on the site")
    return checked


def main(arguments: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Checks the website build-site.sh built.")
    parser.add_argument("site", nargs="?", default=str(ROOT / ".build" / "site"))
    parser.add_argument("--sources", default=str(ROOT))
    options = parser.parse_args(arguments)
    site = Path(options.site).resolve()
    sources = Path(options.sources).resolve()
    if not site.is_dir():
        print(f"error: {site} isn't a folder; build the site with scripts/build-site.sh first")
        return 1

    problems: list[str] = []
    links = check_pages(site, problems)
    addresses = check_addresses(site, sources, problems)
    if problems:
        print("\n".join(problems))
        print(f"{len(problems)} problem(s) in the site")
        return 1
    print(
        f"The site has every page, its {links} links resolve, "
        f"and the {addresses} addresses the sources name are its pages"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
