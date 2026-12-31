# Releasing Brighter Pocket Companion

The companion is the app players download, for macOS and for Windows (README.md, "Installation").
A release is both, built on GitHub from the tagged commit by `.github/workflows/release.yml`:
nothing is built or signed on a personal computer. The approach follows Slashplayed's companion, made
simpler: no Pages site (the appcast is a release asset) and one download for each system.

## What a release is

On a `v*` tag, with no one to approve it (Joe, 2026-11-13: it runs by itself):

1. The tag is checked against `VERSION` and CHANGELOG.md, then `.github/workflows/windows.yml`
   builds the companion for Windows: its tests, its licences and its installer, around the Pocket
   app, which only a Mac can build. CI has built that app from this commit already, so the release
   takes it from CI's run on main, and waits for one Mac of GitHub's instead of two; when CI's is not
   there (it lasts 7 days), the release builds it. That part holds no secrets and signs nothing: the
   installer has no Windows certificate, which README.md and docs/windows.md say. CI runs the same
   file on every push. If it fails, nothing is released.
2. `tools/release/release.sh` builds the Mac companion from the tag (`tools/make_companion.sh`),
   signs Sparkle's parts and the app with the project's Developer ID and the hardened runtime,
   notarizes and staples the app, puts it in `Brighter-Pocket-Companion.dmg`, signs, notarizes
   and staples that, and signs it for Sparkle with the EdDSA key.
