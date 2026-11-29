#!/bin/bash
# Distribution release pipeline: build universal, sign with the stable identity
# + hardened runtime, notarize+staple IF Apple credentials are present (they are
# optional — unsigned distribution relies on Sparkle EdDSA-signed in-place
# updates instead), package DMG + update zip, sign the zip for Sparkle, and
# insert the release into appcast.xml.
#
# Required environment (see RELEASING.md):
#   SIGN_IDENTITY       e.g. "Dhikr Development" (self-signed, stable) or
#                       "Developer ID Application: ..." if enrolled
#   VERSION             e.g. 1.0.0  (required)
# Optional — Apple notarization (skipped with a warning when absent):
#   NOTARY_KEY          path to AuthKey_XXXX.p8
#   NOTARY_KEY_ID       the key's ID
#   NOTARY_ISSUER_ID    issuer UUID from App Store Connect
# Optional — Sparkle update signing:
#   SPARKLE_KEY_FILE    ed25519 private key file (default: ~/keys/dhikr-sparkle-ed25519)
#   SPARKLE_SIGN_UPDATE path to Sparkle's sign_update tool
#                       (default: ~/.cache/dhikr-sparkle/bin/sign_update)
set -e
cd "$(dirname "$0")/.."

: "${VERSION:?set VERSION, e.g. VERSION=1.0.0}"
: "${SIGN_IDENTITY:?set SIGN_IDENTITY to your signing cert name}"

echo "== building universal =="
HARDENED_RUNTIME=1 VERSION="$VERSION" ./build.sh

echo "== verifying signature =="
codesign --verify --deep --strict --verbose=2 Dhikr.app

echo "== packaging update zip =="
rm -f dist/Dhikr-$VERSION.zip
mkdir -p dist
ditto -c -k --keepParent Dhikr.app dist/Dhikr-$VERSION.zip

if [ -n "${NOTARY_KEY:-}" ] && [ -n "${NOTARY_KEY_ID:-}" ] && [ -n "${NOTARY_ISSUER_ID:-}" ]; then
    echo "== notarizing =="
    xcrun notarytool submit dist/Dhikr-$VERSION.zip \
        --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" \
        --wait --timeout 20m
    echo "== stapling =="
    xcrun stapler staple Dhikr.app
    xcrun stapler validate Dhikr.app
    # the zip must contain the STAPLED app — rebuild it after stapling
    rm -f dist/Dhikr-$VERSION.zip
    ditto -c -k --keepParent Dhikr.app dist/Dhikr-$VERSION.zip
    echo "== final gatekeeper check =="
    spctl --assess --type execute -vv Dhikr.app && echo "GATEKEEPER: PASS"
else
    echo "NOTE: no notarization credentials — skipping notarize/staple."
    echo "      Users install once via right-click > Open; afterwards Sparkle"
    echo "      updates in place with no further Gatekeeper prompts."
fi

echo "== signing update for Sparkle =="
SIGN_UPDATE="${SPARKLE_SIGN_UPDATE:-$HOME/.cache/dhikr-sparkle/bin/sign_update}"
KEY_FILE="${SPARKLE_KEY_FILE:-$HOME/keys/dhikr-sparkle-ed25519}"
if [ ! -x "$SIGN_UPDATE" ]; then
    echo "ERROR: sign_update not found at $SIGN_UPDATE"
    echo "download Sparkle-2.x.tar.xz and extract bin/, or set SPARKLE_SIGN_UPDATE"
    exit 1
fi
if [ ! -f "$KEY_FILE" ]; then
    echo "ERROR: Sparkle ed25519 private key not found at $KEY_FILE"
    echo "(set SPARKLE_KEY_FILE; the public key is baked into Info.plist)"
    exit 1
fi
SIG_OUTPUT="$("$SIGN_UPDATE" --ed-key-file "$KEY_FILE" dist/Dhikr-$VERSION.zip)"
echo "sign_update: $SIG_OUTPUT"
EDSIG="$(echo "$SIG_OUTPUT" | sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p')"
ZLEN="$(echo "$SIG_OUTPUT" | sed -n 's/.*length="\([^"]*\)".*/\1/p')"
if [ -z "$EDSIG" ] || [ -z "$ZLEN" ]; then
    echo "ERROR: could not parse edSignature/length from sign_update output"
    exit 1
fi

echo "== updating appcast.xml =="
BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Dhikr.app/Contents/Info.plist)"
ZIP_URL="https://github.com/zubayrali/dhikr/releases/download/v$VERSION/Dhikr-$VERSION.zip"
scripts/update-appcast.py --version "$VERSION" --build "$BUILD_NUMBER" \
    --length "$ZLEN" --sig "$EDSIG" --url "$ZIP_URL"

echo "== packaging DMG =="
rm -rf dist/dmg-root dist/Dhikr-$VERSION.dmg
mkdir -p dist/dmg-root
cp -R Dhikr.app dist/dmg-root/
ln -s /Applications dist/dmg-root/Applications
hdiutil create -volname "Dhikr" -srcfolder dist/dmg-root \
    -ov -format UDZO dist/Dhikr-$VERSION.dmg
rm -rf dist/dmg-root

echo "RELEASE READY: dist/Dhikr-$VERSION.dmg + dist/Dhikr-$VERSION.zip"
echo "appcast.xml updated — commit and push it so clients see the update."
