# Setting up from Windows

Brighter Pocket Companion for Windows (`windows/`) installs Pocket on an iPhone or iPad from a PC,
with no Mac and no Xcode.

**It's new.** If a step fails, please
[open an issue](https://github.com/joenye/brighter-pocket/issues) with what **Copy Bug Report** gives you.

## What you need

- A PC with Windows 10 or 11 (64-bit), and Apple's free
  [Apple Devices](https://apps.microsoft.com/detail/9NP83LWLPZ9K) app (or iTunes): it brings the
  driver that reaches the phone.
- An iPhone or iPad on iOS 17 or later, about 2 GB free, and a cable that carries data.
- An Apple Account. A free one works, and it doesn't have to be the one on the phone: you can
  [make one](https://account.apple.com) just for this.
- A Steam account that owns Brighter Shores. The game doesn't need to be on the PC.

## Manual steps

The companion guides you through all of this and checks each step. Here it is written out. On a PC
only the companion can sign and install Pocket, so these steps use it too; doing it without a
companion takes [a Mac](../README.md#manual-setup).

1. Download
   [Brighter-Pocket-Companion-Setup.exe](https://github.com/joenye/brighter-pocket/releases/latest/download/Brighter-Pocket-Companion-Setup.exe)
   and open it. It isn't signed with a Windows certificate, so Windows may say it "protected your
   PC": choose **More info**, then **Run anyway**. ([Check the download](../README.md#verify-it-yourself)
   first if you like.)
2. Follow its steps: Apple's driver, your iPhone or iPad (tap **Trust**), your Apple Account (with
   the code Apple sends), then **Install Pocket**.
3. On the phone: trust your Apple Account in **Settings > General > VPN & Device Management** (free
   accounts, the first time) and turn on **Developer Mode** in **Settings > Privacy & Security**.
4. Open Pocket and sign in to Steam. The game downloads from Steam (about 1 GB) and starts.

With a free Apple Account, come back once a week and choose **Renew Pocket**; miss one and nothing
is lost. A paid Apple Developer Program membership makes it once a year. Renew with the same Apple
Account: with another, iOS sees a different app, and you get a second Pocket beside the first.

**Coming back:** the companion checks everything again when its window is in front: the driver, the
phone, whether Pocket is still on it and until when, and now and then whether Apple still takes your
sign-in. If something no longer holds, it returns to that step. **Start Over** goes back to the first
one; it keeps a sign-in Apple still takes (**Sign Out** is on its page) and changes nothing on the
phone.

**New versions:** the companion says when one is out and takes you to the download. Install it over
the old one, then choose **Renew Pocket** to update the phone. The game and your settings stay.

## Why an Apple Account

iOS runs only signed code, and Pocket also has to sign a copy of the game's code on the phone,
after each game update too. Both need a certificate, which Apple gives only to an Apple Account.
Nothing in the companion can go round that.

## What to know before signing in

- **It is not Apple's own way.** The companion signs in as Xcode does, through
  [isideload](https://github.com/nab138/isideload), the library sideloading tools use. Apple
  doesn't support it for other apps, has blocked it several times since October 2026, and could
  act on an account that uses it. If that worries you, use an Apple Account made for this.
- **Your password** goes only to Apple: the sign-in proves you know it without sending it. It is
  not kept, so each renewal asks again.
- **The anisette server.** Apple asks every sign-in for data naming the device it comes from, which
  a PC can't make. It comes from a server run by isideload's author (`ani.iloader.app`), and the
  sign-in describes itself to Apple as a Mac's. The server sees your internet address and that a
  sign-in happens, never your account or password. **Advanced** on the sign-in page takes another
  server's address, such as your own.
- **When Apple refuses:** in December 2026 Apple turned away about half of all first sign-ins made
  this way, whatever the account ("possible environment mismatch"), and its server was often busy. The
  companion tries again by itself, with a new device identity where that is what helps, for up to a
  minute, and never sends your password's proof more than twice. If it still fails, wait a few
  minutes. For other refusals, choose **Start Fresh** under **Advanced** and sign in again.

## What it keeps

- In Windows Credential Manager: the signing key, so that a renewal uses the same certificate, and
  the device identity from the anisette server.
- In `%LOCALAPPDATA%\com.brighteratlas.pocket.companion`: your Apple Account's email, its team, and
  the devices Pocket is on and until when.
- On the phone: a copy of the signing key, which Pocket moves to its keychain the first time it
  opens. Until then it is a file in Pocket's own folder.

When it opens, it asks GitHub which release is the newest, and sends nothing about you with that.

## Removing it

1. On the phone, tap **Sign Out of Steam** in Pocket's settings, then delete Pocket.
2. On the PC, uninstall Brighter Pocket Companion in **Settings > Apps**.
3. Delete the folder `%LOCALAPPDATA%\com.brighteratlas.pocket.companion`.
4. In **Credential Manager > Windows Credentials**, remove the entries that name Brighter Pocket
   Companion: the signing key and the device identity.
5. To end the certificate too: it stops by itself within a year, and with a paid membership you can
   revoke it at [developer.apple.com/account](https://developer.apple.com/account).

## How it works

`windows/core` does everything and is tested on any system; `windows/app` is the window (Tauri). The steps
to do on the phone and what each known failure says come from `pocket/companion/words.json`, which the Mac's
companion reads too.

1. **The app** is part of the program: `windows/app/Pocket.ipa`, made on a Mac by
   `tools/build_ios.py --companion windows`. It holds nothing of the game. It differs from the
   Mac's build in its Info.plist (`PocketCompanionComputer` names the PC in its texts) and in its bundle
   identifier, so it never replaces an app the Mac companion installed. As in the Mac's, its
   compatibility libraries are made from `pocket/profiles/brighter-shores/imports.json`, the names of the
   Apple and Steam functions the client imports: after a game update that imports others, write it again
   with `--for-client --write-plan` (`tests/run.sh` checks that it covers the client that is there).
2. **Signing** (`install.rs`): the device and app identifier registered with the player's account,
   a certificate and profile, the app signed and copied over the cable. The companion asks Apple
   for its own certificate first and stops if Apple doesn't answer, rather than have a second one
   made. A certificate is removed only if the player picks it. Work that goes silent for minutes is
   given up (`limit.rs`), and Cancel stops it at any point.
3. **The signing identity** (`identity.rs`): the key goes into the app's Documents as a PKCS#12
   file, in the older form (3DES, SHA-1) because iOS 17 can't open the newer one; its passphrase, new each time, is in the installed app's Info.plist. Pocket moves the key
   to its keychain at its next start and deletes the file (`PocketLocalSigning.m`), as with the
   Mac's `tools/give_signing_identity.sh`. It signs with that certificate by its fingerprint: these
   are named "iPhone Developer", not "Apple Development" as Xcode's are.
4. **The game**: with none on the device, Pocket signs in to Steam and downloads it, then signs its
   copy of the code and starts it. A download that is cut short goes on where it stopped.

## Building it

```bash
tools/build_ios.py --companion windows --out windows/app/Pocket.ipa   # on a Mac
cd windows && cargo test -p pocket-setup                              # any system
npx @tauri-apps/cli@2.13.1 build                                      # on Windows, in windows/app: the installer
```
