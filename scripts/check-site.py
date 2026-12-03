#!/usr/bin/env python3
"""Checks the website that build-site.sh built. The Site workflow runs it on every pull
request and push to main.

    python3 -B scripts/check-site.py [site-directory] [--sources directory]

It checks that:
- the English and Arabic home pages, the support and privacy pages, the stylesheet,
  script and icon are there;
- every relative link, image, srcset source and stylesheet url() reaches a file in the site;
- every absolute self-site address (canonical, hreflang, or link) in the built pages uses
  https://salah-kit.github.io/Salah/... and reaches an existing page;
- funding links appear only on the home pages (index.html and ar/index.html);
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
REQUIRED = (
    "index.html",
    "ar/index.html",
    "support/index.html",
    "privacy/index.html",
    "site.css",
    "site.js",
    "app-icon.png",
)
# Funding links are permitted only on the home pages (STANDARD.md, Apps).
FUNDING_ALLOWED_PAGES = {"index.html", "ar/index.html"}
FUNDING_HOSTS = (
    "buymeacoffee.com",
    "ko-fi.com",
    "patreon.com",
    "opencollective.com",
    "paypal.me",
)
CSS_COMMENT = re.compile(r"/\*.*?\*/", re.DOTALL)
CSS_URL = re.compile(
    r"""url\(\s*(?:"([^"]*)"|'([^']*)'|([^)\s'"]+))\s*\)""",
    re.IGNORECASE,
)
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
    """Collects every href, src and srcset URL in a page."""

    def __init__(self) -> None:
        super().__init__()
        self.links: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        for name, value in attrs:
            if value is None:
                continue
            if name in ("href", "src"):
                self.links.append(value)
            elif name == "srcset":
                for candidate in value.split(","):
                    entry = candidate.strip()
                    if entry:
                        self.links.append(entry.split()[0])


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


def is_funding_link(link: str) -> bool:
    parts = urlsplit(link.strip())
    host = (parts.hostname or "").lower().rstrip(".")
    if not host:
        return False
    for funding_host in FUNDING_HOSTS:
        if host == funding_host or host.endswith("." + funding_host):
            return True
    if host == "sponsors.github.com" or host.endswith(".sponsors.github.com"):
        return True
    if host in ("github.com", "www.github.com"):
        segments = [seg for seg in parts.path.lower().split("/") if seg]
        if segments and segments[0] == "sponsors":
            return True
    return False


def is_self_site_url(parts) -> bool:
    """Whether a parsed URL with scheme or netloc points at this GitHub Pages site."""
    host = (parts.hostname or "").lower().rstrip(".")
    if host != "salah-kit.github.io":
        return False
    path = "/" + unquote(parts.path).lstrip("/").lower()
    return path == "/salah" or path.startswith("/salah/")


def check_site_address(site: Path, name: str, address: str, problems: list[str]) -> None:
    """Checks an absolute https://salah-kit.github.io/Salah/... address against the site."""
    if not address.startswith(SITE_URL):
        problems.append(f"{name}: {address} should start with {SITE_URL}")
        return
    relative = unquote(urlsplit(address).path)[len(BASE_PATH) :]
    if page_for(site, relative) is None:
        problems.append(f"{name}: {address} isn't a page on the site")


def check_relative_ref(site: Path, name: str, folder: str, ref: str, problems: list[str]) -> bool:
    """Checks one relative or self-site reference; returns True if checked against the site."""
    stripped = ref.strip()
    parts = urlsplit(stripped)
    if parts.scheme or parts.netloc:
        if is_self_site_url(parts):
            check_site_address(site, name, stripped, problems)
            return True
        return False
    path = unquote(parts.path)
    if not path:
        return True  # A fragment or a query on the page itself.
    if path.startswith("/"):
        if path == BASE_PATH.rstrip("/"):
            relative = ""  # GitHub Pages redirects the base path to the home page.
        elif path.startswith(BASE_PATH):
            relative = path[len(BASE_PATH) :]
        else:
            problems.append(f"{name}: {ref} is outside {BASE_PATH}")
            return True
    else:
        # posixpath.join keeps a final slash, which page_for needs.
        relative = posixpath.join(folder, path)
    if page_for(site, relative) is None:
        problems.append(f"{name}: {ref} doesn't reach a file in the site")
    return True


def check_pages(site: Path, problems: list[str]) -> int:
    """Checks required files, HTML/CSS internal references, and funding-link rules."""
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
            if name not in FUNDING_ALLOWED_PAGES and is_funding_link(link):
                problems.append(f"{name}: funding link {link} is not allowed on this page")
            if check_relative_ref(site, name, folder, link, problems):
                checked += 1

    for sheet in sorted(site.rglob("*.css")):
        name = sheet.relative_to(site).as_posix()
        folder = sheet.parent.relative_to(site).as_posix()
        text = CSS_COMMENT.sub("", sheet.read_text(encoding="utf-8"))
        for match in CSS_URL.finditer(text):
            ref = (match.group(1) or match.group(2) or match.group(3) or "").strip()
            if not ref or ref.startswith("data:"):
                continue
            if check_relative_ref(site, name, folder, ref, problems):
                checked += 1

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
            check_site_address(site, name, address, problems)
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
