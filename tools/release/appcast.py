#!/usr/bin/env python3
"""Sparkle's feed for one release: the item that offers it, with its notes as HTML.

usage: tools/release/appcast.py --version X.Y.Z --build N --minimum-system N.N --notes notes.md --dmg FILE
                                [--signature EDDSA]

Printed to standard output. Without --signature the item is a trial's, which Sparkle would refuse.
"""
from __future__ import annotations

import argparse
import re
import time
from html import escape
from pathlib import Path

REPO = "https://github.com/joenye/brighter-pocket"
FEED = """<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>Brighter Pocket Companion</title>
    <link>{repo}</link>
    <description>Brighter Pocket Companion's releases</description>
    <language>en</language>
    <item>
      <title>Version {version}</title>
      <pubDate>{date}</pubDate>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{minimum}</sparkle:minimumSystemVersion>
      <description><![CDATA[
{notes}
      ]]></description>{remark}
      <enclosure url="{repo}/releases/download/v{version}/{name}" length="{length}" type="application/octet-stream"{signature}/>
    </item>
  </channel>
</rss>
"""
UNSIGNED = "\n      <!-- An unsigned trial build: no sparkle:edSignature, so Sparkle would refuse this item. -->"


def inline(text: str) -> str:
    """`code`, **bold** and [links](url), the text escaped before any markup goes in (which also keeps
    "]]>" from ending the CDATA early)."""
    parts = text.split("`")
    for i, part in enumerate(parts):
        part = escape(part, quote=False)
        if i % 2:
            parts[i] = f"<code>{part}</code>"
        else:
            part = re.sub(r"\[([^\]]+)\]\(([^)\s]+)\)", r'<a href="\2">\1</a>', part)
            parts[i] = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", part)
    return "".join(parts)


def html(markdown: str) -> str:
    """Only the Markdown CHANGELOG.md uses: headings, "- " bullets (going on over indented lines) and paragraphs."""
    out: list[str] = []
    paragraph: list[str] = []
    items: list[str] = []

    def end_paragraph() -> None:
        if paragraph:
            out.append(f"<p>{inline(' '.join(paragraph))}</p>")
            paragraph.clear()

    def end_list() -> None:
        if items:
            out.append("<ul>" + "".join(f"<li>{inline(item)}</li>" for item in items) + "</ul>")
            items.clear()

    for line in markdown.splitlines():
        heading = re.match(r"(#{1,6})\s+(.*?)\s*$", line)
        bullet = re.match(r"-\s+(.*)$", line)
        if bullet:
            end_paragraph()
            items.append(bullet[1])
        elif items and re.match(r"\s+\S", line):
            items[-1] += " " + line.strip()
        else:
            end_list()
            if heading or not line.strip():
                end_paragraph()
            if heading:
                level = len(heading[1])
                out.append(f"<h{level}>{inline(heading[2])}</h{level}>")
            elif line.strip():
                paragraph.append(line.strip())
    end_paragraph()
    end_list()
    return "\n".join(out)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True, help="the app's CFBundleVersion, which Sparkle compares")
    parser.add_argument("--minimum-system", required=True, help="the oldest macOS the app runs on")
    parser.add_argument("--notes", type=Path, required=True, help="the release's notes, Markdown")
    parser.add_argument("--dmg", type=Path, required=True)
    parser.add_argument("--signature", help="the disk image's EdDSA signature (Sparkle's sign_update)")
    args = parser.parse_args()
    print(FEED.format(repo=REPO, version=args.version, build=args.build, minimum=args.minimum_system,
                      date=time.strftime("%a, %d %b %Y %H:%M:%S +0000", time.gmtime()),
                      notes=html(args.notes.read_text(encoding="utf-8")), name=args.dmg.name, length=args.dmg.stat().st_size,
                      remark="" if args.signature else UNSIGNED,
                      signature=f' sparkle:edSignature="{escape(args.signature)}"' if args.signature else ""), end="")


if __name__ == "__main__":
    main()
