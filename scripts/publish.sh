#!/bin/bash
# Publish a locally-built release: tag -> wait for CI green -> GitHub Release
# with the LOCAL artifacts -> push the appcast update.
#
# Why local artifacts and not CI builds: the app's voice recognition needs
# ~131MB of CoreML models that are not in git and must never be publicly
# redistributed as standalone weights (NOTICE). Just as important: the accuracy
# scoreboard — the product's compass — only runs locally against the private
# eval-set recordings, so the binary that ships should be the binary that was
# actually validated. CI is the verification gate; the release artifact is local.
#
# Usage:  ./scripts/publish.sh 0.2.0
# Prereq: VERSION=x.y.z ./scripts/release.sh completed successfully
set -e
cd "$(dirname "$0")/.."

VERSION="${1:?usage: ./scripts/publish.sh X.Y.Z}"
TAG="v$VERSION"
DMG="dist/Dhikr-$VERSION.dmg"
ZIP="dist/Dhikr-$VERSION.zip"

for f in "$DMG" "$ZIP"; do
    [ -f "$f" ] || { echo "ERROR: $f missing — run VERSION=$VERSION ./scripts/release.sh first"; exit 1; }
done
grep -q "<title>$VERSION</title>" appcast.xml || {
    echo "ERROR: appcast.xml has no item for $VERSION — did release.sh complete?"
    exit 1
}

# the artifacts must not be stale: the zipped app must be universal and validly signed
echo "== verifying artifacts =="
TMPVERIFY=$(mktemp -d)
trap 'rm -rf "$TMPVERIFY"' EXIT
ditto -x -k "$ZIP" "$TMPVERIFY"
[ -d "$TMPVERIFY/Dhikr.app" ] || { echo "ERROR: zip does not contain Dhikr.app at its root"; exit 1; }
file "$TMPVERIFY/Dhikr.app/Contents/MacOS/Dhikr" | grep -q "universal binary with 2 architectures" || {
    echo "ERROR: zipped binary is not universal arm64+x86_64"
    exit 1
}
codesign --verify --deep --strict "$TMPVERIFY/Dhikr.app" || {
    echo "ERROR: zipped app fails deep signature verification"
    exit 1
}
[ -d "$TMPVERIFY/Dhikr.app/Contents/Resources/Models/Encoder.mlmodelc" ] || {
    echo "ERROR: zipped app is missing the ASR models — refusing to publish a gutted build"
    exit 1
}
echo "artifacts OK (universal, signed, models present)"

# the artifacts must match committed source. Fatal: modified tracked files, or
# untracked files that are build inputs (a binary compiled from source the tag
# does not contain would be unreviewable). Untracked docs/specs are fine.
if [ -n "$(git status --porcelain --untracked-files=no -- . ':!appcast.xml')" ]; then
    echo "ERROR: modified tracked files beyond appcast.xml — commit first, so the tag matches reality"
    git status --short --untracked-files=no -- . ':!appcast.xml'
    exit 1
fi
UNTRACKED_INPUTS="$(git ls-files --others --exclude-standard -- Sources Tests scripts Package.swift build.sh)"
if [ -n "$UNTRACKED_INPUTS" ]; then
    echo "ERROR: untracked build inputs — the binary may contain source the tag would not:"
    echo "$UNTRACKED_INPUTS"
    exit 1
fi

if git rev-parse "$TAG" >/dev/null 2>&1; then
    echo "ERROR: tag $TAG already exists. If re-releasing the same version, delete it first:"
    echo "  git tag -d $TAG && git push origin :refs/tags/$TAG && gh release delete $TAG --yes"
    exit 1
fi

echo "== tagging $TAG at $(git rev-parse --short HEAD) =="
git tag "$TAG"
git push origin "$TAG"

echo "== waiting for CI test gate =="
# the tag push triggers the workflow; give GitHub a moment to register the run
sleep 15
RUN=""
for i in 1 2 3 4 5 6; do
    RUN="$(gh run list --branch "$TAG" --limit 1 --json databaseId -q '.[0].databaseId' 2>/dev/null)"
    [ -n "$RUN" ] && break
    sleep 5
done
if [ -n "$RUN" ]; then
    if gh run watch "$RUN" --exit-status --interval 30 >/dev/null 2>&1; then
        echo "CI gate: PASS"
    else
        echo "ERROR: CI failed for $TAG — NOT publishing. Fix, then re-run:"
        echo "  git tag -d $TAG && git push origin :refs/tags/$TAG"
        echo "  ./scripts/publish.sh $VERSION"
        exit 1
    fi
else
    echo "WARNING: could not find the CI run for $TAG — publishing without the gate."
    echo "         (check https://github.com/zubayrali/dhikr/actions manually)"
fi

echo "== publishing GitHub release =="
# notes = install instructions (the unsigned first-install dance is essential
# information) + the auto-generated changelog underneath
gh release create "$TAG" "$DMG" "$ZIP" \
    --title "Dhikr $VERSION" \
    --generate-notes
INTRO="$(cat <<'NOTES'
### Install (macOS 14+, Apple Silicon & Intel)

1. Download `Dhikr-VERSION.dmg`, open it, drag **Dhikr** to Applications
2. **First launch only**: right-click Dhikr in Applications → **Open** → **Open**
   (the app is not notarized by Apple — this one-time step bypasses the block)
3. Grant microphone permission when prompted — it survives all future updates

**After that you never repeat any of this**: right-click the menu bar icon →
**Check for Updates…** or just wait — updates download and install in place,
with no Gatekeeper prompts and no re-asking for the microphone.

---
NOTES
)"
INTRO="${INTRO//VERSION/$VERSION}"
BODY="$(gh release view "$TAG" --json body -q .body)"
gh release edit "$TAG" --notes "$INTRO
$BODY"

echo "== publishing update feed =="
git add appcast.xml
git commit -m "appcast: $TAG"
git push origin main

echo "PUBLISHED: $TAG"
echo "  release: https://github.com/zubayrali/dhikr/releases/tag/$TAG"
echo "  feed live: clients will see the update within a day (or on Check for Updates)"
