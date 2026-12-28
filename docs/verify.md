# Verify Brighter Pocket yourself

You don't have to take our word for it. **The companion you download is built by GitHub's own machines, from
the source code you can see here.** Nobody builds it on their own computer and uploads it. GitHub signs a
record of each build, so you can check that your download really came from this code.

## Check your download

1. Install [GitHub's command-line tool](https://cli.github.com) and sign in with `gh auth login`.
2. In the folder with your download, run the line for it:

   ```bash
   gh attestation verify Brighter-Pocket-Companion.dmg -R joenye/brighter-pocket         # macOS
   gh attestation verify Brighter-Pocket-Companion-Setup.exe -R joenye/brighter-pocket   # Windows
   ```

3. **Verification succeeded** means GitHub built that exact file from this repository. If even one byte had
   been changed since, it would fail.

You can also watch the builds: every release has its
[public log](https://github.com/joenye/brighter-pocket/actions/workflows/release.yml), and
[the steps it follows](../.github/workflows/release.yml) are in the source too.

## What runs on your phone

- **Set up from macOS:** your own Mac builds the app, from the source inside the companion.
- **Set up from Windows:** the app is already inside the companion, built by GitHub in the same run. The
  companion signs it with your Apple Account.

## Check the code

- **Ask an AI assistant.** Not a programmer? Try: *"Review github.com/joenye/brighter-pocket. Does it change
  the Brighter Shores client, read the game's memory or screen, automate input, touch the game's network
  traffic, or send my Steam password or any data anywhere other than Steam? Check each claim in its README
  against the code."*
- **Read it yourself.** Steam sign-in, the game's download and its updates: `pocket/launcher/Pocket/`. The macOS
  companion: `pocket/management/`. The Windows companion, its Apple sign-in included: `windows/core/src/`.
  Changes to Tolkara: `pocket/patches/`, each with its reason at the top.
- **Build it yourself.** See [For developers](../README.md#for-developers).
