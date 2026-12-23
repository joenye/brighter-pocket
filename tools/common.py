#!/usr/bin/env python3
"""Paths, settings and small helpers every tool shares.

usage (from a script): tools/common.py KEY     # prints that setting, or nothing

Settings come from the environment, then from the repository's ignored local.env
(KEY=value lines, as local.env.example lists them). Nothing personal is committed.
Xcode's tools are reached through xcrun, with DEVELOPER_DIR from local.env when it
names an Xcode that xcode-select does not.
"""
from __future__ import annotations

import hashlib
import os
import shlex
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CLIENTS = ROOT / "client"
BUILD = ROOT / "build"
OUT = ROOT / "out"
# Where the client sits inside a downloaded depot, and inside the app bundle.
DEPOT_APP = Path("x64arm64/Brighter Shores.app")
BUNDLE_EXECUTABLE = Path("Contents/MacOS/Brighter Shores")
COMPLETE = ".complete"


def read_env(path: Path) -> dict[str, str]:
    """A file of KEY=value lines, as a shell reads them."""
    values: dict[str, str] = {}
    for line in path.read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            key, value = line.split("=", 1)
            values[key.strip()] = "".join(shlex.split(value, comments=True)[:1])
    return values


def setting(key: str, default: str = "") -> str:
    """A setting from the environment, else local.env, else pocket/layer.env (the layer's committed defaults)."""
    if os.environ.get(key):
        return os.environ[key]
    for env_file in (ROOT / "local.env", ROOT / "pocket/layer.env"):
        value = read_env(env_file).get(key) if env_file.is_file() else None
        if value:
            return value
    return default


def app_version() -> str:
    """The app's version (pocket/layer.env, TOLKARA_APP_VERSION), which must be the release's (VERSION)."""
    version, release = setting("TOLKARA_APP_VERSION"), (ROOT / "VERSION").read_text().strip()
    if version != release:
        raise SystemExit(f"pocket/layer.env TOLKARA_APP_VERSION is {version!r} but VERSION is {release!r}: change both")
    return version


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def downloaded_clients() -> list[Path]:
    """Finished downloads, oldest first (folder names start with the manifest's date)."""
    if not CLIENTS.is_dir():
        return []
    return sorted(p for p in CLIENTS.iterdir() if p.is_dir() and (p / COMPLETE).is_file())


def xcode_env() -> dict[str, str]:
    """The environment for Xcode's tools: DEVELOPER_DIR from local.env when it is set there."""
    env = dict(os.environ)
    developer = setting("DEVELOPER_DIR")
    if developer:
        env["DEVELOPER_DIR"] = developer
    return env


def xcrun(*args: str) -> str:
    result = subprocess.run(["xcrun", *args], env=xcode_env(), capture_output=True, text=True)
    if result.returncode:
        raise SystemExit(f"xcrun {' '.join(args)} failed (is Xcode installed? set DEVELOPER_DIR in local.env):\n"
                         f"{result.stderr.strip()}")
    return result.stdout.strip()


def sdk_path(sdk: str = "iphoneos") -> Path:
    """An SDK of the selected Xcode: iphoneos, iphonesimulator or macosx."""
    return Path(xcrun("--sdk", sdk, "--show-sdk-path"))


def client_app(client: Path | None = None) -> Path:
    """The Brighter Shores.app of a download: the one named, else the newest."""
    if client is None:
        found = downloaded_clients()
        if not found:
            raise SystemExit("no downloaded client: run tools/fetch_client.py first")
        client = found[-1]
    app = client / DEPOT_APP if (client / DEPOT_APP).is_dir() else client
    if not (app / BUNDLE_EXECUTABLE).is_file():
        raise SystemExit(f"{app} holds no {BUNDLE_EXECUTABLE}")
    return app


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("usage: tools/common.py KEY")
    print(setting(sys.argv[1]))
