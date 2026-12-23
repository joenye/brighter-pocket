# Brighter Shores (macOS, Steam)

**Status: played on an iPhone** (iPhone19,4, iOS 27.2, Local signing and Developer service, 12 and 13 November 2026):
the app signs in to Steam, and the game signs in to its servers and plays. Built against the
macOS client of 12 November 2026 (Steam manifest 1608971154801325014); see the Brighter Pocket
repository's `docs/status.md`.

**Steam, on the device.** Brighter Shores signs its players in with a Steam ticket, and the
device has no Steam client, so the app signs in to Steam itself when you start the game: your
Steam account name and password the first time (they go only to Steam), then Steam Guard (a
code, or approve the sign-in in the Steam Mobile app). It keeps Steam's sign-in token in the
device's keychain and signs in with it from then on. The game gets your account and its tickets
from that session, through the layer's Steam library (`translation/libsteam_api`). You can
choose to play offline instead.

You need to own Brighter Shores on Steam. Nothing from the game is included here.

## Set up

The easy way is Brighter Pocket Companion (the Brighter Pocket repository's README, "Installation"). By
hand, on a Mac: `tools/install.sh` with your team and device in `local.env` (that repository's
docs/building.md). No copy of the game is needed: the adapters are made from `imports.json`, what the
client imports from each system library.

Open the app: it signs in to Steam, downloads Brighter Shores (about 1 GB, unchanged, except Valve's
`libsteam_api.dylib`, which the device cannot use, each part checked against Steam's checksums) and
starts it. It keeps the game at Steam's build from then on.

**Execution mode.** Local signing, Brighter Pocket Companion's default: the client never changes
its own code (it imports no call that could make code writable) and no fixup lands in its
`__TEXT`, so its page container is built from the executable as it is, with no capture: the app makes
and signs it, with the identity `tools/install.sh` gave it. Played on an iPhone this way on 13 November
2026. It is the only mode offered here (docs/building.md).
