#!/usr/bin/env python3
"""By hand: the app's game updates against Steam itself, on the Mac (tests/depot_live.m, which says what each run does).

usage: .venv/bin/python tests/depot_live.py [--small DIR | DIR EXISTING | --installed WORK APP]
"""
import sys

import live

if __name__ == "__main__":
    sys.exit(live.run("depot_live", ["PocketDepot.m", "PocketInstalledGame.m", "PocketSteamClient.m", "PocketSteam.c", "PocketZstd.c"],
                      ["z", "compression"]))
