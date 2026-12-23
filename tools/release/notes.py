#!/usr/bin/env python3
"""A release's notes: its section of CHANGELOG.md, as the GitHub release shows it.

usage: tools/release/notes.py VERSION [--undated]

Printed without the heading. The whole file must be in the release notes' form (tools/check_changelog.py)
and the section dated, unless --undated (a trial build) lets the date wait.
"""
from __future__ import annotations

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_changelog  # noqa: E402
import common  # noqa: E402


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("version")
    parser.add_argument("--undated", action="store_true", help="the section may have no date yet")
    args = parser.parse_args()
    text = (common.ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
    released = {version: (date, lines) for version, date, lines in check_changelog.sections(text)}
    if args.version not in released:
        sys.exit(f"CHANGELOG.md has no \"## [{args.version}]\" section")
    date, lines = released[args.version]
    if not date:
        if not args.undated:
            sys.exit(f"CHANGELOG.md's \"## [{args.version}]\" has no release date (YYYY-MM-DD)")
        print(f"warning: \"## [{args.version}]\" has no release date yet", file=sys.stderr)
    notes = "\n".join(lines).strip("\n")
    if not notes.strip():
        sys.exit(f"CHANGELOG.md's \"## [{args.version}]\" section is empty")
    print(notes)


if __name__ == "__main__":
    main()
