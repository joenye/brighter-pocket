# Architecture

Brighter Pocket is a layer on [Tolkara](https://github.com/tolkara/tolkara), the runtime that
runs unmodified arm64 macOS applications on iOS (its own `platform/docs/ARCHITECTURE.md`
explains the loader, the API translation and the three ways to get executable memory). The
layer adds what Brighter Shores needs and Tolkara lacks, and nothing that changes the game: the
client's files are Steam's, each part checked against Steam's checksums as it downloads, and the
device loads them as data. Every difference from a Mac sits around it, in three places: adapters that
answer the client's macOS imports with iOS, the launcher that starts it, and patches to
Tolkara's own sources and tools.

```mermaid
flowchart TB
    client["Brighter Shores.app (macOS, unchanged)<br/>Documents/Brighter Shores/"]
    loader["Tolkara runtime: map, fix up, register, run main"]
    client --> loader
    loader --> steam["libsteam_api: the app's Steam session<br/>(pocket/translation/libsteam_api)"]
    loader --> net["libSystem: folder-walk guard on opendir<br/>(pocket/translation/libSystem.B)"]
    loader --> appkit["AppKit on UIKit (Tolkara)<br/>+ PocketCompat.m"]
    loader --> metal["Metal (Tolkara)<br/>+ AIR 1.x rewrap (patch 0003)"]
    loader --> other["AudioToolbox, CoreGraphics, Security (Tolkara)"]
    loader --> ios["iOS: libSystem, libc++, Foundation, Metal, QuartzCore"]
```

## How the layer reaches the build

`platform/` is Tolkara at the commit in `pocket/platform.lock`, byte for byte.
`tools/prepare.py` copies it to `build/platform`, applies `pocket/patches/*.patch` in order and
copies in the files and folders `pocket/overlay.map` lists (a folder entry covers every file in it; one of
ours can take the place of a whole folder of Tolkara's), refusing to go on when a patch no longer applies,
an added file collides with one upstream now has, or a layer file is not covered by the map. The
platform's own scripts and `tools/build_ios.py` then build from `build/platform` as if the layer
were part of Tolkara.

|change|kind|why|
|---|---|---|
|`translation/libsteam_api/`|new adapter|the client exits unless Steam initialises; Valve's library needs a Steam client. It lends the game the app's own Steam session|
|`launcher/Pocket/` + patch 0005 (`launcher/App/main.m`)|launcher addition + patch|opening the app starts the game, with no library to tap through; the app signs in to Steam on the device (no Steam client on a phone), downloads the game and keeps it at Steam's build, before the start hashes the executable|
|`translation/libSystem.B/`|new adapter|the folder-walk guard (`ContainerPaths.c`): the sandbox refuses the folders above the app's, which the client opens on its way to its save folder|
|`translation/AppKit/PocketCompat.m`|added to Tolkara's AppKit adapter|NSPasteboard, NSWorkspace, named cursors, `imageRepWithData:`, `CAMetalLayer displaySyncEnabled`|
|`translation/AppKit/PocketSettings.m`, `PocketSettingsPanel.m`, `PocketScreenButtons.m`, `PocketPerformance.m` + patches 0010 to 0013|added to Tolkara's AppKit adapter + patches|the in-game settings: a button beside the on-screen controls, frame rate, performance overlay, orientation, safe-area border, input, the Steam session's state (below)|
|patch 0025 (`translation/AppKit/TouchTrackpad.c`, `TouchControls.m`, `AppKit.m`)|patch|touch input: double-tap to right-click and a speed for the touch cursor, pinch to zoom in either input, and no middle click from three fingers, which switch between touch and cursor (below)|
|patches 0026 (Info.plists), 0050 (`translation/AudioToolbox/Output.m`, `translation/CoreAudio/Hardware.m`)|patches|the game keeps running in the background while its sound plays, so switching apps keeps its sessions; its sound mixes with other apps' and starts again after a call|
|`translation/Metal/BackgroundMetal.m` + patch 0047|added to Tolkara's Metal adapter + patch|stops background GPU commits iOS refuses (`MTLCommandBufferErrorNotPermitted`), preserves and replays background blit uploads on foreground, and delivers `windowDidChangeOcclusionState:`|
|`launcher/Pocket/PocketLoadingView.m`, `PocketSignInViewController.m` + patch 0005|layer files + patch|the layer's own screens, iOS's own controls in the project's dark colours: the loading screen with the game's name, its step in plain words and a progress bar from the runtime log's lines, the Steam sign-in as a form sheet (account and password, a Steam Guard code or an approval pushed over it, a problem with its way on), and the in-game settings as a sheet like the Settings app's|
|`launcher/Pocket/PocketTheme.h`, `PocketReports.m`, `PocketReportText.m` + patch 0005|layer files + patch|one look for every screen, dark always, the launcher's technical views in development runs only; and the bug report a player can share (below)|
|`translation/Metal/LegacyMetal.h` + patch 0003|helper + patch|the client's 536 shader libraries are AIR 1.8, which the on-device rewrap refused|
|patch 0004 (`tools/translate_metallib.py`)|patch|the Mac fallback for a refused shader library could not read AIR 1.x libraries either|
|patch 0001 (`tools/classify.py`)|patch|lets an adapter stand in for a library the application carries|
|patch 0002 (`tools/classify.py`)|patch|AudioToolbox's re-exported private framework made real functions look missing, and stubbed them|
|patches 0006 to 0008|patches|`classify.py` finds the SDK of whichever Xcode is selected; shader translations for the iOS Simulator, whose Metal runs no desktop AIR|
|patches 0009, 0043 (`tools/build_signed_container.py`)|patches|Local signing for this client, its container signed under the app's bundle identifier (below)|
|`launcher/Pocket/PocketLocalSigning.m`, `tools/give_signing_identity.sh` + patches 0014, 0022|launcher addition, tool + patches|the app signs the page container of each game build itself (below)|
|`layer.env`, `launcher/Personal/` + patch 0022|layer files + patch|the app "Pocket" on the Home Screen, with its own version, carrying only this game's profile; a build for a free Apple Account; and builds without the game, from the profile's `imports.json`|
|`management/`, `companion/` + patch 0020|a folder of ours in place of Tolkara's + patch|Brighter Pocket Companion for macOS ([README](../README.md#from-macos)), which began as Tolkara Management and is set up for this game alone, with its own updates (Sparkle) and What's New ([releasing.md](releasing.md)). `companion/words.json` holds the words it shares with the one for Windows ([windows.md](windows.md)): the steps to do on the phone, and what each known failure says|
|`profiles/brighter-shores/`|profile|names the game and its layout in Documents, and (`imports.json`) what the client imports from each system library|

The patches carry their reasons. Most are brand-free and could go upstream; 0005 and the
companion's name this game.

## Steam

The client links `@loader_path/libsteam_api.dylib`. The download leaves Valve's file out, so
the loader finds no carried library of that name and opens the adapter instead: by its leaf name
in a generic build (`Frameworks/aklibsteam_api.dylib`), through the library map in a build made
for the client (patch 0001 maps it). The adapter implements the eight flat functions the client
imports and the four interfaces it asks for, every slot filled (`docs/client-analysis.md`,
"Steam"). It opens no connection itself.

The account and its tickets come from the app. Opening the app starts the game; before it starts, the
launcher calls `launcher/Pocket/PocketSteamLaunch.m` (patch 0005), which signs in to Steam the way the
Steam client does, over a WebSocket to one of Steam's connection managers (`*.steamserver.net`). The
kept login is `PocketSteamLogin.m`'s, the session lent to the game `PocketSteamSession.m`'s, and its
tickets and the question about another device `PocketSteamPlaying.m`'s:

```mermaid
sequenceDiagram
    participant L as Launcher (PocketSteamLaunch)
    participant S as Steam (connection manager)
    participant G as Game's Steam library (Steam.c)
    L->>S: hello; logon with the remembered refresh token
    Note over L,S: none kept: the game starts first, offline;<br/>at its main menu, name and password (RSA-encrypted with Steam's key),<br/>Steam Guard code or approval in the Steam Mobile app,<br/>refresh token kept in the keychain
    S-->>L: logon response, account info, game connect tokens
    L->>S: ownership ticket for app 2791440; games played
    S-->>L: ownership ticket
    L->>S: the branch's build (PICS), within 12 s
    L->>L: an update in place, then start the game
    G->>L: PocketSteamBridgeGet (dlsym): account, then GetAuthTicketForWebApi(identity)
    L->>S: CMsgClientAuthList (session part, CRC, "str:identity")
    L-->>G: 2,560-byte web API ticket, by callback 168
```

The protocol is `PocketSteam.c`, plain C with no I/O, built the same for the device, the host
tests (`tests/steam_session_test.c`), and the emulator's live session (`emulator/src/steam.rs`),
whose by-hand test checks it against Steam itself.
The ticket is laid out as SteamKit2's `SteamAuthTicket` lays it out. The session stays connected
(heartbeats) while the game runs, as the ticket is valid only while it is. Until the player
signs in (or if they choose not to), the bridge has no account and the adapter answers as a
Steam that is running but offline; the bridge is asked on every call, so a sign-in while the
game runs reaches it at once.

The game starts as soon as it can. A device without the game asks for the sign-in first, to download it.
After that, with a kept login the sign-in takes a second or two; with
none, the game starts offline and the sign-in is offered over its main menu, a few seconds
after its window comes up (`PocketSteamGameReady`, from the in-game settings; Not Now leaves it
to the settings). A kept login Steam no longer accepts does the same, saying why; a refusal is
believed only when Steam repeats it, and only when it is about the login itself
(`pocket_steam_logon_answer`): anything else is tried again and the login stays. Steam out of
reach with a kept login starts the game too, with the account it was kept with, and the keepalive
below signs in as soon as Steam answers.

A sign-in never needs a restart. The game asks for its ticket at each login to its servers, signed
in at its start or not, and the adapter asks the app each time. So a sign-in over the running game
lends its session at once (an update it finds downloads behind it), a login while nobody is signed
in opens the sign-in, and one while Steam is out of reach is waited for (up to 40 s), then says so
and that Pocket needs no restart.

A connection can die quietly: iOS closes an app's sockets while it is suspended, and a network
change strands them, with nothing said. A ticket made on such a connection never reaches Steam,
and the game's servers refuse it, every time the player tries. So the app checks:

- every 30 s, and as the app comes back to the front, a WebSocket ping must come back within
  5 s, or the connection is made again with the kept login;
- a ticket counts only once Steam acknowledges it (`CMsgClientAuthListAck`), within 10 s; if
  not, the connection is made again and a second ticket made on it;
- a connection manager that does not answer, or turned the last logon away, is skipped for the
  next of the five the directory lists first;
- each device signs in with a login ID of its own, the same each time (made from
  `identifierForVendor`). Steam keeps a session whose connection was lost for about a minute, and
  with another login ID it calls that one another device that plays; with the same one it ends it
  at once;
- Steam lets one of the account's sessions play. Its playing-session state
  (`CMsgClientPlayingSessionState`, sent at logon and on each change) says whether another one
  does. A session that tells Steam it plays while another does is ended by Steam
  (LoggedInElsewhere), and the other plays on; so the app never does. It asks the player, as the
  Steam client does: before the game starts, and once it runs, when the game logs in to its
  servers while another device plays. Play Here sends `CMsgClientKickPlayingSession` (EMsg 9601):
  Steam ends the game on the other device and says the account is free, and only then does this
  one play. Not Now keeps the session signed in, not playing: the game keeps its account and the
  question comes again at its next login, and the in-game settings offer Play Here
  (`PocketSteamPlayHere`). When another device takes over, Steam ends this session; it signs in
  again and waits the same way, says so at once with Play Here, and asks no sign-in.
  `tests/steam_sessions_live.py` is one such other device, on the Mac against Steam.

What the player sees of the session (`PocketSteamCurrentState`, and a notification on each
change) shows in the in-game settings: signed in as whom, reconnecting, Steam unreachable, the
game running on another device, or a kept login Steam refused, with Sign in to Steam to put it
right while the game runs (`PocketSteamSignInAgain`).

## Updates

Brighter Pocket itself is installed from the player's computer, so it cannot update
itself; it says when it should (`launcher/Pocket/PocketAppUpdates.m`). At launch, and as it
comes back after six hours, it reads the appcast the companion reads (GitHub's latest release),
and when that names a newer version the in-game settings show an Update section (the newest
Brighter Pocket Companion, then Renew Pocket) and a blue dot on the gear, and a popup says it once a
version at the main menu. The settings' Brighter Pocket section, under the game's builds, shows
the version and Check for Updates, which checks at once. The request carries nothing of the player.

The app downloads the game and keeps it at Steam's build itself, as the Steam client would, with no computer
(`launcher/Pocket/PocketDepot.m` for Steam's content system, `PocketInstalledGame.m` for the
files, `PocketGameUpdates.m` for the service and its screens):

1. Steam's app info (PICS: an access token, then the product info, or its HTTP copy) names the
   public branch's build, when Steam published it, and the macOS depot's manifest.
2. The build on the device is recorded (`Library/Application Support/Updates/installed.json`)
   with its executable's SHA-1. One without a record (a game the companion copied, before 1.0.0) is told
   by comparing that SHA-1 with the manifest's.
3. A different build is fetched into a staging folder: the manifest (by its request code, from
   the content servers Steam lists), decrypted with the depot key; each file whose chunks match
   the build on the device is cloned (APFS, no space used), the rest is put together from chunks
   the device has and chunks downloaded (eight at once, AES, then zstd or LZMA), each chunk's
   SHA-1 checked. Free space is checked first; a fetch cut short (network, the app sent away)
   resumes. Valve's `libsteam_api.dylib` is left out.
4. A complete build takes the game's place before the game starts, never while it runs; the
   last one that started is kept until the game's window comes up with the new one. A new build that
   has not started by its second try is offered back ("Go Back"), and is not fetched again until
   Steam has another.

When: each time the app opens, signed in, before the game starts. Steam answering within 12 s,
a newer build downloads there and then, its progress on the loading screen, and goes in place;
slower, the game starts as it is and the check goes on behind it. While the game runs, Steam is
asked again every ten minutes, as the app comes back to the front, and at once after a sign-in; a
newer build then downloads in the background and goes in place the next time the app opens. This is
the one thing that needs a restart: the game's servers hang up on a build older than theirs, so it
cannot log in until then. The app asks for it as soon as the build is ready (Restart to Update:
Close Pocket ends the Steam session and the app, Not Now leaves it), again when the player comes
back to the app, and the settings' Brighter Shores section shows Restart to Update, with a blue dot
on the gear, until it is done. A notice over the game says the rest:
up to date, or downloading. The settings' Brighter Shores section shows the build on the
device with its state (and the download's progress), and Check for Updates with when Steam last
answered, as the Brighter Pocket section below it shows the app's own.

Builds read as brighter-atlas shows them: when Steam published the build, in UTC, and the
game's own version from its `Info.plist`, as `11-Nov-2026 15:19 UTC (v0.104.2)`
(`PocketBuildLabel`). For a build not yet on the device, its `Info.plist` alone is fetched.

What older builds leave goes once a new one has started: the build before, staged builds no
newer than the one on the device, and the page containers (`Documents/LocalSigning/<SHA-256>.dylib`)
of executables no longer on it. A download uses Steam's content servers over HTTPS and the
app's own session: other devices on the account are not signed out. The app signs each new
executable's pages the first time it starts.

## Bug reports

`launcher/Pocket/PocketReports.m` lets a player send what went wrong without knowing what a log is:
one text file, handed to iOS's share sheet (Copy, Save to Files, an app). The versions, the device
and the settings come first, then the app's and the game's logs of this session and of the one
before, which `Library/Application Support/Reports/` keeps: the start of the game used to wipe them.
Nothing is sent by itself. `PocketReportText.m` takes out the Steam account, its ID, tokens, emails
and the container's paths (`tests/reports_test.m`).

It is offered in the settings' Help, where the game cannot start, and where the Steam sign-in stops.
When the last session ended while the app was in front (a crash, or iOS ending it), the loading screen says
so at the next opening, with Play and Share Bug Report. Failures say what to do in plain words
(`PocketPlainFailure`); the technical line is in the report. Development runs keep the launcher's own
Details instead, and their output goes to the console.

## The folder walk

Tolkara resolves each of the client's libSystem imports through `aklibSystem.B.dylib`, which
re-exports the system's libSystem and defines `opendir` itself (Tolkara's classifier plans a
re-exporting adapter for any library with a hand-written one); the launcher and the other
adapters link the system library directly. When the system refuses to open a folder above the
app's home folder, it opens the home folder instead, so the client's walk from the root to its
save folder carries on to `mkdir` the folders it needs (`docs/client-analysis.md`, "Startup,
emulated"). Any other `opendir` is the system's. The client's network calls are iOS's own.

## In-game settings

A gear button sits beside Tolkara's on-screen keyboard and trackpad buttons (at their place
when they are off; bottom right unless the player chooses another corner) and opens a sheet, an inset grouped list as the
Settings app shows in the project's colours (`PocketTheme.h`). Each choice is kept in the app's `NSUserDefaults`
and takes effect at once, while the game runs. The settings are in the AppKit adapter, an image of its own
that is loaded without the launcher too (the emulator), so they find what they use of the launcher by name
(`PocketByName.h`):

|setting|key|default|how|
|---|---|---|---|
|Steam|(the session)|-|who is signed in, or what is wrong and what happens next; Sign in to Steam (again). A dot on the gear (yellow: reconnecting or a warning, red: unreachable or a sign-in needed) and a short notice at the top show changes while the sheet is closed|
|Brighter Shores, Brighter Pocket|-|-|each its version as the site writes releases ("17-Nov-2026 15:22 UTC (v0.104.3)") and Check for Updates, with when the last check answered ("You are already up to date" for a moment after one asked for). Brighter Pocket's also has Works Until, the day its signature ends|
|Performance overlay|`PocketPerformanceOverlay`|off|top left of the game: presented frames a second and the frame time, from the drawables' presentation times; the target (the cap, or the screen's maximum), the rate the game's own presents ask for, the longest gap, the GPU time of a frame and the longest wait for a drawable (what holds the rate back: the GPU, or the display)|
|Frame rate|`PocketFrameRate`|0, Max|Max is the screen's own rate (`maximumFramesPerSecond`, 120 with ProMotion); below it, the steady rates down to 30 (120: 80, 60, 40, 30; 60: 30). A cap lengthens the minimum duration of the game's `presentDrawable:afterMinimumDuration:`; a present that asks for more keeps its own. A display link asks Core Animation for the target rate: without it a ProMotion screen stayed at 60 Hz (13 ms waits for a drawable against 0.7 ms of GPU)|
|Resolution|`PocketResolution`|1 (the screen's)|the game drawn at the screen's resolution or 80, 60 or 50 percent of it, each shown in pixels (patch 0046): it is told a window and a screen that much smaller and its picture is stretched to fill the screen, touches scaled to match; smoother and lighter on the battery, softer. Its interface stays the same share of the screen: it sizes it to its window|
|Orientation|`PocketOrientation`|`device` (Rotate)|landscape, portrait, or as the device is held (the launcher's own screens always turn with it, patch 0012). The game's window takes the view's size (`window content size -> WxH` in the log)|
|Keep clear of notch and corners|`PocketSafeArea`|off|the game's view inside the safe area and clear of the screen's rounded corners (inset by r(1 - 1/sqrt 2) from each edge, r the screen's corner radius), black around it; again when the game moves to the other screen of the iPhone Duo. The on-screen buttons move into the black beside the game where they fit (44 points wide, clear of the camera), in a column, on the chosen corner's side or else the other|
|Input|`AKTouchTrackpadEnabled` (Tolkara's)|touch|touch: a finger is the mouse where it touches. Cursor: Tolkara's touch trackpad, slide to move the cursor, tap to click, double-tap or two-finger tap to right-click, two fingers to scroll, hold to drag (patch 0025). A tap on the game with three fingers switches between the two, with a note at the top; iOS's own three-finger editing gestures are off over the game|
|Cursor speed|`AKTouchTrackpadSpeed`|1|0.5 to 3 times the finger's travel; shown with Cursor input|
|Pinch to zoom|`AKTouchPinchScrolls`|on|two fingers pinching send scroll-wheel lines, the game's zoom, in either input; without the trackpad a press waits 80 ms for a second finger, so a pinch never clicks|
|On-screen buttons|`PocketButtonsHidden`|shown on iPhone, hidden on iPad|a small handle beside them folds the gear and Tolkara's keyboard and trackpad buttons away, and brings them back|
|Button position|`PocketButtonsCorner`|`bottomRight`|the corner the on-screen buttons sit in: `bottomRight`, `bottomLeft`, `topRight` or `topLeft`. The keyboard's button is at the corner, the handle furthest from it, its chevron pointing into the corner to fold them away. At the bottom they keep above the keyboard; at the top, below the safe area's top and clear of the rounded corner. With them at the top, the Steam notice shows at the bottom; at the top left, the performance overlay moves to the top right|
|Button layout|`PocketButtonsVertical`|off (Horizontal)|a row, or a column (Vertical); patch 0032 lets Tolkara's two buttons stack and swap ends|
|Help|-|-|Share Bug Report (below, "Bug reports") and the Discord's link|

The cursor takes the shape the game asks for: the named cursors it sets (a pointing hand over
what it can click, an I-beam over text) are drawn from SF Symbols (`PocketCompat.m`), for the
touch cursor and a connected mouse's pointer alike.

Patch 0010 makes the game window's controller view a black root with Tolkara's game view
(`AKHostView`) inside it, where `PocketSettings.m` constrains it to the safe area or the whole
screen and adds the buttons (`PocketScreenButtons.m`), the overlay (`PocketPerformance.m`) and the
sheet (`PocketSettingsPanel.m`). Patch 0011 makes Tolkara's
presentation hooks (`translation/Metal/Presentation.m`, until then behind `--measure-native`)
install for every game: they time each presented drawable and apply the cap, and
`AKPresentationPacing` hands both to the settings. Patch 0012 lets the game's window take the
orientations its controller answers while the launcher keeps Info.plist's (landscape on
iPhone); patch 0013 sets `CADisableMinimumFrameDurationOnPhone`, without which an iPhone
presents at 60 Hz at most. For development, `--open-settings` opens the sheet (`--open-about`, at About) when the game's
window appears, and `--settings-demo` then closes it and changes each setting in turn over the game, three seconds apart;
`tools/run_simulator.py --offline` plays offline at once, to reach them without Steam.

## Execution memory

iOS runs only signed code, and the client's code is the Mac's. Tolkara has three ways round
that; the client never makes its own code writable, so all three apply:

- **Local signing** (the default here): a page container, a signed copy of the client's own
  `__TEXT` pages, signed with the user's developer certificate. The app makes one for each game
  build the first time it starts (`launcher/Pocket/PocketLocalSigning.m`), after checking that no
  fixup lands in `__TEXT`. It is the container `tools/build_signed_container.py` makes on the Mac with
  `codesign`, byte for byte (`tests/run.sh` compares them; `pocket/patches/0009` lets that tool take
  this client's chained fixups and `__init_offsets`), signed by Tolkara's own signer (`tools/sign_guest_local.m`,
  Security and CommonCrypto only; patch 0014 lets it run inside an app) with the identity
  `tools/give_signing_identity.sh` gave the app once: a PKCS#12 file under a random passphrase
  that is in the installed app's Info.plist, the key kept in the app's keychain, the file deleted.
  So neither the first start nor a game update needs a computer to sign it. The key then lives in the app's keychain, which the
  game's own code, running in the same process, could read as it could the Steam token; the
  tools give it again when the Mac's certificate changes (its SHA-1 differs from the note the
  app keeps). The device maps those pages as ordinary
  developer-signed code. No tunnel, no enrolment, no wait at launch. The container is a
  separate file beside the game; the game file is untouched, and the runtime refuses a
  container whose header and load commands differ from the game's. Both sign it under the
  app's bundle identifier (patch 0043): with a free Apple Account's profile iOS accepts code
  outside the app only when the team and that identifier match the profile's
  application-identifier, which a paid team's profile does not ask (a player's free build,
  2026-11-15: `code signature invalid` from dyld, the container then signed as
  `tolkara.page-container`). At launch the app asks iOS about each container it holds, as
  dyld will (`fcntl` `F_ADDFILESIGS_RETURN`), and removes one iOS refuses when it has an
  identity to sign with, so the start makes it again: one signed for a certificate since
  replaced, or by a build before 0.9.1.
- **Developer service**: the device's own debugging service prepares executable memory through
  Tolkara's on-device tunnel (a VPN configuration that carries only that). Needs a one-time
  enrolment from the Mac and about 20 s at each launch. The launcher must enter the game from a
  run-loop timer callout, as `PocketSteamLaunch.m` does after the Steam sign-in: from a
  main-queue block, the preparation would wait for good on replies the main queue delivers.
- **External JIT**: a sideloaded build with JIT enabled by StikDebug or SideStore.

## In the background

iOS chooses how much sound it asks for at once, up to 4096 frames, and the game has room for 2048: the
output adapter asks the game in parts of at most 1024 (patch 0051, `translation/AudioToolbox/RenderParts.h`).

The audio adapters hold an `AVAudioSession` in the playback category while the game's sound
runs, mixing with other apps' (patch 0050); with `UIBackgroundModes` `audio` (patch 0026) iOS keeps the app running while it plays,
so switching to another app (a browser, the Steam Mobile app for a Steam Guard code) leaves the
game and its connections as they were. iOS still forbids GPU execution in the background: any
`MTLCommandBuffer` committed there fails with `MTLCommandBufferErrorNotPermitted`, while its
completion handler still runs, which silently drops `MTLBlitCommandEncoder` uploads to Private
textures and GPU buffer copies. `BackgroundMetal.m` and patch 0047 drain in-flight command
buffers on entering the background, return nil immediately from `CAMetalLayer -nextDrawable`,
deliver `windowDidChangeOcclusionState:` so the game paces itself while occluded, suppress
background `commit` while preserving every blit (direct CPU copies for Shared buffers,
snapshotted replay before the first foreground commit for Private textures and buffers, plus
transition-boundary refusal recovery), and fire completion and presented handlers so the game's
frame semaphores never deadlock.

What still ends it: a session that did not mix was interrupted by any other app's sound, and nothing
started the game's again, so iOS suspended the app and its connections closed. Now only a call, an
alarm or the like interrupts, and the sound starts again when it is over or the player comes back;
iOS may suspend the app until then. iOS can also end an app in the background for its memory. The
game's servers sign an idle player out by their own rules, on a Mac as here: the layer never makes up
input to get round that.
