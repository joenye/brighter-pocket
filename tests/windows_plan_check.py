#!/usr/bin/env python3
"""The app the companion for Windows carries is built without the game, from the list of what the game imports in
windows/imports.json. Checks that the list still covers a game build's own (tools/build_ios.py --for-client
--write-plan FILE): a list with more in it than this build needs is fine, as after a game update that imports less.

usage: tests/windows_plan_check.py windows/imports.json FILE
"""
import json
import sys


def main() -> None:
    kept, needed = (json.load(open(path)) for path in sys.argv[1:3])
    problems = [f"{library} is answered by {answer}, not {kept['libraries'].get(library)}"
                for library, answer in needed["libraries"].items() if kept["libraries"].get(library) != answer]
    count = 0
    for name, wanted in needed["imports"]["translation"].items():
        have = kept["imports"]["translation"].get(name, {})
        listed = {(symbol, kind) for symbol, kind, _ in have.get("symbols", [])}
        for symbol, kind, _ in wanted["symbols"]:
            count += 1
            if (symbol, kind) not in listed:
                problems.append(f"{name}: {symbol} ({kind}) is not listed")
    if problems:
        print("\n".join(problems))
        raise SystemExit("windows/imports.json is behind this game build: write it again (tools/build_ios.py --companion windows "
                         "--for-client --write-plan) and commit it")
    print(f"windows/imports.json covers this game build: {len(needed['libraries'])} libraries, {count} adapter symbols")


if __name__ == "__main__":
    main()
