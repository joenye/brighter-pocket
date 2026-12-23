#!/bin/bash
# Gives Brighter Pocket on the device your Apple Development identity, so that it signs the page
# container for the game it downloads, and for each update, itself
# (launcher/Pocket/PocketLocalSigning.m). tools/install.sh runs this after installing the app
# with Local signing: the key goes over the cable inside a PKCS#12 file, with the certificates
# that complete its chain, and only the app just installed can open it, with the passphrase
# install.sh put in its Info.plist. The app takes both at its next start, keeps them in its
# keychain and deletes the files. Does nothing when the app already has this Mac's current
# identity with its chain (--again gives it again regardless). macOS may ask to allow the
# export of the key: choose Allow and enter your Mac password.
#
# usage: tools/give_signing_identity.sh DEVICE BUNDLE_ID TEAM_ID [--again]
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# -ge 3 ] || { echo "usage: tools/give_signing_identity.sh DEVICE BUNDLE_ID TEAM_ID [--again]"; exit 2; }
DEVICE=$1; BUNDLE=$2; TEAM=$3
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
PASSPHRASE=$(sed -n 's/^POCKET_SIGNING_PASSPHRASE = //p' build/signing-identity/passphrase.xcconfig 2>/dev/null || true)
[ -n "$PASSPHRASE" ] || { echo "No passphrase for the installed app: run tools/install.sh, which gives the identity itself"; exit 1; }
TOOL=build/signing-identity/export_signing_identity
if [ ! -x "$TOOL" ] || [ tools/export_signing_identity.m -nt "$TOOL" ]; then
    xcrun clang -fobjc-arc -O1 -Wall -Wextra -Werror -framework Foundation -framework Security \
        tools/export_signing_identity.m -o "$TOOL"
fi
# The app notes the identity it keeps in Documents/LocalSigning/identity.txt: its name, its
# certificate's SHA-1 and how many chain certificates came with it. The same certificate as
# this Mac's, with its chain: nothing to do.
if [ "${4:-}" != --again ] && xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer \
        --domain-identifier "$BUNDLE" --source Documents/LocalSigning/identity.txt --destination "$WORK/identity.txt" \
        > /dev/null 2>&1 && [ -s "$WORK/identity.txt" ]; then
    MINE=$("$TOOL" --fingerprint "$TEAM" 2>/dev/null || true)
    if [ -n "$MINE" ] && [ "$(sed -n 2p "$WORK/identity.txt")" = "$MINE" ] && [ "$(sed -n 3p "$WORK/identity.txt")" -gt 0 ] 2>/dev/null; then
        echo "Brighter Pocket on this device already signs with $(head -n 1 "$WORK/identity.txt")."
        exit 0
    fi
    echo "The developer identity on the device is not this Mac's current one; giving it again."
fi
echo "Giving Brighter Pocket your developer identity, so it signs new builds of the game itself."
echo "macOS may ask to allow the export of its key: choose Allow and enter your Mac password."
mkdir "$WORK/give"
SIGNING_PASSPHRASE="$PASSPHRASE" "$TOOL" "$TEAM" "$WORK/give/identity.p12" "$WORK/give/identity-chain.pem"
copy() {   # SOURCE DESTINATION
    xcrun devicectl device copy to --device "$DEVICE" --domain-type appDataContainer --domain-identifier "$BUNDLE" \
        --source "$1" --destination "$2" >> "$WORK/copy.log" 2>&1
}
copy_files() {   # (the key last: the app takes it with the chain beside it)
    copy "$WORK/give/identity-chain.pem" Documents/LocalSigning/identity-chain.pem \
        && copy "$WORK/give/identity.p12" Documents/LocalSigning/identity.p12
}
# An app never opened has no Documents/LocalSigning yet: the whole folder goes over then, or, where the device
# takes neither, the app is opened once, which makes it.
copy_files || copy "$WORK/give" Documents/LocalSigning \
    || { xcrun devicectl device process launch --terminate-existing --device "$DEVICE" "$BUNDLE" >> "$WORK/copy.log" 2>&1 && sleep 3 && copy_files; } \
    || { cat "$WORK/copy.log"; echo "COPY FAILED: keep the device connected and unlocked"; exit 1; }
echo "Brighter Pocket has your developer identity: it signs the game on the device."
