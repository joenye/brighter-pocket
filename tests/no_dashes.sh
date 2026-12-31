#!/bin/bash
# No em or en dash in the repository's own text (CLAUDE.md). Tolkara's files and the vendored ones are as
# their authors wrote them; a patch's context and removed lines are Tolkara's too, so of a patch only the
# lines it adds are checked. tests/run.sh and CI run this.
#
# usage: tests/no_dashes.sh
set -euo pipefail
cd "$(dirname "$0")/.."
DASH=$'\xe2\x80[\x93\x94]'
found=0
if LC_ALL=C git grep -n "$DASH" -- ':!platform' ':!emulator/dynarmic-patches' ':!pocket/launcher/Pocket/zstd' \
    ':!windows/isideload' ':!pocket/patches'; then found=1; fi
if LC_ALL=C git grep -nE "^[+]([^+]|[+][^+]).*$DASH|^[+]$DASH" -- pocket/patches; then found=1; fi
if [ "$found" = 1 ]; then
    echo "em or en dashes above: CLAUDE.md allows none in code, comments or docs"
    exit 1
fi
echo "no em or en dashes"
