#!/usr/bin/env python3
"""Renders the Privacy Policy page from pandoc's HTML output of docs/privacy.md.

Reads the pandoc-generated HTML fragment, extracts the effective date, introductory
lead paragraph(s), and section headings for the "On this page" navigation, wraps each
section cleanly, and substitutes them into site/privacy.template.html.

Uses only the Python standard library.
"""

from __future__ import annotations

import argparse
import html
import re
import sys
from html.parser import HTMLParser
from pathlib import Path

LEADING_COMMENT_RE = re.compile(r"^(?:\s*<!--.*?-->)*\s*", re.DOTALL)
H1_RE = re.compile(r"^<h1\b[^>]*>.*?</h1>\s*", re.IGNORECASE | re.DOTALL)
H2_RE = re.compile(r"<h2\b([^>]*)>(.*?)</h2>", re.IGNORECASE | re.DOTALL)
ID_ATTR_RE = re.compile(r'(?:^|\s)id="([^"]+)"')
TAG_RE = re.compile(r"<[^>]+>")
EFFECTIVE_RE = re.compile(r"^\s*Effective(?:\s+date)?:\s*(.+?)\s*$", re.IGNORECASE)
PLACEHOLDERS = ("EFFECTIVE_DATE", "LEAD", "TOC", "POLICY_BODY")
PLACEHOLDER_RE = re.compile(r"\{\{(" + "|".join(PLACEHOLDERS) + r")\}\}")
VOID_ELEMENTS = frozenset(
    {
        "area",
        "base",
        "br",
        "col",
        "embed",
        "hr",
        "img",
        "input",
        "link",
        "meta",
        "param",
        "source",
        "track",
        "wbr",
    }
)


class _TopLevelParagraphFinder(HTMLParser):
    """Finds exact character spans of top-level <p>...</p> elements only."""

    def __init__(self, source: str) -> None:
        super().__init__(convert_charrefs=False)
        self._source = source
        self._line_offsets = [0]
        index = 0
        while True:
            newline = source.find("\n", index)
            if newline == -1:
                break
            index = newline + 1
            self._line_offsets.append(index)
        self._stack: list[str] = []
        self._p_start: int | None = None
        self._p_inner_start: int | None = None
        self.spans: list[tuple[int, int, int, int]] = []

    def _offset(self) -> int:
        line, col = self.getpos()
        return self._line_offsets[line - 1] + col

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        name = tag.lower()
        if not self._stack and name == "p":
            start = self._offset()
            start_text = self.get_starttag_text() or ""
            self._p_start = start
            self._p_inner_start = start + len(start_text)
        if name not in VOID_ELEMENTS:
            self._stack.append(name)

    def handle_startendtag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        # Self-closing elements never open a nesting scope.
        return

    def handle_endtag(self, tag: str) -> None:
        name = tag.lower()
        if name in VOID_ELEMENTS:
            return
        for idx in range(len(self._stack) - 1, -1, -1):
            if self._stack[idx] == name:
                del self._stack[idx:]
                break
        if not self._stack and self._p_start is not None and self._p_inner_start is not None:
            if name == "p":
                inner_end = self._offset()
                close_gt = self._source.find(">", inner_end)
                end = close_gt + 1 if close_gt != -1 else len(self._source)
                self.spans.append((self._p_start, self._p_inner_start, inner_end, end))
            self._p_start = None
            self._p_inner_start = None


def find_top_level_paragraphs(preamble: str) -> list[tuple[int, int, int, int]]:
    parser = _TopLevelParagraphFinder(preamble)
    parser.feed(preamble)
    parser.close()
    return parser.spans


def strip_tags(fragment: str) -> str:
    return re.sub(r"\s+", " ", html.unescape(TAG_RE.sub("", fragment))).strip()


def slugify_plain(plain_text: str) -> str:
    """Generates a GFM/pandoc-compatible anchor id from plain heading text."""
    cleaned = re.sub(r"[^a-z0-9\s-]", "", plain_text.strip().lower())
    return re.sub(r"\s+", "-", cleaned).strip("-")


