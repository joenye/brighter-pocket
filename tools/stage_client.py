#!/usr/bin/env python3
"""Stage the client as the device's Documents folder holds it, for checks that need no device.

usage: tools/stage_client.py [--client DIR | --source PATH] [--out build/stage]

Writes Brighter Shores.app, unchanged, to <out>/Brighter Shores/, without Valve's
libsteam_api.dylib: the app's own Steam library answers for it, and a copy beside the
executable would be loaded instead. The app's own download (launcher/Pocket/PocketDepot.m)
leaves the same file out. The executable's SHA-256 is checked before and after and written,
with every file's size, to stage.json. First the loader's own questions of the executable
are asked: unencrypted, arm64, with chained fixups (tools/macho.py).

It takes a download from tools/fetch_client.py (--client, default the newest), or --source:
Steam's folder for the game, its x64arm64 folder or Brighter Shores.app itself.
"""
from __future__ import annotations

import argparse
import json
import shutil
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402
import macho  # noqa: E402

FOLDER = "Brighter Shores"
APP = common.DEPOT_APP.name
# Valve's library: needs a Steam client, which the device has none of.
LEFT_OUT = {Path("Contents/MacOS/libsteam_api.dylib")}
ASSET_BUNDLES = [Path(f"Contents/Resources/assetBundle{i}") for i in range(9)]


def find_app(source: Path) -> Path:
    """Brighter Shores.app from what was given: the app itself, the folder holding it, or Steam's."""
    source = source.expanduser()
    for app in (source, source / APP, source / common.DEPOT_APP):
        if (app / common.BUNDLE_EXECUTABLE).is_file():
            return app
    raise SystemExit(f"{APP} is not in {source}")


def check_executable(path: Path) -> None:
    """The loader's own first questions: an arm64 executable it can read."""
    _, image = macho.load(path)
    if image.filetype != macho.MH_EXECUTE:
        raise SystemExit(f"{path} is not an executable")
    if image.encrypted:
        raise SystemExit(f"{path} is encrypted")
    if not image.chained:
        raise SystemExit(f"{path} has no chained fixups; this client build is not one the tools know")


def stage(app: Path, out: Path) -> dict:
    """<out>/Brighter Shores/Brighter Shores.app; returns the record also written beside it."""
    executable = app / common.BUNDLE_EXECUTABLE
    check_executable(executable)
    missing = [str(path) for path in ASSET_BUNDLES if not (app / path).is_file()]
    if missing:
        raise SystemExit("the client is incomplete: " + ", ".join(missing))
    before = common.sha256(executable)
    dest = out / FOLDER / APP
    if dest.exists():
        shutil.rmtree(dest)
    files = []
    for source in sorted(path for path in app.rglob("*") if path.is_file()):
        relative = source.relative_to(app)
        if relative in LEFT_OUT:
            continue
        target = dest / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)
        files.append({"path": str(relative), "size": target.stat().st_size})
    if not before == common.sha256(executable) == common.sha256(dest / common.BUNDLE_EXECUTABLE):
        raise SystemExit("the executable changed while it was staged")
    record = {"executable": str(common.BUNDLE_EXECUTABLE), "executable_sha256": before,
              "left_out": sorted(str(path) for path in LEFT_OUT), "files": files}
    (out / FOLDER / "stage.json").write_text(json.dumps(record, indent=1) + "\n")
    return record


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    where = parser.add_mutually_exclusive_group()
    where.add_argument("--client", type=Path, help="a download from tools/fetch_client.py (default: the newest)")
    where.add_argument("--source", type=Path, help="a folder holding Brighter Shores.app (a Steam install)")
    parser.add_argument("--out", type=Path, default=common.BUILD / "stage")
    args = parser.parse_args()
    record = stage(find_app(args.source) if args.source else common.client_app(args.client), args.out)
    total = sum(file["size"] for file in record["files"])
    print(f"staged {len(record['files'])} files, {total / 1e9:.2f} GB, in {args.out / FOLDER}")
    print(f"executable sha256 {record['executable_sha256']}")


if __name__ == "__main__":
    main()