3. It writes `appcast.xml` (the one item, this version's CHANGELOG.md section as its notes),
   `notes.md` and `SHA256SUMS`, to which the workflow adds the Windows installer's checksum.
4. The workflow attests both downloads' build provenance (`actions/attest-build-provenance`): a
   signed statement, kept by GitHub, that these files were built by this workflow from this
   commit. (The Pocket app inside the Windows installer may be from CI's run of the same commit.)
5. It creates the GitHub release with the DMG, `Brighter-Pocket-Companion-Setup.exe`, `appcast.xml`
   and `SHA256SUMS`, all at once. Its page starts with a line of direct download links, Windows and
   macOS, then this version's notes.

The downloads' names never change, so `releases/latest/download/Brighter-Pocket-Companion.dmg` and
`.../Brighter-Pocket-Companion-Setup.exe` are always the newest (the site links there). Every
installed Mac companion reads `releases/latest/download/appcast.xml`, and the Windows one asks where
`releases/latest` leads: publishing the release is what offers the update.

## Making one

1. Set the version in `VERSION` (x.y.z), and the same in `pocket/layer.env`
   (`TOLKARA_APP_VERSION`, the app's own; builds refuse the two differing) and in
   `windows/Cargo.toml` (then `cargo update --workspace --offline` there, for its lock file; a test
   refuses the two differing).
2. In `CHANGELOG.md`, move what is under `## [Unreleased]` into `## [x.y.z] - YYYY-MM-DD`
   with today's date. Write it for players: what changed and where, a headline of a few words
   under the heading, then one line a change (`tools/check_changelog.py` checks the form; the
   release refuses a section out of it). It is the one source of the notes: the companion shows
   this section after it updates, Sparkle in the update prompt, GitHub as the release's notes, and
   brighteratlas.com's What's New is generated from it (step 7).
3. Try it: `tools/release/release.sh --unsigned` (the same steps, ad hoc, no notarization or
   Sparkle signature) writes `build/release/`. The Windows installer is an artifact of any CI run,
   `windows-companion`.
4. Two checks no runner can make. If the game has been updated since the last release, run
   `tests/run.sh` with the current client (`tools/fetch_client.py`): it fails when the game imports
   something the app was not built for (`pocket/profiles/brighter-shores/imports.json`, docs/windows.md). And on
   Windows, in `windows/`, see that Apple still takes the companion's sign-in:
   `cargo test -p pocket-setup apple_refuses -- --ignored --nocapture`.
5. Commit, push, and let CI pass; then tag that commit and push the tag: `git tag -s vx.y.z -m "Brighter Pocket Companion x.y.z"`,
   `git push origin vx.y.z`.
6. Nothing else: the run starts by itself. It checks the tag is `v` + `VERSION`, that the
   CHANGELOG section is dated, and that no release of that tag exists yet; to run again, delete
   the release first (and the tag, for another commit).
7. Once it is published, in brighter-atlas: `node scripts/pocket/notes.ts` (writes
   `webapp/notes/pocket.md` from this CHANGELOG.md, for the released versions only), commit and
   deploy. The site's release gate (`node scripts/release.ts`) refuses a deploy whose Brighter
   Pocket notes differ from this file or lag the latest release, so the two cannot drift.

## Setting it up once

### The `release` environment

Settings > Environments > New environment, `release`, with deployment limited to tags matching
`v*` (no required reviewer: a tag releases at once, and only Joe pushes to this repository).
Its secrets:

|Secret|What|
|---|---|
|`DEVELOPER_ID_P12_BASE64`|The Developer ID Application certificate and its key, exported from Keychain Access as .p12, then `base64 -i cert.p12 \| pbcopy`|
|`DEVELOPER_ID_P12_PASSWORD`|The .p12's password|
|`ASC_API_KEY_P8_BASE64`|An App Store Connect API key for notarization (Users and Access > Integrations > Team Keys, role Developer), `base64 -i AuthKey_XXXX.p8`|
|`ASC_API_KEY_ID`|That key's ID|
|`ASC_API_ISSUER_ID`|The issuer ID shown above the keys|
|`SPARKLE_ED_PRIVATE_KEY`|Sparkle's EdDSA private key (below)|

The Developer ID certificate needs the paid Apple Developer Program (Certificates, IDs &
Profiles > Certificates > Developer ID Application). Players' own builds of Brighter Pocket
never use it: the companion builds the iOS app with each player's own Apple Account.

### Keys

Sparkle's tools come with the package: after one `tools/make_companion.sh`, they are in
`build/companion/derived/SourcePackages/artifacts/sparkle/Sparkle/bin/`.

1. `generate_keys --account brighter-pocket` creates a key pair in your login keychain, under
   its own name (so it never meets another project's key), and prints the public key. Done
   once, 2026-11-13: the key is in Joe's login keychain, its public half committed, its private
   half the `release` environment's secret.
2. Put the public key in `tools/release/sparkle-public-key.txt` (under its comments) and
   commit it: every build from then on checks updates against it.
3. `generate_keys --account brighter-pocket -x private-key.txt` exports the private key; paste its contents into the
   `SPARKLE_ED_PRIVATE_KEY` secret and delete the file. Keep the keychain copy as the backup:
   a lost key means installed companions can never be updated again, only replaced by hand.

The release script refuses to run when the private key is not the public key's other half.

## How a player can check a download

- **Built here, from this source.** `gh attestation verify Brighter-Pocket-Companion.dmg -R
  joenye/brighter-pocket` (or `Brighter-Pocket-Companion-Setup.exe`) checks GitHub's provenance
  statement: it names the workflow, the tag and the commit the file was built from.
- **Unchanged since.** `shasum -a 256 Brighter-Pocket-Companion.dmg`, or in PowerShell
  `Get-FileHash Brighter-Pocket-Companion-Setup.exe`, matches the release's `SHA256SUMS`; macOS
  checks the Developer ID signature and Apple's notarization on opening. Windows has no signature to
  check: these two are what there is.
- **Or no download at all.** Build the companion from a checkout (`tools/make_companion.sh`),
  after reading or having anything review the code.

Whichever Mac companion they use, it builds Brighter Pocket itself from the source it carries
(the prepared tree, in the app's Resources as `Tolkara-source.tar.gz`), on their own Mac,
with their own Apple Account: the app on their phone is always their own build. Settings >
Advanced can point it at a checkout instead. The Windows companion can't build it: it carries the
app built in the same run, and signs it on the player's PC with their Apple Account.

## Updates in the companion

Sparkle 2 (pinned in `pocket/management/project.yml`) checks the appcast on its schedule and asks before
installing; Settings turns the automatic checks off, and the app menu has Check for Updates.
A build without a public key (any local build until the key is committed, and forks) has
updates off and says so in the menu and Settings. After an update, the companion shows the
new version's CHANGELOG section once; Help > What's New shows it again.

The Windows companion has no updater: when a newer release is out it says so, with a button that
downloads its installer. The new installer replaces the old version and keeps its sign-in details.
