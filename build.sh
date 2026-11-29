#!/bin/bash
# Builds Dhikr.app (universal, macOS 14+) and signs it with the stable
# self-signed 'Dhikr Development' identity (auto-created) so TCC permissions
# survive rebuilds; falls back to ad-hoc if unavailable.
#   ./build.sh          build
#   ./build.sh run      build and open
set -eo pipefail
cd "$(dirname "$0")"
# ensure stable signing identity exists (creates once, idempotent) — without it
# mic permission re-prompts on every rebuild
"$(dirname "$0")/scripts/ensure-signing-cert.sh" 2>/dev/null || true
APP=Dhikr.app
VERSION=${VERSION:-0.1.0}
# recording provenance: every session log names the build that produced it
GIT_COMMIT="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
git diff --quiet HEAD 2>/dev/null || GIT_COMMIT="$GIT_COMMIT-dirty"
MIN_MACOS=14.0
MIN_LINKED_SDK=26.0
SDK_VER="$(xcrun --sdk macosx --show-sdk-version)"

version_at_least() {
  awk -v actual="$1" -v required="$2" 'BEGIN {
    na = split(actual, a, ".")
    nr = split(required, r, ".")
    n = (na > nr ? na : nr)
    for (i = 1; i <= n; i++) {
      av = (i <= na ? a[i] + 0 : 0)
      rv = (i <= nr ? r[i] + 0 : 0)
      if (av > rv) exit 0
      if (av < rv) exit 1
    }
    exit 0
  }'
}

build_version_rows() {
  otool -l "$1" | awk '
    $1 == "cmd" && $2 == "LC_BUILD_VERSION" { in_build = 1; minos = "" }
    in_build && $1 == "minos" { minos = $2 }
    in_build && $1 == "sdk" { print minos, $2; in_build = 0 }
  '
}

binary_has_desired_build_version() {
  local rows row minos sdk count=0
  rows="$(build_version_rows "$1")" || return 1
  [ -n "$rows" ] || return 1
  while IFS= read -r row; do
    count=$((count + 1))
    minos=${row%% *}
    sdk=${row##* }
    [ "$minos" = "$MIN_MACOS" ] || return 1
    [ "$sdk" = "$SDK_VER" ] || return 1
  done <<< "$rows"
  [ "$count" -gt 0 ]
}

verify_build_version() {
  local rows row minos sdk count=0 failures=0
  rows="$(build_version_rows "$1")"
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    count=$((count + 1))
    minos=${row%% *}
    sdk=${row##* }
    if [ "$minos" != "$MIN_MACOS" ]; then
      echo "ERROR: Mach-O minos is $minos, expected $MIN_MACOS"
      failures=1
    fi
    if ! version_at_least "$sdk" "$MIN_LINKED_SDK"; then
      echo "ERROR: Mach-O linked SDK is $sdk, expected at least $MIN_LINKED_SDK"
      failures=1
    fi
  done <<< "$rows"
  if [ "$count" -eq 0 ]; then
    echo "ERROR: no LC_BUILD_VERSION entries found in $1"
    return 1
  fi
  if [ "$failures" -ne 0 ]; then
    echo "ERROR: refusing to sign or ship a binary in macOS compatibility mode"
    return 1
  fi
  echo "Mach-O build version verified ($count slice(s)): minos $MIN_MACOS, sdk $SDK_VER"
}

rm -rf "$APP" .build/universal
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" .build/universal

# universal release build via SwiftPM
swift build -c release --arch arm64 --arch x86_64 \
  -Xlinker -platform_version -Xlinker macos -Xlinker "$MIN_MACOS" -Xlinker "$SDK_VER" \
  2>&1 | tail -1

BIN=.build/apple/Products/Release/dhikr
if [ ! -f "$BIN" ]; then BIN=.build/out/Products/Release/dhikr; fi
if [ ! -f "$BIN" ]; then BIN=$(find .build -name dhikr -type f -path "*/Products/Release/*" | head -1); fi
cp "$BIN" "$APP/Contents/MacOS/Dhikr"

if ! binary_has_desired_build_version "$APP/Contents/MacOS/Dhikr"; then
  echo "SwiftPM linked SDK mismatch; stamping macos $MIN_MACOS / sdk $SDK_VER with vtool"
  vtool -set-build-version macos "$MIN_MACOS" "$SDK_VER" \
    -output "$APP/Contents/MacOS/Dhikr.stamped" "$APP/Contents/MacOS/Dhikr"
  mv "$APP/Contents/MacOS/Dhikr.stamped" "$APP/Contents/MacOS/Dhikr"
fi
verify_build_version "$APP/Contents/MacOS/Dhikr"

# CoreML model artifacts (~131MB fp16) — the on-device Arabic ASR brain
MODELS_SRC="eval/nawah-coreml/build/compiled"
if [ -d "$MODELS_SRC" ]; then
  mkdir -p "$APP/Contents/Resources/Models"
  for m in Preprocessor Encoder DecoderJoint Decoder_fp32; do
    cp -R "$MODELS_SRC/$m.mlmodelc" "$APP/Contents/Resources/Models/"
  done
  cp "$MODELS_SRC/parakeet_vocab.json" "$APP/Contents/Resources/Models/"
  cp "$MODELS_SRC/tokenizer_bpe1024.json" "$APP/Contents/Resources/Models/"
  cp "$MODELS_SRC/nawah_joiner.bin" "$APP/Contents/Resources/Models/"
  SILERO_SRC="eval/silero-coreml/build/compiled/SileroVAD.mlmodelc"
  if [ -d "$SILERO_SRC" ]; then
    cp -R "$SILERO_SRC" "$APP/Contents/Resources/Models/"
  else
    echo "WARNING: no Silero VAD at $SILERO_SRC — falling back to energy VAD"
  fi
  echo "Models bundled"
else
  echo "WARNING: no converted models at $MODELS_SRC — voice recognition unavailable"
fi

# attribution travels inside the distributed binary
[ -f NOTICE ] && cp NOTICE "$APP/Contents/Resources/NOTICE"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.dhikr.app</string>
  <key>CFBundleName</key><string>Dhikr</string>
  <key>CFBundleDisplayName</key><string>Dhikr</string>
  <key>CFBundleExecutable</key><string>Dhikr</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>DhikrGitCommit</key><string>$GIT_COMMIT</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Dhikr counts your recited adhkar using on-device speech recognition. Audio never leaves your Mac.</string>
</dict></plist>
PLIST
# signing priority: explicit SIGN_IDENTITY (distribution) > dev cert > ad-hoc.
# distribution builds also pass HARDENED_RUNTIME=1 + entitlements.
SIGN_FLAGS=""
if [ "${HARDENED_RUNTIME:-}" = "1" ]; then
    SIGN_FLAGS="--options runtime --entitlements scripts/entitlements.plist --timestamp"
fi
if [ -n "${SIGN_IDENTITY:-}" ]; then
    codesign --force --sign "$SIGN_IDENTITY" $SIGN_FLAGS "$APP"
elif security find-certificate -c "Dhikr Development" >/dev/null 2>&1; then
    codesign --force --sign "Dhikr Development" $SIGN_FLAGS "$APP"
else
    codesign --force --sign - "$APP"
fi
echo "Built $APP $VERSION"
# -n forces a fresh process: plain `open` no-ops into an already running (stale)
# instance. The new instance retires the old one (terminateSiblingInstances).
if [ "${1:-}" = "run" ]; then open -n "$APP"; fi
