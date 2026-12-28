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

Everything here is done by you, in PowerShell, with public tools: nothing of ours runs on your PC. You also need
64-bit Windows 10 or 11 and a free [GitHub account](https://github.com/signup): only a Mac can build an iPhone
app, so your own copy of the project builds it on a Mac that GitHub lends you.

**Use an Apple Account made just for this** ([make one](https://account.apple.com)). Signing apps from a PC isn't
Apple's own way ([what to know first](windows-sign-in.md)), and the signing tool in step 5 removes an existing
certificate of the account's without asking if Apple allows no more. Apps signed with it would stop opening.

1. **Install the tools**, then close PowerShell and open it again:

   ```powershell
   winget install --exact --id Git.Git
   winget install --exact --id GitHub.cli
   winget install --id 9NP83LWLPZ9K --source msstore
   ```

   The last one is Apple's own Apple Devices app. Open it once, connect your phone, unlock it and tap **Trust**.
2. **Copy the project to your GitHub account**, and to your PC:

   ```powershell
   gh auth login
   gh repo fork joenye/brighter-pocket --clone
   cd brighter-pocket
   gh repo set-default "$(gh api user --jq .login)/brighter-pocket"
   ```

3. **Build Pocket.** Run `gh browse --settings`, choose **Actions** at the top, and turn workflows on for your copy
   if it asks. Then start the build, and follow it until it finishes:

   ```powershell
   gh workflow run app.yml
   gh run watch
   ```

   Download what it built into a folder named `app`:

   ```powershell
   gh run download -n Pocket -D app
   ```

4. **Give your copy a passphrase.** Pocket signs each game update on the phone, with a key you hand it in step 7.
   This lets only your copy open that key:

   ```powershell
   $plist = "$PWD\app\BrighterPocket.app\Info.plist"
   $pass = [guid]::NewGuid().ToString("N") + [guid]::NewGuid().ToString("N")
   $text = [IO.File]::ReadAllText($plist)
   $text = $text -replace '(<key>PocketSigningIdentityPassphrase</key>\s*)<string>[^<]*</string>', "`$1<string>$pass</string>"
   [IO.File]::WriteAllText($plist, $text)
   ```

5. **Sign Pocket and install it**, with the phone connected and unlocked. This uses plumesign, the command-line
   tool of [Impactor](https://github.com/claration/impactor), which is open source and does here what Xcode does on
   a Mac. Get it, and check that it is the file these steps were written for:

   ```powershell
   Invoke-WebRequest https://github.com/claration/impactor/releases/download/v2.7.3/plumesign-windows-x86_64.exe -OutFile plumesign.exe
   (Get-FileHash plumesign.exe).Hash -eq "94664749fbbceb9a16bf89583f473dafb9b35c8d058a9d8665dc963b3453c6fc"
   ```

   It must say `True`. Sign in to Apple (your password shows as you type it), and look at the certificates the
   account has:

   ```powershell
   .\plumesign.exe account login
   .\plumesign.exe account certificates
   ```

   If it lists any that aren't from these steps, stop here and use another Apple Account. If not, sign a copy of
   the app and put it on the phone:

   ```powershell
   Remove-Item signed -Recurse -ErrorAction Ignore
   Copy-Item app signed -Recurse
   .\plumesign.exe sign --apple-id --package signed\BrighterPocket.app --register-and-install
   ```

6. **Make the key file for Pocket**: your signing key and its certificate, locked with the passphrase, and Apple's
   two public certificates beside it.

   ```powershell
   $openssl = "$env:ProgramFiles\Git\mingw64\bin\openssl.exe"
   $key = (Get-ChildItem "$env:APPDATA\PlumeImpactor\keys\*\key.pem" | Sort-Object LastWriteTime | Select-Object -Last 1).FullName
   $pass = [regex]::Match([IO.File]::ReadAllText("$PWD\app\BrighterPocket.app\Info.plist"), 'Passphrase</key>\s*<string>([^<]+)').Groups[1].Value
   New-Item LocalSigning -ItemType Directory -Force | Out-Null

   # The certificates in the profile the app was signed with
   & $openssl smime -verify -noverify -inform der -in signed\BrighterPocket.app\embedded.mobileprovision -out profile.plist
   $list = [regex]::Match([IO.File]::ReadAllText("$PWD\profile.plist"), '(?s)<key>DeveloperCertificates</key>\s*<array>(.*?)</array>').Groups[1].Value
   [regex]::Matches($list, '(?s)<data>(.*?)</data>') | ForEach-Object {
       "-----BEGIN CERTIFICATE-----"
       ($_.Groups[1].Value -replace '\s', '') -replace '(.{64})', "`$1`n"
       "-----END CERTIFICATE-----"
   } | Set-Content certificates.pem -Encoding ascii

   # Your key with its certificate, in the form every iOS reads
   & $openssl pkcs12 -export -inkey $key -in certificates.pem -out LocalSigning\identity.p12 -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -passout "pass:$pass"

   # Apple's own certificates, from Apple
   Invoke-WebRequest https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer -OutFile g3.cer
   Invoke-WebRequest https://www.apple.com/appleca/AppleIncRootCertificate.cer -OutFile root.cer
   "g3.cer", "root.cer" | ForEach-Object { & $openssl x509 -inform der -in $_ } | Set-Content LocalSigning\identity-chain.pem -Encoding ascii
   ```

7. **Hand it to Pocket.** Open Apple Devices, choose your phone, then **Files**, then **Pocket**, and drag the
   `LocalSigning` folder in. Then delete it from the PC:

   ```powershell
   Remove-Item LocalSigning, profile.plist, certificates.pem, g3.cer, root.cer -Recurse
   ```

8. **Allow it on the phone.** With a free account, the first time: **Settings > General > VPN & Device
   Management**, tap your account, then **Trust**. Then turn on **Developer Mode** in
   **Settings > Privacy & Security**, let it restart, then tap **Turn On**
   ([Apple's guide](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)).
9. **Open Pocket and sign in to Steam.** It takes the key and deletes the file, then the game downloads (about
   1 GB, so use Wi-Fi) and starts.

**To renew**, once a week with a free account or once a year with a paid one, open PowerShell in the
`brighter-pocket` folder and do the last part of step 5 again. If Pocket then says it can't sign the game, do steps 6
and 7 again.
**To update Pocket**, run `gh repo sync "$(gh api user --jq .login)/brighter-pocket"` and `Remove-Item app -Recurse`,
then start again at step 3.
