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
# dev builds never masquerade as a release: derive the display version from git
if [ -z "${VERSION:-}" ]; then
  VERSION="$(git describe --tags --always --dirty 2>/dev/null | sed -e 's/^v//' -e 's/-/+/g')"
  VERSION="${VERSION:-0.0.0+dev}"
fi
# Sparkle compares CFBundleVersion to decide "newer" — it must be a monotonic
# integer, NOT the marketing version. Commit count is deterministic per commit.
# (CI release checkouts need fetch-depth: 0 or this collapses to 1.)
BUILD_NUMBER=${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}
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
# Per-arch builds + lipo, NEVER multi-arch in one invocation: `swift build
# --arch arm64 --arch x86_64` silently switches to the xcodebuild backend,
# which in older toolchains mis-forwards -Xlinker flags as bare clang inputs
# (CI failure 2026-11-29: "clang: error: unknown argument: -platform_version")
# — and Apple engineers consider that backend unsupported anyway. Single-arch
# builds use the reliable llbuild backend where -Xlinker maps to clang's own
# correct forwarding. Each arch lands in .build/release/dhikr, so copy aside
# before the next build clobbers it.
# Full log retained: tail -1 here once swallowed the actual compile error in CI,
# leaving only swiftpm's useless "Build failed" summary line.
BUILD_LOG=.build/build.log
: > "$BUILD_LOG"
build_arch() {
  local arch="$1"
  echo "== swift build -c release --arch $arch =="
  if ! swift build -c release --arch "$arch" \
    -Xlinker -platform_version -Xlinker macos -Xlinker "$MIN_MACOS" -Xlinker "$SDK_VER" \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    >> "$BUILD_LOG" 2>&1; then
    echo "ERROR: swift build ($arch) failed — errors from the log:"
    grep -n -A2 "error:" "$BUILD_LOG" | head -40
    echo "(full log: $BUILD_LOG)"
    exit 1
  fi
  cp .build/release/dhikr ".build/dhikr-$arch"
}
build_arch arm64
build_arch x86_64
lipo -create -output .build/universal/dhikr .build/dhikr-arm64 .build/dhikr-x86_64
echo "universal binary: $(lipo -archs .build/universal/dhikr)"

cp .build/universal/dhikr "$APP/Contents/MacOS/Dhikr"

# Sparkle.framework: the in-place self-updater. Critical for unsigned distribution —
# manual DMG re-downloads repeat the Gatekeeper right-click dance every update and
# re-prompt mic permission; in-place updates inherit neither. Resolved by SwiftPM
# as a binaryTarget artifact; copied into the bundle and re-signed inside-out below.
SPARKLE_FW="$(find .build/artifacts -name Sparkle.framework -maxdepth 5 -type d 2>/dev/null | head -1)"
if [ -n "$SPARKLE_FW" ]; then
  mkdir -p "$APP/Contents/Frameworks"
  cp -R "$SPARKLE_FW" "$APP/Contents/Frameworks/"
  echo "Sparkle.framework embedded"
else
  echo "ERROR: Sparkle.framework not found in .build/artifacts — run swift package resolve"
  exit 1
fi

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
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>SUFeedURL</key><string>https://raw.githubusercontent.com/zubayrali/dhikr/main/appcast.xml</string>
  <key>SUPublicEDKey</key><string>6lsZP6+mzyfkgZA5HUvrk2IkK5K7HKIP2mlv8wpJf2k=</string>
  <key>SUEnableAutomaticChecks</key><true/>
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
NESTED_FLAGS=""
if [ "${HARDENED_RUNTIME:-}" = "1" ]; then
    SIGN_FLAGS="--options runtime --entitlements scripts/entitlements.plist --timestamp"
    NESTED_FLAGS="--options runtime --timestamp"
fi
if [ -n "${SIGN_IDENTITY:-}" ]; then
    IDENTITY="$SIGN_IDENTITY"
elif security find-certificate -c "Dhikr Development" >/dev/null 2>&1; then
    IDENTITY="Dhikr Development"
else
    IDENTITY="-"
fi
# inside-out: nested code must be signed (with the SAME identity, so the TCC/chain
# story stays uniform and future notarization just works) before the enclosing bundle.
# Entitlements apply to the main app only — the update helpers need none.
FW="$APP/Contents/Frameworks/Sparkle.framework"
if [ -d "$FW" ]; then
    for xpc in "$FW/Versions/B/XPCServices"/*.xpc; do
        [ -e "$xpc" ] && codesign --force --sign "$IDENTITY" $NESTED_FLAGS "$xpc"
    done
    [ -d "$FW/Versions/B/Updater.app" ] &&         codesign --force --sign "$IDENTITY" $NESTED_FLAGS "$FW/Versions/B/Updater.app"
    [ -f "$FW/Versions/B/Autoupdate" ] &&         codesign --force --sign "$IDENTITY" $NESTED_FLAGS "$FW/Versions/B/Autoupdate"
    codesign --force --sign "$IDENTITY" $NESTED_FLAGS "$FW"
fi
codesign --force --sign "$IDENTITY" $SIGN_FLAGS "$APP"
echo "Built $APP $VERSION"
# -n forces a fresh process: plain `open` no-ops into an already running (stale)
# instance. The new instance retires the old one (terminateSiblingInstances).
if [ "${1:-}" = "run" ]; then open -n "$APP"; fi
