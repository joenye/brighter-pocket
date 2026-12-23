# Brighter Pocket Companion for Windows

The companion for Windows (`windows/`) installs and renews Pocket on an iPhone or iPad from a PC, with no
Mac and no Xcode. To set it up, see [From Windows](../README.md#from-windows), or each step written out
in [Manual setup](manual-setup.md#from-windows).

**It's new.** If a step fails, please
[open an issue](https://github.com/joenye/brighter-pocket/issues) with what **Copy Bug Report** gives you.

## Renewing and updating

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

## Apple's driver

Windows needs Apple's USB driver to reach an iPhone or iPad. If the PC has none, the companion offers to
install it: it downloads Apple's own installer from Apple (Apple Mobile Device Support, 40 MB, a part of
iTunes), checks that it is exactly the file it knows, and runs it. Windows asks for your permission and
names Apple as its publisher. It is Apple's software, under [Apple's terms](https://www.apple.com/legal/sla/).

If it won't install, get [Apple Devices](https://apps.microsoft.com/detail/9NP83LWLPZ9K) from the
Microsoft Store and open it once: it brings the same driver. A PC that has iTunes or Apple Devices may
need nothing.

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

Apple's driver is an app of its own in Windows, **Apple Mobile Device Support**.

When it opens, it asks GitHub which release is the newest, and sends nothing about you with that.

## Removing it

1. On the phone, tap **Sign Out of Steam** in Pocket's settings, then delete Pocket.
2. On the PC, uninstall Brighter Pocket Companion in **Settings > Apps**, and Apple Mobile Device
   Support too if nothing else of yours uses it (iTunes does).
3. Delete the folder `%LOCALAPPDATA%\com.brighteratlas.pocket.companion`.
4. In **Credential Manager > Windows Credentials**, remove the entries that name Brighter Pocket
   Companion: the signing key and the device identity.
5. To end the certificate too: it stops by itself within a year, and with a paid membership you can
   revoke it at [developer.apple.com/account](https://developer.apple.com/account).

## How it works

`windows/core` does everything and is tested on any system; `windows/app` is the window (Tauri). The steps
to do on the phone and what each known failure says come from `pocket/companion/words.json`, which the Mac's
companion reads too.

1. **Apple's driver** (`driver.rs`): one version of Apple's installer, by its address and SHA-256. The file
   is held open from its check until Windows Installer ends, so that nothing can replace it. CI installs
   it on a clean Windows and sees the driver answer. When Apple moves it, or for a newer version, take
   both from [Microsoft's package list](https://github.com/microsoft/winget-pkgs/tree/master/manifests/a/Apple/AppleMobileDeviceSupport).
2. **The app** is part of the program: `windows/app/Pocket.ipa`, made on a Mac by
   `tools/build_ios.py --companion windows`. It holds nothing of the game. It differs from the
   Mac's build in its Info.plist (`PocketCompanionComputer` names the PC in its texts) and in its bundle
   identifier, so it never replaces an app the Mac companion installed. As in the Mac's, its
   compatibility libraries are made from `pocket/profiles/brighter-shores/imports.json`, the names of the
   Apple and Steam functions the client imports: after a game update that imports others, write it again
   with `--for-client --write-plan` (`tests/run.sh` checks that it covers the client that is there).
3. **Signing** (`install.rs`): the device and app identifier registered with the player's account,
   a certificate and profile, the app signed and copied over the cable. The companion asks Apple
   for its own certificate first and stops if Apple doesn't answer, rather than have a second one
   made. A certificate is removed only if the player picks it. Work that goes silent for minutes is
   given up (`limit.rs`), and Cancel stops it at any point.
4. **The signing identity** (`identity.rs`): the key goes into the app's Documents as a PKCS#12
   file, in the older form (3DES, SHA-1) because iOS 17 can't open the newer one; its passphrase, new each time, is in the installed app's Info.plist. Pocket moves the key
   to its keychain at its next start and deletes the file (`PocketLocalSigning.m`), as with the
   Mac's `tools/give_signing_identity.sh`. It signs with that certificate by its fingerprint: these
   are named "iPhone Developer", not "Apple Development" as Xcode's are.
5. **The game**: with none on the device, Pocket signs in to Steam and downloads it, then signs its
   copy of the code and starts it. A download that is cut short goes on where it stopped.

## Building it

```bash
tools/build_ios.py --companion windows --out windows/app/Pocket.ipa   # on a Mac
cd windows && cargo test -p pocket-setup                              # any system
npx @tauri-apps/cli@2.13.1 build                                      # on Windows, in windows/app: the installer
```
