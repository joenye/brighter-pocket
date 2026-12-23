# Manual setup

Every step written out, [from macOS](#from-macos) or [from Windows](#from-windows). Brighter Pocket
Companion does it for you instead: see [Installation](../README.md#installation).

You need an iPhone or iPad on iOS 17 or later with about 2 GB free, a cable, an Apple Account (a free
one should do) and a Steam account that owns Brighter Shores.

## From macOS

You also need a Mac with Apple silicon on macOS 26.6 or later, [Homebrew](https://brew.sh), and
[Xcode](https://apps.apple.com/app/xcode/id497799835), opened once and signed in to your Apple Account
(**Xcode > Settings > Apple Accounts**).

1. **Connect your phone**, unlock it and tap **Trust**. Turn on **Developer Mode** in
   **Settings > Privacy & Security**, let it restart, then tap **Turn On**
   ([Apple's guide](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)).
2. **Get the code**, in Terminal:

   ```bash
   git clone https://github.com/joenye/brighter-pocket
   cd brighter-pocket
   brew install xcodegen
   ```

3. **Find your team and your phone:**

   ```bash
   defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier | grep -E "teamID|teamName"
   xcrun devicectl list devices
   ```

   If it can't find `devicectl`, run `sudo xcode-select -s /Applications/Xcode.app` and try again.

4. **Save them** in a new file named `local.env`, in the same folder:

   ```bash
   DEVELOPMENT_TEAM=ABCDE12345
   DEVICE=00008150-0000000000000000
   TOLKARA_BUNDLE_ID=com.yourname.pocket
   TOLKARA_SIGNING=personal
   ```

   `DEVELOPMENT_TEAM` is your `teamID`, `DEVICE` your phone's identifier from the list, and
   `TOLKARA_BUNDLE_ID` any name of your own. Leave out the last line if you pay for the Apple Developer
   Program.
5. **Build and install Pocket**, with the phone connected and unlocked:

   ```bash
   python3 tools/prepare.py
   (cd build/platform && tools/install.sh)
   ```

   If macOS asks to use a key in your keychain, type your Mac's password and click **Allow**: the key
   lets your phone sign game updates.
6. **Trust your Apple Account on the phone** (free accounts, the first time):
   **Settings > General > VPN & Device Management**, tap your account, then **Trust**.
7. **Open Pocket and sign in to Steam.** The game downloads (about 1 GB, so use Wi-Fi) and starts.

**To renew**, once a week with a free account or once a year with a paid one, do step 5 again.
**To update Pocket**, run `git pull` first.

## From Windows

You also need a PC with 64-bit Windows 10 or 11. On a PC, only Brighter Pocket Companion can sign and
install Pocket, so these steps use it too.

1. **Download
   [Brighter-Pocket-Companion-Setup.exe](https://github.com/joenye/brighter-pocket/releases/latest/download/Brighter-Pocket-Companion-Setup.exe)**
   and open it. It isn't signed with a Windows certificate, so if Windows warns you, choose
   **More info**, then **Run anyway**.
2. **Choose Install Apple's Driver**, then **Yes** when Windows asks. It lets your PC reach your phone.
   If the PC has iTunes or Apple Devices, it may be there already.
3. **Connect your phone**, unlock it and tap **Trust**.
4. **Sign in to Apple** with your Apple Account and the code Apple sends you.
   [What to know first](windows.md#what-to-know-before-signing-in).
5. **Choose Install Pocket.**
6. **Allow it on the phone.** With a free account, the first time: **Settings > General > VPN & Device
   Management**, tap your account, then **Trust**. Then turn on **Developer Mode** in
   **Settings > Privacy & Security**, let it restart, then tap **Turn On**
   ([Apple's guide](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)).
7. **Open Pocket and sign in to Steam.** The game downloads (about 1 GB, so use Wi-Fi) and starts.

**To renew**, once a week with a free account or once a year with a paid one, connect the phone, open the
companion and choose **Renew Pocket**.
