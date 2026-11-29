# Releasing Dhikr

## Distribution model: unsigned + self-updating

Dhikr is distributed **without** an Apple Developer ID (the $99/year program is
out of scope for now). This shapes everything below:

- **First install**: users download the DMG and must right-click → **Open** once
  to get past Gatekeeper. This is documented in the release notes.
- **Every update after that is seamless**: the app embeds
  [Sparkle](https://sparkle-project.org), which updates it **in place**. Because
  the replacement is written by the already-running app (not downloaded by a
  browser), no new quarantine attribute is applied — users never see the
  Gatekeeper dance again, and never manually download a DMG after the first install.
- **Mic permission survives updates**: releases are signed with the stable
  self-signed `Dhikr Development` certificate (valid 2026–2036). macOS TCC keys
  permission to the certificate identity, not the binary hash — so unlike ad-hoc
  signing, the mic grant persists across versions.

If you ever join the Developer Program, the same pipeline upgrades itself: put
the notarization secrets in place and CI notarizes + staples automatically.
Nothing else changes — Sparkle works the same either way.

## What's already set up (one-time, done 2026-11-29)

GitHub secrets on `zubayrali/dhikr` — NOTE: unused by the current local-release
flow; retained in case CI-side signing is ever revisited (e.g. with notarization):

| secret | what |
|---|---|
| `SIGNING_CERT_P12_BASE64` | the `Dhikr Development` identity as a clean single-identity .p12 |
| `SIGNING_CERT_PASSWORD` | password for that p12 |
| `SIGN_IDENTITY` | `Dhikr Development` |
| `KEYCHAIN_PASSWORD` | throwaway CI keychain password |
| `SPARKLE_EDDSA_PRIVATE_KEY` | ed25519 update-signing key |

Local backups in `~/keys/` (mode 600 — do not lose, do not commit):
`dhikr-release-signing.p12` and `dhikr-sparkle-ed25519`. If the ed25519 key is
ever lost, no existing install can verify new updates — you would have to ship a
new key in a manually-installed release, so back it up somewhere safe **now**.

## Cutting a release

```bash
# 1. land everything on main, decide the version number
# 2. build + sign + package + sparkle-sign locally:
VERSION=0.2.1 ./scripts/release.sh
# 3. publish (tags, waits for the CI test gate, uploads, pushes the feed):
./scripts/publish.sh 0.2.1
```

Why local artifacts rather than CI builds: voice recognition needs ~131MB of
CoreML models that are not in git and cannot be publicly hosted as standalone
weights (NOTICE). Just as important, the accuracy scoreboard — the product's
compass — only runs locally against the private eval-set recordings, so the
binary that ships should be the binary that was actually validated. CI is the
verification gate (`publish.sh` waits for it before uploading anything); the
release artifact is local. `publish.sh` refuses to publish a gutted build: it
verifies the zip is universal, deep-signed, and contains the ASR models.

Versioning is automatic: `CFBundleShortVersionString` comes from the tag,
`CFBundleVersion` is the git commit count (monotonic — this is what Sparkle
actually compares). Never hand-edit either.

## The update feed

`appcast.xml` lives at the repo root and is served to clients from
`https://raw.githubusercontent.com/zubayrali/dhikr/main/appcast.xml` (baked into
`SUFeedURL` in Info.plist). It is append-mostly — CI inserts one `<item>` per
release. `scripts/update-appcast.py` is the only thing that should edit it;
it validates the XML before writing (a malformed feed silently kills update
checks for every user).

## What release.sh does locally

Builds universal (per-arch + lipo — never multi-arch swift build, see
build.sh comments), signs inside-out with hardened runtime, packages DMG +
update zip, signs the zip with the Sparkle ed25519 key, inserts the release
into appcast.xml. If Apple notarization creds are ever present in the env
(NOTARY_KEY/NOTARY_KEY_ID/NOTARY_ISSUER_ID) it notarizes + staples first.

Requires the Sparkle tools (`sign_update`) — extract `Sparkle-2.x.x.tar.xz` into
`~/.cache/dhikr-sparkle/` (already done; `SPARKLE_SIGN_UPDATE` overrides the path)
and the ed25519 key at `~/keys/dhikr-sparkle-ed25519` (`SPARKLE_KEY_FILE` overrides).

## First-install instructions for users (paste into release notes)

1. Download `Dhikr-x.y.z.dmg`, open it, drag **Dhikr** to Applications
2. Right-click Dhikr in Applications → **Open** → **Open** in the dialog
   (one-time — needed because the app is not notarized by Apple)
3. Grant microphone permission when prompted (one-time — survives all updates)
4. After that, updates install themselves: right-click the menu bar icon →
   **Check for Updates…**, or wait for the automatic daily check

## Upgrading to notarized distribution later

1. Join the Apple Developer Program, create a Developer ID Application cert +
   App Store Connect API key (the notarization one).
2. Replace the secrets: `SIGNING_CERT_P12_BASE64`/`SIGNING_CERT_PASSWORD` with
   the Developer ID p12, `SIGN_IDENTITY` with `Developer ID Application: …`,
   and add `NOTARY_KEY_P8_BASE64`, `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID`.
3. Tag the next release — CI detects the notary secrets and notarizes + staples.
   Users keep updating through Sparkle; nothing else changes. Note: switching
   signing identities re-prompts mic permission once per user (TCC identity change).
