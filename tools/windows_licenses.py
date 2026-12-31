#!/usr/bin/env python3
"""Collect the licences of the crates in the companion for Windows, for its installer.

usage: tools/windows_licenses.py [--out windows/app/licenses.txt]

Every crate `cargo metadata` resolves for Windows, with the licence files in its source. A crate
without one is named with its licence and repository. isideload is a copy in windows/isideload. The LGPL one (apple-codesign-quick, the
signer isideload uses) allows this use because the whole program's source is public.
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402

NAMES = ("license", "licence", "copying", "notice", "copyright", "unlicense")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, default=common.ROOT / "windows/app/licenses.txt")
    args = parser.parse_args()
    metadata = json.loads(subprocess.run(
        ["cargo", "metadata", "--format-version", "1", "--locked", "--filter-platform", "x86_64-pc-windows-msvc"],
        cwd=common.ROOT / "windows", check=True, capture_output=True, encoding="utf-8").stdout)
    used = {node["id"] for node in metadata["resolve"]["nodes"]}
    parts = ["Brighter Pocket Companion for Windows is MIT licensed: https://github.com/joenye/brighter-pocket\n"
             "It includes the work of others, under their own licences:\n"]
    crates = sorted((p for p in metadata["packages"] if p["id"] in used and (p["source"] or p["name"] == "isideload")), key=lambda p: (p["name"], p["version"]))
    for crate in crates:
        folder = Path(crate["manifest_path"]).parent
        files = sorted(f for f in folder.iterdir() if f.is_file() and f.name.lower().startswith(NAMES))
        text = "\n".join(f.read_text(encoding="utf-8", errors="replace").strip() for f in files)
        parts.append(f"{'=' * 78}\n{crate['name']} {crate['version']}: {crate['license'] or 'see its repository'}\n"
                     f"{crate['repository'] or ''}\n\n{text}\n")
    args.out.write_text("\n".join(parts), encoding="utf-8")
    print(f"{len(crates)} crates: {args.out}")


if __name__ == "__main__":
    main()
