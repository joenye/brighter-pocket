# Changelog

What changed in each release of Brighter Pocket: the app on your iPhone or iPad and Brighter
Pocket Companion, the macOS or Windows app that sets it up and renews it (one version for all,
`VERSION`).
This is the one source of the release notes: the macOS companion shows its version's section after it
updates itself, each GitHub release's notes and appcast entry are its section, and
[brighteratlas.com's What's New](https://brighteratlas.com/whats-new?for=pocket) is generated
from it (brighter-atlas `scripts/pocket/notes.ts`). So each section is written as those notes are:
a headline of a few words (at most 48 characters) under the heading, then one line a change (at
most 200 characters), for players, with no dashes, emoji or exclamation marks.
`tools/check_changelog.py` checks it. The format is
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

Updates download straight away on Windows

- On Windows, Download on the companion's update notice now gets the installer itself, not its page on GitHub.

## [1.0.3] - 2026-12-31

Signing in from Windows works again

- Fixed signing in on Windows, which said "That email isn't an Apple Account" since Apple changed its sign-in on 25 December.

## [1.0.2] - 2026-12-27

Crash beside a playing video fixed

- Fixed a crash when a video plays beside Pocket. Renew Pocket with the companion to get it.

## [1.0.1] - 2026-12-23

No Microsoft Store app needed on Windows

- On Windows, the companion now installs Apple's driver for you, straight from Apple, so you don't need the Apple Devices app.
- The Developer Mode step links to Apple's guide, and on Windows it now stays there while your phone restarts.
- Nothing changes in Pocket on your phone, so there's no need to renew it for this.

## [1.0.0] - 2026-12-23

Set up from Windows

- Brighter Pocket Companion is now on Windows too: install and renew Brighter Pocket from a PC, with no Mac or Xcode.
- Pocket now downloads the game from Steam on your phone, so a Mac or PC needs neither Steam nor the game to set it up.
- Pocket and its companion no longer send any usage counts.
- The companion checks everything again when you come back to it, returns to any step that needs you, and has Start Over.
- A game download or update that gets cut short now goes on where it stopped, and trying again reconnects to Steam first.
- Signing in to Steam while the game runs now works at once, with no restart, even while a game update downloads.
- Pocket stays signed in when Steam or your connection drops for a moment, and no longer mistakes itself for another device.
- When a game update needs a restart, Pocket says so once it has downloaded, and Settings has Restart to Update.
- Tap the game with three fingers to switch between touch and the cursor.
- Share Bug Report, in Settings and wherever something goes wrong, gives you one file to send us, without your Steam details.
- Pocket's screens are dark again, simpler, and say what to do in plain words.
- The game keeps running while another app plays sound, and its own sound comes back after a call.
- With Keep Clear of Notch and Corners on, the buttons move into the black space beside the game where they fit.

## [0.9.7] - 2026-12-07

Switching apps

- Switching to another app and back no longer drops room or entity graphics.

## [0.9.6] - 2026-11-19

Resolution

- New Resolution setting trades sharpness for smoother play and battery, and the first-install screen is clearer.

## [0.9.5] - 2026-11-19

Smoother first install

- A first install now starts the game by itself, and settings get Check for Updates for the game and Pocket and an exact cursor speed.

## [0.9.4] - 2026-11-19

Another device closing the game

- The "running on another device" warning clears as soon as that game closes.

## [0.9.3] - 2026-11-19

New version alerts

- Pocket tells you when a new version is out.

## [0.9.2] - 2026-11-19

Playing on more than one device

- Better Steam session handling when you're signed in on more than one device.

## [0.9.1] - 2026-11-15

A fix for free Apple Developer Accounts

### Fixed

- Fixed the game stopping while it starts with a free Apple Developer Account.

## [0.9.0] - 2026-11-14

Play Brighter Shores natively on iOS

### Added

- The game's own macOS version on your iPhone or iPad, unmodified, signed in to Steam.
- Game updates download on the phone.
- Easy setup from Brighter Pocket Companion.
