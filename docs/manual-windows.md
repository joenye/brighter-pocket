# Manual setup from Windows

What Brighter Pocket Companion automates, done by hand in PowerShell with public tools. You don't need the companion
for any of it. On a Mac, use [these steps](manual-macos.md) instead.

> **Signing in may not work by hand right now.** Apple changed its sign-in on 25 December 2026, and plumesign, the
> tool step 3 uses, hasn't been updated since. Until it is, use [the companion](https://brighteratlas.com/pocket).

You need:

- 64-bit Windows 10 or 11.
- An iPhone or iPad on iOS 17 or later with about 2 GB free, and a data cable.
- A free [GitHub account](https://github.com/signup): GitHub asks for one before the download in step 2.
- An Apple Account. A free one should do. Signing from a PC isn't Apple's own way
  ([what to know first](windows-sign-in.md)).

1. **Let your PC reach your phone.** Install Apple's own Apple Devices, and the two tools the next steps use:

   ```powershell
   winget install --id 9NP83LWLPZ9K --source msstore
   winget install --exact --id GitHub.cli
   winget install --exact --id Git.Git
   ```

   Open Apple Devices once, connect your phone, unlock it and tap **Trust**. Then close PowerShell and open it again.
2. **Get Pocket**, what goes on your phone. GitHub has already built it from this project's code. Sign in to GitHub:

   ```powershell
   gh auth login
   ```

   Then download Pocket into a new folder and unpack it:

   ```powershell
   New-Item "$HOME\Pocket\app" -ItemType Directory -Force | Out-Null
   cd "$HOME\Pocket"
   $run = gh run list -R joenye/brighter-pocket --workflow ci.yml --branch main --event push --status success --limit 1 --json databaseId --jq ".[0].databaseId"
   gh run download $run -R joenye/brighter-pocket -n windows-pocket-app
   tar -xf Pocket.ipa -C app --strip-components 1
   ```

   `gh run view $run -R joenye/brighter-pocket --web` shows the code it was built from, and how.
3. **Sign in to Apple.** This uses plumesign, the command-line tool of
   [Impactor](https://github.com/claration/impactor), which is open source and does here what Xcode does on a Mac.
   Get it, and check that it is the file these steps were written for:

   ```powershell
   Invoke-WebRequest https://github.com/claration/impactor/releases/download/v2.7.3/plumesign-windows-x86_64.exe -OutFile plumesign.exe
   (Get-FileHash plumesign.exe).Hash -eq "94664749fbbceb9a16bf89583f473dafb9b35c8d058a9d8665dc963b3453c6fc"
   ```

   It must say `True`. Sign in (your password shows as you type it), and look at the certificates the account has:

   ```powershell
   .\plumesign.exe account login
   .\plumesign.exe account certificates
   ```

   **If it lists any that aren't from these steps, stop here.** Where Apple allows no more of them, plumesign removes
   one without asking, and anything signed with it stops opening.
4. **Sign Pocket and install it.** First give it a passphrase. Pocket signs each game update on the phone with a key
   you hand it in step 5, and this lets only your Pocket open that key:

   ```powershell
   $plist = "$PWD\app\BrighterPocket.app\Info.plist"
   $pass = [guid]::NewGuid().ToString("N") + [guid]::NewGuid().ToString("N")
   $text = [IO.File]::ReadAllText($plist)
   $text = $text -replace '(<key>PocketSigningIdentityPassphrase</key>\s*)<string>[^<]*</string>', "`$1<string>$pass</string>"
   [IO.File]::WriteAllText($plist, $text)
   ```

   Then sign a copy and put it on the phone, connected and unlocked:

   ```powershell
   Remove-Item signed -Recurse -ErrorAction Ignore
   Copy-Item app signed -Recurse
   .\plumesign.exe sign --apple-id --package signed\BrighterPocket.app --register-and-install
   ```

5. **Give Pocket its key.** Make the file: your signing key and its certificate, locked with the passphrase, and
   Apple's two public certificates beside it.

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

   In Apple Devices, choose your phone, then **Files**, then **Pocket**, and drag the `LocalSigning` folder in. Then
   delete it from the PC:

   ```powershell
   Remove-Item LocalSigning, profile.plist, certificates.pem, g3.cer, root.cer -Recurse
   ```

6. **Allow it on the phone.** With a free account, the first time: **Settings > General > VPN & Device
   Management**, tap your account, then **Trust**. Then turn on **Developer Mode** in
   **Settings > Privacy & Security**, let it restart, then tap **Turn On**
   ([Apple's guide](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)).
7. **Open Pocket and sign in to Steam.** It takes the key and deletes the file, then the game downloads (about
   1 GB, so use Wi-Fi) and starts.

**To renew**, once a week with a free account or once a year with a paid one, connect the phone, run
`cd "$HOME\Pocket"` and do the last part of step 4 again. If Pocket then says it can't sign the game, do step 5 again.
**To update Pocket**, run `cd "$HOME\Pocket"` and `Remove-Item app, Pocket.ipa -Recurse`, then do the download in
step 2 and all of steps 4 and 5 again.
