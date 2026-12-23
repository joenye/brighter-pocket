"""The Steam login DepotDownloader keeps on this Mac, for runs that sign in by themselves:
tools/run_simulator.py and the live tests. It is passed in a process's environment for one
run, never printed and never written anywhere.
"""
from __future__ import annotations

import sys
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import macho  # noqa: E402

ISOLATED_STORAGE = Path.home() / "Library/Application Support/IsolatedStorage"


def fields(data: bytes) -> list[tuple[int, bytes]]:
    """The length-delimited fields of a protobuf message, stopping at a wire type other than 0 or 2."""
    out, i = [], 0
    try:
        while i < len(data):
            key, i = macho.uleb(data, i)
            if key & 7 == 2:
                size, i = macho.uleb(data, i)
                out.append((key >> 3, data[i:i + size]))
                i += size
            elif key & 7 == 0:
                _, i = macho.uleb(data, i)
            else:
                break
    except macho.MachOError:
        pass
    return out


def saved_refresh_token(account: str) -> str:
    """account.config is deflated protobuf-net; its field 4 is the LoginTokens map (account name
    -> refresh token). The newest file naming the account wins (as emulator/src/steam.rs reads it)."""
    newest: tuple[float, str] | None = None
    for path in ISOLATED_STORAGE.glob("*/*/*/AssemFiles/account.config"):
        try:
            plain = zlib.decompress(path.read_bytes(), -15)
        except (OSError, zlib.error):
            continue
        for number, entry in fields(plain):
            pair = dict(fields(entry)) if number == 4 else {}
            if pair.get(1) == account.encode() and pair.get(2):
                modified = path.stat().st_mtime
                if newest is None or modified > newest[0]:
                    newest = (modified, pair[2].decode())
    if newest is None:
        raise SystemExit(f"DepotDownloader remembers no login for {account} under {ISOLATED_STORAGE} "
                         "(tools/fetch_client.py --depot logs in)")
    return newest[1]


def environment() -> dict[str, str]:
    """STEAM_USER (local.env) and its kept login, by the names the app's simulator builds and the live tests read."""
    account = common.setting("STEAM_USER")
    if not account:
        raise SystemExit("set STEAM_USER in local.env")
    return {"POCKET_STEAM_ACCOUNT": account, "POCKET_STEAM_REFRESH_TOKEN": saved_refresh_token(account)}
