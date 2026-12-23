"""Builds one of the tests that talk to Steam itself for the Mac, and runs it as STEAM_USER with the login
DepotDownloader keeps (tools/steam_login.py)."""
import os
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import common  # noqa: E402
import steam_login  # noqa: E402

POCKET = common.ROOT / "pocket/launcher/Pocket"


def run(name: str, sources: list, libraries: list) -> int:
    """tests/<name>.m with the app's own sources and the libraries they need; its exit status."""
    out = common.BUILD / "tests" / name
    out.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["xcrun", "clang", "-fobjc-arc", "-O1", "-g", "-Wall", "-Wextra", "-Werror", f"-I{POCKET}",
                    str(common.ROOT / "tests" / f"{name}.m"), *[str(POCKET / source) for source in sources],
                    "-framework", "Foundation", *[f"-l{library}" for library in libraries], "-o", str(out)],
                   check=True, env=common.xcode_env())
    return subprocess.run([str(out), *sys.argv[1:]], env=dict(os.environ, **steam_login.environment())).returncode
