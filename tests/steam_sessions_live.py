#!/usr/bin/env python3
"""By hand: one of the account's Steam sessions, on the Mac (tests/steam_sessions_live.m). Run two at once to see what
Steam does when both play.

usage: .venv/bin/python tests/steam_sessions_live.py [--play] [--take-over] [--ticket ID] [--seconds N] [--name NAME] [--login-id N]
"""
import sys

import live

if __name__ == "__main__":
    sys.exit(live.run("steam_sessions_live", ["PocketSteamClient.m", "PocketSteam.c"], ["z"]))