def split_privacy_html(fragment: str) -> tuple[str, str, str, str]:
    """Splits pandoc HTML into (effective_html, lead_html, toc_html, body_html)."""
    body = re.sub(r"^\s*<!doctype\s+html>\s*", "", fragment, flags=re.IGNORECASE)
    body = LEADING_COMMENT_RE.sub("", body, count=1)
    body = H1_RE.sub("", body, count=1)

    effective_html = ""
    lead_paragraphs: list[str] = []
    extra_preamble_parts: list[str] = []

    h2_match = H2_RE.search(body)
    preamble = body[: h2_match.start()] if h2_match else ""
    rest = body[h2_match.start() :] if h2_match else body

    pos = 0
    for p_start, inner_start, inner_end, p_end in find_top_level_paragraphs(preamble):
        between = preamble[pos:p_start].strip()
        if between:
            extra_preamble_parts.append(between)
        pos = p_end
        inner = preamble[inner_start:inner_end].strip()
        plain = strip_tags(inner)
        eff = EFFECTIVE_RE.match(plain)
        if eff and not effective_html:
            effective_html = f'<p class="page-effective">Effective {html.escape(eff.group(1))}</p>'
        elif inner:
            lead_paragraphs.append(f'<p class="page-lead">{inner}</p>')

    trailing = preamble[pos:].strip()
    if trailing:
        extra_preamble_parts.append(trailing)

    lead_html = "\n      ".join(lead_paragraphs)

    if not h2_match:
        # Fallback for minimal stand-in pandoc output (for example in unit tests).
        return effective_html, lead_html, "", rest.strip()

    matches = list(H2_RE.finditer(rest))
    toc_items: list[str] = []
    sections: list[str] = []

    if extra_preamble_parts:
        extra_html = "\n".join(extra_preamble_parts)
        sections.append(f'          <div class="policy-section">\n            {extra_html}\n          </div>')

    for index, match in enumerate(matches):
        attrs = match.group(1)
        heading_inner = match.group(2).strip()
        heading_text = strip_tags(heading_inner)
        id_match = ID_ATTR_RE.search(attrs)
        raw_id = html.unescape(id_match.group(1)) if id_match else slugify_plain(heading_text)
        escaped_id = html.escape(raw_id, quote=True)

        content_start = match.end()
        content_end = matches[index + 1].start() if index + 1 < len(matches) else len(rest)
        section_content = rest[content_start:content_end].strip()

        current_attr = ' aria-current="true"' if index == 0 else ""
        toc_items.append(
            f'            <li><a class="toc-link" href="#{escaped_id}"{current_attr}>'
            f"{html.escape(heading_text)}</a></li>"
        )
        sections.append(
            f'          <section class="policy-section" aria-labelledby="{escaped_id}">\n'
            f'            <h2 id="{escaped_id}">{heading_inner}</h2>\n'
            f"            {section_content}\n"
            f"          </section>"
        )

    return effective_html, lead_html, "\n".join(toc_items), "\n\n".join(sections)


def render(template_path: Path, body_path: Path, output_path: Path) -> None:
    template = template_path.read_text(encoding="utf-8")
    missing = [name for name in PLACEHOLDERS if f"{{{{{name}}}}}" not in template]
    if missing:
        joined = ", ".join(f"{{{{{name}}}}}" for name in missing)
        raise ValueError(f"{template_path} is missing required placeholder(s): {joined}")

    fragment = body_path.read_text(encoding="utf-8")
    effective_html, lead_html, toc_html, body_html = split_privacy_html(fragment)
    values = {
        "EFFECTIVE_DATE": effective_html,
        "LEAD": lead_html,
        "TOC": toc_html,
        "POLICY_BODY": body_html,
    }
    page = PLACEHOLDER_RE.sub(lambda match: values[match.group(1)], template)
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(page, encoding="utf-8")


def main(arguments: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Renders Salah's Privacy Policy page.")
    parser.add_argument("template", type=Path)
    parser.add_argument("body", type=Path)
    parser.add_argument("output", type=Path)
    options = parser.parse_args(arguments)
    try:
        render(options.template, options.body, options.output)
    except ValueError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
