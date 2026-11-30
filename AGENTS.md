# Dhikr — voice-first tasbih counter (macOS menu bar; iOS-ready shared core)

## Project status (MVP in progress)

**Product**: session-based dhikr counter. User starts a session, recites a known dhikr,
the app counts repetitions on-device. Guided tasbih sets (33/33/34), tap fallback,
resume unfinished sessions, streaks, daily reminders. Zero analytics — privacy is a
core differentiator, auditable in the binary.

## Architecture

Single SwiftPM package (no Xcode project yet), declared for `.macOS(.v14)` and
`.iOS(.v17)`. Layers, from most to least portable:
- `Sources/DhikrCore` — pure Foundation logic, fully tested: normalization, positional
  fuzzy matcher, session state machines, VAD segmenter, frame chunker, AGC, free-form
  detection + open-set mining, JSON store, history analytics. NO AVFoundation/CoreAudio/
  CoreML/AppKit imports — keep it that way; it is the code every future platform shares.
- `Sources/DhikrAppleML` — CoreML backends shared by all Apple platforms:
  `NawahCoreMLTranscriber` (SegmentTranscriber) and `SileroVAD` (VADScoring). Imports
  only CoreML + Foundation + DhikrCore. `bundled()` resolves `Bundle.main` Resources/Models,
  i.e. the host app's bundle.
- `Sources/DhikrAudioMac` — macOS-only mic layer: `AudioCapture` (AVCaptureSession,
  16kHz mono float32) and `AudioDeviceManager` (CoreAudio device/route listeners).
  iOS needs its own AVAudioSession adapter instead; do not try to make this one
  cross-platform (CoreAudio AudioObject APIs do not exist on iOS).
- `Sources/DhikrApp` — macOS shell: menu bar (LSUIElement), NSPopover/NSWindow UI,
  NawahRecognizer orchestrator, feedback (haptics/sounds), reminders
  (UNUserNotificationCenter). Depends on all three libraries.
- `Tests/DhikrCoreTests` (202) + `Tests/DhikrAudioMacTests` (4, live-hardware smoke
  tests) — all passing; run `swift test`.

The eval harness (`eval/harness/build.sh`) compiles `DhikrCore` + `DhikrAppleML`
sources as one module by path, stripping `import DhikrCore`; if you add a target the
harness needs, add its glob there.

Recognition pipeline: mic → 512-sample frames → AutomaticGainControl → Silero VAD
score → SpeechSegmenter (3-frame start, 800ms hangover, 300ms pre-roll, 250ms min,
14s cap chosen to fit Nawah's ~15s preprocessor window) → SegmentTranscriber →
transcript events → matcher counts repetitions. Raw (pre-AGC) audio is what
session recordings store so replay executes the same full pipeline.

## Key decisions (do not regress without user sign-off)

- **Apple Speech rejected**: no on-device Arabic on macOS (verified — "No Assistant
  asset for language ar-SA"). Cloud speech violates the privacy non-negotiable.
- **Nawah-60M transducer → CoreML** is the recognition backend. Conversion in
  `eval/nawah-coreml/` (scripts + build/). Model: parakeet-TDT architecture,
  beats Whisper-large on Arabic at 1/25th size. Author permission to bundle in
  Dhikr was explicitly granted November 2026; see `NOTICE` and do not redistribute
  weights separately.
- **Rust core + UniFFI was the original multiplatform plan** (user-approved early),
  but user pivoted to Swift-native MVP-first ("prove the concept for myself first").
  If the PoC succeeds, the multiplatform question reopens — DhikrCore is written
  to be portable pure-Swift logic in the meantime.
- **Module split for portability (user-approved 2026-11-28)**: audio moved out of
  DhikrCore into `DhikrAudioMac`; the CoreML backends moved out of DhikrApp into
  `DhikrAppleML`; `.iOS(.v17)` added to the package. Pure file moves + `public` on the
  ML types' API — no logic changed. See "Platform porting" below.
- Matcher design: sequential positional scanning, fixed-start Sellers alignment,
  length-aware thresholds. Sabbih's normalization table exactly. Salawat variants
  canonicalize to one dhikr id.
- Tap mode is mandatory table stakes, same event pipeline as voice.

## Distribution & updates (hard-won, do not regress)

Dhikr is distributed UNSIGNED (no Apple Developer ID — cost out of scope). The
model that makes this livable, designed 2026-11-29:

- **Sparkle 2.x self-update is the distribution backbone.** First install is the
  only manual step (right-click > Open past Gatekeeper); every later update is
  in-place, so no new quarantine attribute ever applies and users never repeat
  the dance. Sparkle is a SwiftPM binary dependency of the macOS-only DhikrApp
  target; build.sh copies the xcframework artifact into Contents/Frameworks,
  adds the `@executable_path/../Frameworks` rpath at link time, and signs
  inside-out (XPC services -> Updater.app -> Autoupdate -> framework -> app).
- **EdDSA update key is the crown jewel**: `~/keys/dhikr-sparkle-ed25519`
  (backup!) + GH secret `SPARKLE_EDDSA_PRIVATE_KEY`; public key is hardcoded in
  build.sh's Info.plist template (SUPublicEDKey). Losing the private key strands
  every install — no update can ever be verified again. Keys were generated with
  `generate_keys --account dhikr` (also in the login keychain).
- **Versioning**: CFBundleVersion = `git rev-list --count HEAD` (monotonic — the
  ONLY thing Sparkle compares); short version = tag. Dev builds derive display
  version from `git describe`, never a bare release-looking number. CI release
  checkouts need `fetch-depth: 0` or the count collapses to 1.
- **Releases are built locally, never in CI** (`VERSION=x.y.z ./scripts/release.sh
  && ./scripts/publish.sh x.y.z`): the ASR models are not in git and may not be
  publicly hosted as standalone weights (NOTICE), and the accuracy scoreboard —
  the product's compass — only runs locally against the private eval-set. The
  shipped binary must be the validated binary. CI is the test gate publish.sh
  waits for. Multi-arch `swift build` is FORBIDDEN in build.sh — the xcodebuild
  backend mis-forwards -Xlinker in older toolchains; per-arch + lipo instead.
- **The update feed is `appcast.xml` at the repo root**, served via
  raw.githubusercontent.com (SUFeedURL). Only `scripts/update-appcast.py` may
  edit it — it inserts/replaces one item per release and validates the XML
  before writing (a malformed feed silently kills updates for everyone).
  publish.sh commits it AFTER the release assets exist (else clients hit 404s).
- **Signing identity**: releases use the same self-signed `Dhikr Development`
  cert as local dev builds (valid 2026-2036, exported as a clean single-identity
  p12 in `~/keys/dhikr-release-signing.p12` + GH secrets). TCC keys mic
  permission to the cert leaf — the grant survives updates. Never ship ad-hoc.
- **Self-signed + hardened runtime + embedded frameworks is DEAD ON LAUNCH
  without `com.apple.security.cs.disable-library-validation`** (verified
  2026-11-29 on macOS 27): dyld aborts "mapping process and mapped file
  (non-platform) have different Team IDs" because library validation cannot
  match a team-less host with team-less frameworks. The entitlement is in
  scripts/entitlements.plist — never remove it while the app is self-signed.
  Smoke-test any signing change by LAUNCHING the release-configured binary,
  not a re-signed copy: v0.2.0 shipped this crash because every pre-release
  launch test used non-hardened re-signed copies.
- **Upgrade path to notarization**: drop the four NOTARY_* secrets in and the
  same pipeline notarizes + staples automatically (release.sh detects them).
  Switching SIGN_IDENTITY to a Developer ID cert re-prompts mic once per user.

## Build & verify

```bash
swift test          # all tests must pass
./build.sh          # produces Dhikr.app (universal arm64+x86_64, LSUIElement), signed with the
                    # stable self-signed "Dhikr Development" identity
./build.sh run      # build + launch in menu bar

# iOS portability guard: the shared libraries must keep compiling for iOS.
xcodebuild build -scheme DhikrCore    -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
xcodebuild build -scheme DhikrAppleML -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
# Run the 202 core tests on iOS (any installed iPhone simulator name works):
xcodebuild test  -scheme DhikrCore -destination 'platform=iOS Simulator,name=iPhone 18 Pro' CODE_SIGNING_ALLOWED=NO
```

Do NOT build or test the whole-package scheme (`Dhikr-Package`) for iOS, not even with
`-only-testing`: it still builds `DhikrAudioMac` and the macOS shell (verified: CoreAudio
"cannot find AudioObjectPropertyAddress" errors). The committed shared scheme
`.swiftpm/xcode/xcshareddata/xcschemes/DhikrCore.xcscheme` exists solely to give
`DhikrCore` a test action (Xcode's auto-generated library scheme has none). SwiftPM's
`swift test` ignores it.

## Platform porting (research + spike, 2026-11-28)

Approach: "shared core, native shells" (ports and adapters). Shared Swift logic in one
monorepo; each platform gets its own thin shell + audio adapter.

Measured (spike, 2026-11-28): `DhikrCore` and `DhikrAppleML` compile for iOS device and
iOS Simulator with zero errors and zero code changes beyond the module split. All 202
`DhikrCoreTests` PASS on the iPhone 18 Pro simulator (iOS 27.2), 0 failures — the
shared core behaves identically on iOS. Not yet measured on device: memory with the
~121MB fp16 Nawah encoder, ANE latency, background-recording behaviour (no iOS app
shell exists yet; `DhikrAppleML` has compiled for iOS but not run there).

What an iOS app needs (not built yet):
- A thin Xcode project (or XcodeGen/Tuist) under e.g. `Apps/iOS/` depending on the
  local package products `DhikrCore` + `DhikrAppleML`. SwiftPM alone cannot produce
  an iOS .app. Bundle the same `.mlmodelc` files into the app's `Resources/Models`.
- `DhikrAudioIOS`: AVAudioSession (record category, route-change notifications)
  feeding the same 16kHz mono float32 frames. iOS owns Bluetooth routing, so the
  macOS device-listener/throttle machinery does not port and should not be copied.
- `UIBackgroundModes: audio` if sessions continue with the screen locked (App Review
  scrutiny; orange mic indicator). Natural iOS surfaces: Live Activity for the count,
  App Intents (Action button / Siri "start dhikr"), widgets for streaks.
- A paid Apple Developer account for device/App Store signing; the self-signed
  "Dhikr Development" cert pattern is macOS-only.

Beyond Apple (decision deferred until needed): browsers have no CoreML — a web app or
extension would run the original ONNX models (`eval/nawah-coreml/models/onnx-repo`,
Silero ONNX) via ONNX Runtime Web, capture audio via an AudioWorklet (Chrome MV3:
offscreen document or side panel, not the service worker), and either compile
DhikrCore to Wasm (spike that first) or reimplement it in TypeScript against shared
corpus fixtures. LICENSING GATE: a web build makes the Nawah weights downloadable;
confirm the author's permission covers that before any web/extension work (NOTICE:
do not redistribute weights separately). Android: Swift Android SDK / Skip, or a
rewrite — the Rust+UniFFI question reopens here.

## Hard-won: SwiftPM linked SDK trap (do not regress)

SwiftPM can link a `.macOS(.v14)` executable as `minos 14.0 / sdk 14.0` even when
the active toolchain is Xcode 26/27 — verified with `otool -l` and `vtool
-show-build` on both universal slices. That Mach-O SDK version opts the process
into legacy macOS behavior and blocks native macOS 26 window/popover rendering.
`build.sh` therefore passes an explicit linker `-platform_version`, canonicalizes
mismatches with `vtool` before codesigning, and hard-fails if any slice is below
`sdk 26.0` or differs from `minos 14.0`. Do not remove that guard; a green build
must show `minos 14.0` and the active SDK on both `arm64` and `x86_64`.

## Signing & TCC (hard-won, do not regress)

NEVER ship ad-hoc signed builds. Ad-hoc signatures produce a cdhash-based
designated requirement that changes on EVERY rebuild — macOS TCC treats each
build as a new app and re-prompts for mic permission. scripts/ensure-signing-cert.sh
(hooked into build.sh, idempotent) creates a self-signed "Dhikr Development"
codesigning cert in the login keychain; the cert-leaf requirement is stable across
rebuilds so mic permission is granted ONCE and persists. VoiceInk documents the
same ("ad-hoc builds may require macOS permissions again after rebuilding").
Detection quirk: `security find-identity -v -p codesigning` REJECTS untrusted
self-signed certs even though they sign fine — test usability with an actual
codesign sign-test, never with find-identity. `find-certificate -c` is equally
insufficient: it matches certs with no private key too — only the sign-test is honest. Cert dedupe: deletion by name fails
when ambiguous — delete by SHA-1 hash (-Z).

## Hard-won: audio capture (do not regress)

AudioCapture uses AVCaptureSession, NOT AVAudioEngine — learned from reference
apps (VoiceInk uses raw CoreAudio units; ambient-voice documents installTap
never fires callbacks on Bluetooth devices). AVAudioEngine config-change resets
throw uncatchable NSExceptions, and restarting capture on Bluetooth renegotiates
HFP which itself fires config changes → restart loop = media-key chaos + dead
audio. Device switching uses the CoreAudio kAudioHardwarePropertyDefaultInputDevice
listener (the honest signal), rebuilds throttled (min interval ~3s, rescheduling rather than dropping), settle-debounced 2s.
Note: HFP profile activation when a BT mic starts capture inherently causes one
media pause/duck — that's physics, unavoidable; a LOOP of it is the bug.

## Accuracy workflow (the harness is the product's compass)

Real-recording scoreboard (2026-11-28, spec
`docs/superpowers/specs/2026-11-28-acoustic-verification-design.md`):
`eval/harness/real-scoreboard.py [--bin <pipeline_eval>]` replays every recording in
`~/Library/Application Support/Dhikr/eval-set/` against `ground-truth.json` there and
reports blocks vs expected, spurious reps and counts in range. Each recording is replayed
as recorded plus `--seeds` (default 4) copies with ±1 LSB noise: measured 2026-11-28,
noise that inaudible (~-90 dB) flips counts on most real recordings (e.g. spurious reps
15–29 across seeds), so a single replay is one sample of a spread. Judge changes by
whole ranges, never by one replay. Recordings are float32 WAV since 2026-11-28 (int16
rounding alone changed live-vs-replay outcomes); pipeline_eval reads both formats.
BT earbuds deliver ~1s of exact zeros at capture start (HFP switch); the panel shows
"Starting mic…" until the first non-silent buffer (`audio` event). Personal audio and truth
stay OUTSIDE git. Copy recordings worth keeping into eval-set: `recordings/` is pruned
to the newest 10 on every session. Recordings carry provenance: a `build` event (git
commit, `-dirty` if uncommitted; stamped into Info.plist by build.sh) and
`segment … range=START-END` WAV sample ranges. Never align by event `t`: it lags the
audio by up to ~3s because forced caps split at an earlier quiet frame. Recordings made
before 2026-11-28 have neither. `./build.sh run` uses `open -n`: plain `open` no-ops
into a running stale instance (the live app once ran a build 4 commits old).

eval/harness/build.sh builds pipeline_eval (core+transcriber as one module);
eval/harness/run-corpus.sh validates the synthetic corpus plus the -54dB quiet regression — must stay 8/8.
(The script pins `LC_ALL=en_US.UTF-8`: Arabic label-length gates use bash `${#var}`,
which counts UTF-8 bytes under a C/unset locale — a background shell once produced a
false `runon-clean-x10` FAIL at "len=66" for a correct 36-char label.)

## Surgical acoustic tie-breakers (live in production, 2026-11-29 — do not regress)

`NawahAcousticScorer` (`DhikrAppleML`, bundled via `Decoder_fp32.mlmodelc` + `nawah_joiner.bin` +
`tokenizer_bpe1024.json`, ~9.5 MB) is wired into `FreeformDetectionPipeline.ingestFinalAssisted`
and `SessionController` as **three narrow A-vs-B tie-breakers** (`PIPELINE_ACOUSTIC_ASSIST=0`
disables):
1. **Absorption bypass**: active extension vs. bare-prefix match (bare wins by `>= +4.0` nats).
2. **Low-coverage prefix recovery**: short prefix at `< 0.75` coverage vs. its `prefixRelations`
   extensions (`>= +6.0` nats and `>= +3.0` over runner-up).
3. **Super-phrase & pre-birth discovery guard**: speculative super-phrase vs. overlapped fuzzy
   library prefix (`>= +5.0` nats); brand-new discovery vs. top-4 confusable library/custom
   adhkar (`>= +3.0` same-scale / `>= +6.0` shorter prefix).

**Hard-won trap (do not regress):** NEVER gate acceptance against the blank-only null
`log P("" | X)`. TDT `duration=4` blank hops make `P("" | X)` artificially cheap on long/fast
blurred speech (`01-43 seg4` arshi ×3 scored `-73.9` vs. null `-35.6`), collapsing the
17-recording scoreboard from `6.3/18` to `2.3/18`. Acoustic likelihoods are reliable only for
**relative A-vs-B hypothesis competition** with dynamic `maxRepetitions` scaled from greedy
token mass (never a hardcoded `5` cap). Clean known recitation fires 0 scorer calls.

Measured validation (2026-11-29):
- `swift test`: 234/234 `DhikrCoreTests` + 4/4 `DhikrAudioMacTests` passing.
- `run-corpus.sh` with `PIPELINE_ACOUSTIC_ASSIST=1`: 33/33 open-set + 33/33 closed-set.
- `real-scoreboard.py --seeds 2` (17 recordings × 3 runs): blocks `36.0 → 32.7` (vs 27 expected),
  spurious reps `33.3 → 19.7`, counts in range `6.3 → 8.0 / 18` with zero regressions.
- `./build.sh`: universal `arm64+x86_64`, `minos 14.0 / sdk 27.2`, `"Dhikr Development"` signed.
- iOS portability (`DhikrCore` + `DhikrAppleML` for `generic/platform=iOS`): PASS.
Real accuracy work: replay session recordings
(~/Library/Application Support/Dhikr/recordings/*.wav) through
./.build/evalharness/pipeline_eval <wav> <dhikrId> and compare COUNT vs actual.

Measured truths from the user's real istighfar-100 session:
- energy VAD noise-floor adaptation is a TRAP: during continuous speech the
  estimate chases speech upward until the floor exceeds the user's voice
- silence ~0.0002 RMS, mumbled speech ~0.005+ — fixed floor 0.002, tight 3x ramp
- hangover 800 + threshold 0.3 >> sabbih defaults for fast continuous recitation
- forced cap cuts must split at quietest frame, never blindly mid-word
- count accuracy journey: 64 → 81/100 on continuous fast recitation
- remaining loss: transcription blur on mumbled speech + coverage gaps.
  Next levers: Silero VAD (neural, sabbih-proven), mid-segment partial passes.

## External knowledge

- `research/REPORT-sabbih.md` — full decode of Sabbih's pipeline (VAD constants,
  normalization table, matching algorithm, Nawah model details). The baseline we beat.
- `research/REPORT-lisanak.md` — Lisanak decode (Apple Speech + exact matching,
  milestone bugs to avoid, salawat variant list).
- `bismillah-menubar/` — MIT-licensed reference for menu bar app structure.

## Silero VAD + AGC (completed, do not regress)

Goal was accurate counting for whisper/mumble/low-volume/far-from-mic input.

**Silero CoreML contract — the modern model, not stale h/c notes:**
- CoreML inputs: `input [1,576]` f32 and `state_in [2,1,128]` f32.
- `input` is 64 samples of rolling context prepended to each 512-sample frame;
  the context tail must be threaded exactly like the recurrent state.
- outputs: `output [1,1]` speech probability and `stateN [2,1,128]`.
- reset both context and state at every session start (`VADScoring.reset()`).
- conversion cost/accuracy: ~0.08ms/frame, max probability diff ~1.5e-6 vs
  official ONNX oracle.

**Conversion path:** `eval/silero-coreml/scripts/convert_silero.py` reconstructs
the tiny PyTorch architecture from `silero_vad_16k.safetensors` because modern
coremltools no longer imports ONNX. It validates both reconstruction and CoreML
against `silero_vad.onnx` before saving. Build/rebuild with
`eval/silero-coreml/build.sh`; `build.sh` copies `SileroVAD.mlmodelc` into
`Contents/Resources/Models`. MIT attribution is in `NOTICE`.

**CoreML streaming trap (hard-won):** every Silero prediction must run inside an
explicit `autoreleasepool`. Without it, output IOSurface buffers accumulate over
~15k frames and CoreML aborts with "Failed to allocate E5 buffer object" in long
sessions. This was reproduced by replaying the 474s recording and fixed in
`SileroVAD.score`.

**AGC:** `Sources/DhikrCore/AutomaticGainControl.swift`, pure value type.
Target RMS 0.07, max gain 24dB (~15.85x), attack 50ms when attenuating, release
500ms when increasing gain, gain interpolated inside each frame, tanh soft-knee
peak limiter ceiling 0.95. It runs before VAD/ASR in live capture and replay.
If Silero is missing and EnergyVAD is the fallback, AGC is disabled: boosting a
~0.0002 RMS noise floor by up to 15.8x puts noise inside the energy trigger band.

**Validation evidence (2026-11-26):**
- `swift test`: 49/49 pass; corpus+quiet regression remains 8/8.
- Extremely quiet synthetic istighfar (-46dB, RMS ~0.00061): energy 0/10;
  Silero no-AGC 10/10; Silero+AGC 10/10.
- Even quieter (-54dB, RMS ~0.00025): energy 0/10; Silero no-AGC 9/10 and
  fragmented; Silero+AGC 10/10 with correct two-segment structure.
- Real 474s quiet/mumbled istighfar session: energy baseline produced 63
  segments with 30 empty transcripts; Silero+AGC produced 29 segments with zero
  empty transcripts (Silero without AGC also had zero empty transcripts, so
  Silero is the dominant coverage win; AGC matters most at extremely low level).
- Count-vs-target on user-controlled recordings is not ground truth: users often
  stop when the live counter reaches the target, so earlier undercounting means
  actual repetitions can exceed 100. Use transcript coverage and exact synthetic
  attenuation tests as stronger evidence.

## Live counting (completed, do not regress)

Count feedback is no longer structurally delayed until segment close. The pipeline
now supports volatile mid-segment partial transcription while preserving
SessionEngine as the only committed-count authority.

**Architecture (hard-won invariants):**
- `SpeechSegmenter` assigns stable segment ids and emits them on
  `speechStarted`, `segment`, `speechEnded`, and `segmentRebased`. Forced cap
  continuations get a fresh id via `segmentRebased`; do not treat them as normal
  speech starts/ends.
- Open segments expose `openSegmentSnapshot(trimmingTailMs:)` and
  `openSegmentVoicedFrames`. Live partials snapshot the whole open segment after
  ~1s of new voiced audio (`PartialTranscriptionScheduler`, 31 frames), skip
  segments whose safety-trimmed snapshot is under ~1s, and trim the newest 400ms
  before transcription so incomplete words at the audio tail cannot count early.
- Partial inference is droppable: it runs only when the serialized inference
  chain is idle. If busy, that pass is dropped and the scheduler waits for another
  interval of new voiced audio; partials must never queue a backlog or run
  back-to-back under load. Final segment inference remains serialized
  and authoritative. The inference chain is intentionally preserved across
  sessions so old inference cannot overlap the non-thread-safe transcriber;
  session generations only suppress stale events.
- Partial transcripts travel as `.partialTranscript(text, segmentID:)` and never
  enter `SessionEngine.ingestTranscript`. `SessionEngine.volatileMatchCount`
  performs a fresh whole-transcript scan using the same `DhikrMatcher.bestMatch`
  form-selection logic as committed ingestion.
- `LiveCountOverlay` is the pure volatile-count state machine. Closed segments
  keep their latest partial as a placeholder until that exact segment id's final
  transcript commits; open segments add their fresh partial count; taps commit
  immediately without clearing open partials. Published counts are monotonic
  within a step. Step transitions reset the overlay.
- **Forced-cap trap:** pre-cap partials scanned the whole unsplit segment, but
  the cap later partitions that audio into emitted prefix + continuation. Those
  matches cannot be conservatively attributed to the emitted prefix, so
  `rebaseSegment` discards the pre-cap partial placeholder. The monotonic display
  holds while final inference catches up; carrying it forward can double-count.
- Empty final transcripts still emit `.transcript` events. They are lifecycle
  completions, not just text — without them stale placeholders would never retire.
- Regression diagnostics: if a final commit lowers the overlay's estimated count
  relative to its pre-commit estimate, SessionController logs
  `live-count-regression` into the session recording. Do not silently step the
  published count backwards.

**Validation evidence (2026-11-26):**
- `swift test`: 70/70 pass.
- `eval/harness/run-corpus.sh`: 9/9 pass, including the deterministic latency case.
- Latency corpus: exact-boundary concatenated subhanallah x10. Count latency
  median ~0.77s, p90/max ~1.12s, 10/10 measured, `LATENCY_CHECK: PASS`.
  The gate is intentionally generous (median ≤2s, max ≤3s, at least one partial
  count update) and exists because final count accuracy alone cannot detect a
  no-live-feedback regression.
- Real 473s quiet/mumbled istighfar recording replay: final COUNT 101 both with
  partials on and `PIPELINE_PARTIALS=0`; partials produced live updates throughout
  continuous stretches without changing final accuracy.
- Harness virtual-time model: transcription duration is measured offline, then
  serialized on the audio clock (`inferenceQueueEnd`). This simulates real-time
  partial/final contention without replaying audio at 1x speed.
- `PIPELINE_PARTIALS=0` remains the ablation switch; do not remove it.

## MISSION STATE: free-form dhikr auto-detection (CORE COMPLETE, validation ongoing)

Spec: docs/superpowers/specs/2026-11-26-freeform-dhikr-detection-design.md —
the authoritative source. Implemented as specced:

- Three-stage detection core in DhikrCore: CandidateExtractor (UTF-16 zero-alloc,
  memoized substitution-tolerant bigram pruning, early-abandon proven correct),
  SuffixVerifier (kills cross-boundary theft even on clean text), FreeformDecoder
  (weighted interval scheduling, gap/switch/fragment penalties), FreeformSessionEngine
  (k=2 cold-start rhythm gate committing count=2 atomically, k=1 exception >=28 chars
  at sim>=0.88, hysteresis absorption of blurred bare-prefix reps, cumulative
  per-dhikr milestones, taps rejected pre-block).
- Library: 33 adhkar. Quranic verses DELIBERATELY EXCLUDED (21:87, Ayat al-Kursi,
  Fatiha phrases) — Quran recitation must open zero blocks; the k=2 gate plus these
  exclusions are the never-hallucinate mechanism.
- Shell: startFreeform in SessionController; panel has Start listening + free-form
  blocks UI; persistence is a tagged union (mode="freeform", optional fields —
  legacy guided saves decode unchanged).
- Harness: pipeline_eval <wav> freeform; run-corpus.sh gates 15 cases (9 guided +
  6 detection suites). make_detection_corpus.py builds straddle/compound/negative
  corpora deterministically.

Measured validation evidence (2026-11-26):
- synthetic suites all pass: straddle-x30 = 3 blocks 10/10/10 exact; wabihamdih-x10
  one block no atomic fragmentation; bukhari compound counts as a UNIT (9-10, never
  20); baqiyat 10 not 40; quran-negative and english-negative open ZERO blocks.
- blind real recordings: 84s istighfar session free-form 35 = guided 35 exact;
  118s istighfar session one block 104; salawat session correct.
- extraction performance: 2.5ms per 400-char worst-case segment in RELEASE
  (debug ~100x slower, unrepresentative) — benchmark pinned in tests. Off-main
  extraction ordering is optional polish, not a correctness prerequisite.

Validation closed (2026-11-26):
- per-phrase Nawah verification done — 2 defects found+fixed, 30 entries clean.
- REAL tajwid recitation negative: Alafasy Fatiha+21:87+Ayat al-Kursi (126s
  melodic recitation, exact phrase matches throughout) opens ZERO blocks.
  The mp3s live in eval/corpus/quran-real as a permanent gate.
- quiet compounds at -46dB: bukhari 9/10 and baqiyat 10/10, each ONE block,
  zero atomic fragmentation — hysteresis+containment hold under blur.
- battery proxy: 5min digital silence replay costs ~2 CPU-sec per 300 audio-sec
  (~0.65% of one core idle sentinel: capture+AGC+Silero, zero inference).
  Negligible; real-world confirmation = occasional Activity Monitor glance.
- off-main extraction: CLOSED BY MEASUREMENT, do not re-litigate. 2.5ms per
  worst-case 400-char segment in release — invisible at segment-close cadence.
  Reopen only if users perceive UI jank, which would be a different investigation.

Overlap hysteresis correction (user-hit 2026-11-27): "consecutive clean
bare-prefix evidence" means consecutive with no intervening full-extension rep.
A full extension rep resets the bare-prefix streak and reabsorbs uncommitted
atomic-prefix pending reps into the extension. Without this, sparse Nawah
tail-drops accumulate across full reps and bias overlapping custom phrases
toward their builtin prefix (`الحمد لله وشكر لله` vs `الحمد لله`). Regression
tests pin the interleaved bare/full ordering and that exact saved custom phrase.

Auto-end preference (user-shaped, in Settings): free-form sessions may end after
N minutes without DETECTED DHIKR — not silence, since real environments never go
quiet. Clock refreshes on any decode interval; the 14s segment cap structurally
prevents starvation during continuous recitation.

## MISSION STATE: open-set repetition mining (COMPLETE)

Spec: docs/superpowers/specs/2026-11-27-open-set-repetition-mining-design.md.
All five implementation phases are complete. The pure core is
`FreeformDetectionPipeline` + `RollingTranscriptBuffer` + `RepetitionMiner`
in DhikrCore, and `eval/harness/pipeline_eval.swift` now exercises that production pipeline rather than a duplicated eval scaffold.
`PIPELINE_OPENSET=0` remains the closed-set ablation switch.

Phase 4 integration facts (do not regress):
- `Dhikr.origin`, `FreeformBlock.discoveredArabic`, and
  `DayLog.discoveredLabels` are optional backward-compatible persistence
  fields; legacy JSON must decode unchanged.
- `SessionController` uses the same production `FreeformDetectionPipeline` as
  the harness. Its forced-cap continuity bit is derived only from
  `segmentRebased` segment IDs, never elapsed time.
- Saving an active discovery writes a custom dhikr with `origin: .discovered`,
  promotes the ephemeral needle/blocks in-session, migrates the free-form
  logging watermark, and republishes/persists. Restored unfinished sessions
  rehydrate ephemeral needles from `discoveredArabic`.
- History resolves live library entries before `discoveredLabels`; unsaved
  ephemeral rows route back into the prefilled save editor.

Hard-won Phase 3 correctness rules (do not regress):
- Forced-cap transcript stitching is EXPLICIT, not time-inferred.
  `FreeformDetectionPipeline.ingestFinal(..., continuesPreviousSegment:)`
  stitches only when the current VAD segment was created by `segmentRebased`;
  independent segments reset the carryover window. Time inference cannot
  distinguish 12s forced caps from 8–14s pauses in real speech. The harness
  derives this bit from segmenter output ordering, and SessionController does
  the same. Never stitch across ordinary speechEnded gaps:
  measured replay fabricated cross-pause repetitions before this rule.
- Stitching carries at most 120 compact chars and deduplicates intervals that
  overlap an already-ingested match by >=50%, regardless of dhikr id. Boundary
  rotations of the active discovered needle must not rediscover or double-count.
- Anti-harmonic suppression also applies when the atomic unit is BELOW
  `minCompactLength`. A real mumbled istighfar recording otherwise promoted
  `استغفر استغفر` merely because `استغفر` was too short to be a candidate.
  Validate the medoid label as well as the raw template; blurred templates can
  evade exact template-level checks. If the winning medoid is invalid, fall
  through to the next-ranked candidate instead of caching failure forever.
- Long-wird mining update (2026-11-29): `maxWordsPerTemplate` is 22 so
  15–19-word surahs within 80 compact chars can discover. Rhythm uses the
  previous occurrence END timestamp; >6s forced-cap arrival gaps count as
  continuous only across explicit `continuesPreviousSegment` bits. Independent
  segment boundaries invalidate a match that spans them, preventing cyclic
  cross-pause theft. Closed-set-focused pipeline tests should use
  `openSetEnabled: false`; otherwise unrelated long repeated fixtures can make
  the 22-word miner dominate test runtime.
- Repetition-gated Qul wirds (`surah-al-ikhlas/al-falaq/an-nas`) are library
  forms with `requiresRepetition`, target 3, and Basmala variants. They never
  open through the long-form k=1 shortcut.
  Long-needle extraction uses a cheap 10-character prefix screen; dropping it
  regressed debug extraction from ~250ms to ~720ms per 400-char segment.

Hard-won boundary-accounting invariants (2026-11-29, measured on real chained
Al-Ikhlas sessions — do not regress):
- Occurrence identity is POSITIONAL, not per-decode-event. One repetition
  spanning forced-cap segments can decode zero, one, or several times depending
  on corruption granularity; counting decode events instead of occurrences both
  under- and over-counts. For repetition-gated forms, ANY span overlapping a
  same-dhikr ingested span by >=50% of the shorter is the same occurrence and
  dedupes regardless of how much it extends. Never reintroduce a
  "materially extends" exception: re-emitting completion spans is what made
  one recitation count twice, and the clear+re-ingest dance that compensated
  for it destroyed pending evidence whenever the re-decode did NOT extend
  (measured: rep 1 of 5 evaporated in session-2026-11-29T19-18-03Z).
- A deduped span must NEVER clear pending when it overlaps only uncommitted
  evidence — the re-decode IS the pending occurrence itself. Clearing is correct
  only when the dedupe is against COMMITTED evidence AND uncommitted pieces
  overlap the same region: those pieces are accounted residue of an occurrence
  that already counted (e.g. atomic fragments of one straddling compound rep),
  and leaving them pending lets the engine's prefix-fold count the occurrence
  a second time (measured: bukhari-x10 counted 11/10).
- Wall-clock segment-processing time is NOT repetition occurrence time. A long
  repetition's decode evidence can materialize a full segment late (when its
  opening was too corrupted to decode alone), so two back-to-back recitations
  in perfectly continuous speech can produce decode events >25s apart
  (measured: session-2026-11-29T20-36-51Z lost rep 1 to the 16s forced-cap
  window). The engine therefore tracks a continuity epoch bumped at every
  independent speech onset: within one unbroken forced-cap chain, rhythm
  adjacency is judged ONLY by transcript char-gap (speech continuity is already
  proven by the chain); the wall-clock gate applies only across chains.
- Debug tracing: PIPELINE_TRACE=1 prints per-segment decode/dedupe/engine
  decisions (FreeformTrace.swift). Replaying recordings with this on is the
  fastest way to diagnose counting bugs — use it before changing heuristics.

Open-set discovery-quality remediation facts (2026-11-27, do not regress):
- A recurring deterministic birth hash is additional evidence for the same
  ephemeral unit, never authority to overwrite or delete a manual edit lock.
  Birth-surface aliases are suppression-only forms, persisted with ephemeral
  consensus state across End → Resume; they are not user-library variants.
- Precommit mining uses a speculative rolling-buffer copy. High-coverage text
  only enters the real buffer if it yields a discovery; otherwise unexplained
  residual is retained through the normal path. A candidate that overlaps a
  decoded library match must contain that match as an occurrence-initial proper
  prefix (optionally after a one-character conjunction); shifted windows inside
  repeated library text are cross-boundary theft, not super-phrases.
- Frontier fuzzy matches shorter than the needle do not count as complete
  repetitions until continuation evidence arrives. This distinguishes forced-cap
  truncated prefixes from interior ASR deletion blur without changing miner
  thresholds.
- The eval harness intentionally uses `DhikrLibrary.builtinAdhkar` so corpus
  expectations remain deterministic when the operator's real library contains
  saved custom/discovered forms. Do not read this as production ignoring user
  adhkar: SessionController still receives the real user library.

Measured discovery-quality remediation evidence (2026-11-27):
- Final `swift test`: 188/188 passing.
- Final corpus: 33/33 with `PIPELINE_OPENSET=1` and 33/33 with
  `PIPELINE_OPENSET=0`.
- Real recording replay: 23:02 one refined discovery count 12
  (`استغفر الله العظيم ان الله غفور رحيم`); 23:10 one discovery count 17 with
  the same full label; 22:57 zero discoveries and only
  `istighfar-alazim-plain=2`.
- Release miner benchmark: 1.039ms per 600-char rolling buffer.
- Final `./build.sh`: green; both universal slices verified minos 14.0 / sdk
  27.2 and the stable `Dhikr Development` signature.

Forced-cap long-form remediation facts (2026-11-27, do not regress):
- Closed-set stitching applies to builtin and saved custom needles even when no
  ephemeral discoveries exist. `FreeformDetectionPipeline` dedupes stitched
  intervals in global compact-character coordinates and records whether each
  interval actually committed; uncommitted trailing prefixes must not block the
  longer extension that completes them.
- `SuffixVerifier` scans symmetric slack around the prefix/suffix boundary.
  ASR deletions in the prefix can shift the suffix backward as well as forward.
- Explicit forced-cap continuations may bridge up to 16s only when character-gap
  continuity also holds; independent segments still use the normal 5s rhythm
  window. A single bare-prefix tail must not clobber a pending long extension,
  while two consecutive clean bare prefixes still count as a genuine switch.
- If counting begins on an atomic prefix because the long form is blurred, the
  first successful long-form decode retargets ONLY the active ambiguous block
  inside the immediate cold-start window (count <= 2). Earlier same-prefix
  blocks, and blocks established beyond that window, are historical committed
  evidence and must never be rewritten by a later genuine switch.
- Blurred bare-prefix fragments whose starts are implausibly close for the
  active long extension are decode residue, not extra repetitions. Clean bare
  prefixes still feed the existing switch-streak escape hatch.
- Cyclic fragments of known forms are suppressed down to ratio 0.55 in doubled
  form, including fragments that only align across the wrap-around seam.
- `pipeline_eval` defaults to builtin adhkar for deterministic corpus gates.
  `PIPELINE_USER_LIBRARY=1` is an explicit real-session replay opt-in that adds
  the operator's saved custom adhkar exactly as production does.

Measured forced-cap remediation evidence (2026-11-27):
- Final `swift test`: 199/199 passing.
- Final corpus: 33/33 with `PIPELINE_OPENSET=1` and 33/33 with
  `PIPELINE_OPENSET=0`; latency stayed median 0.76–0.77s, max 1.11s.
- Real replay: `01-52-59Z` counts exactly 5/5 `tahlil-wahdahu` (was 0/5);
  `00-59-32Z` now labels and counts the continuous recitation as
  `tahlil-wahdahu=14` rather than atomic `tahlil` or a cyclic discovery;
  `01-50-31Z` remains zero blocks; `22-57-05Z` remains zero discoveries.
- Real replay with `PIPELINE_USER_LIBRARY=1`: `01-51-24Z` counts six confident
  full saved-custom istighfar repetitions in one custom block instead of
  splitting `2+4` across a prefix block and rotated discovery. The remaining
  blurred tail-missing attempt is deliberately not inflated into a full rep.
- Final `./build.sh`: green; both universal slices verified minos 14.0 / sdk
  27.2 and the stable `Dhikr Development` signature.

Deliberate-variant attribution correction (2026-11-28, do not regress):
- `hasbiyallahu-arshi` (`حسبي الله لا إله إلا هو عليه توكلت وهو رب العرش العظيم`)
  is a distinct builtin dhikr, never a variant of `hasbunallah`
  (`حسبنا الله ونعم الوكيل`). The two are deliberately chosen different adhkar;
  canonicalizing them into one id is semantic misattribution even when the count
  is numerically correct. Do not recombine them. Historical sessions already
  persisted under `hasbunallah` cannot be migrated safely because committed
  blocks do not record which matched form produced them.
- Real `06-45-11Z` transcript alignment fits eight repetitions best (~91%
  similarity against eight canonical reps). After the split plus blurred-start
  extraction recovery, real WAV replay produces `hasbiyallahu-arshi=8` in one
  block, with no `hasbunallah` block. Earlier blocks in the same recording remain
  custom salawat=3, tahlil=8, hawqala-aliy=5.
- Candidate extraction must keep exact shifted-prefix seed bigrams (up to four
  prefix chars) in addition to the one-substitution first-bigram seeds. Nawah can
  drop an initial short word such as `حسبي`; without those seeds the needle is
  never aligned even when the whole-rep edit distance is only 7/43. Shifted seeds
  are recall hints only: alignment still starts at the true needle start and pays
  the full deletion cost, so this does not loosen acceptance thresholds.
- A high-confidence long-form match must combine with rhythmically adjacent
  pending same-dhikr evidence instead of opening at count 1 and discarding the
  earlier blurred rep. The k=1 exception is a hallucination gate, not permission
  to erase valid repetition evidence.

Blurred-start extraction validation (2026-11-28):
- `swift test`: 206/206 passed.
- Corpus `PIPELINE_OPENSET=1`: 33/33; `PIPELINE_OPENSET=0`: 33/33.
- Latency remains median 0.77s, max 1.12-1.14s. Release extraction is
  3.77ms per 400-char worst-case segment (235 candidates), still within the
  single-digit-ms extraction contract though above the prior 2.5ms baseline.
- Real `06-45-11Z` replay: `hasbiyallahu-arshi=8`, correct standalone label.
- Controls unchanged: `01-52-59Z` remains exactly `tahlil-wahdahu=5`; the
  `03-27-52Z` ultra-long composite replay remains `eval-extra-custom=2` with zero
  component theft.

Ultra-long closed-set frontier deferral facts (2026-11-27, do not regress):
- `continuesIntoNextSegment` is explicit forced-cap-forward continuity: it is
  true only for the segment closed by a `segmentRebased`, never time-inferred.
  SessionController tracks the open segment id across rebases; the harness uses
  segmenter output ordering. This is distinct from `continuesPreviousSegment`.
- Closed-set needles longer than 80 compact chars can span several forced-cap
  segments and may contain repeated library components. When strong whole-prefix
  evidence for such an ultra-long needle reaches the stitched window frontier,
  overlapping shorter component intervals are deferred rather than committed
  prematurely. Deferral is not a count and does not stitch across ordinary
  speech-ended gaps; the continuation re-decodes the retained text and either
  completes the long unit or allows normal evidence resolution.
- Do not lower this frontier-deferral length floor into ordinary library-length
  adhkar. For tahlil-length forms, blurred atomic-prefix fragments are valid
  active-block hysteresis evidence; starving them regresses validated counts.
- `PIPELINE_EXTRA_DHIKR_ARABIC` is a replay-only harness injection for measuring
  a hypothetical custom needle. It does not mutate `user-library.json`, and the
  corpus remains deterministic because it defaults to builtin adhkar.
- This is a closed-set/manual-custom workaround only. Open-set discovery remains
  capped below the size of the measured composite dua+tasbih unit; automatic
  compound-sequence discovery is still separate future work.

Measured ultra-long closed-set evidence (2026-11-27):
- Final `swift test`: 203/203 passing.
- Final corpus: 33/33 with `PIPELINE_OPENSET=1` and 33/33 with
  `PIPELINE_OPENSET=0`; latency stayed median 0.77s, max 1.11s.
- Real `03-27-52Z` replay with the exact 116-compact-char composite needle:
  one `eval-extra-custom` block, count 2/2, zero `rabbi-ghfirli`, `baqiyat`, or
  `hawqala-aliy` theft. The same result holds with `PIPELINE_USER_LIBRARY=1`.
- Regression controls remain unchanged: `01-52-59Z` counts exactly 5/5
  `tahlil-wahdahu`; `00-59-32Z` counts `tahlil-wahdahu=14`.

Measured Phase 5 evidence (2026-11-27):
- Final `swift test`: 158/158 passing. Phase 4 added eight persistence and
  restore/rehydrate tests over the Phase 3 baseline of 147; three later tests
  pin the overlapping custom-prefix hysteresis regression.
- Final `./eval/harness/build.sh && ./eval/harness/run-corpus.sh`: 30/30 with
  `PIPELINE_OPENSET=1` and 30/30 with `PIPELINE_OPENSET=0`. Latency regression
  stayed median 0.77s, p90/max 1.11s, 10/10 measured.
- Final `./build.sh`: green; both universal slices verified minos 14.0 / sdk
  27.2 and the app is signed with the stable `Dhikr Development` identity.
- Visual QA used the Background Music loopback device to replay
  `rabbi-zidni-x10.wav` into a live free-form session. The popover discovered
  `رب زدني علما` as a `Discovered phrase` at count 10 with the compact
  `Save to Library` button in both dark and light mode. The button opened the
  Adhkar main-window editor with Arabic prefilled and default target 100 in
  both appearances. QA store/audio/appearance state was restored afterwards.

Measured Phase 3 evidence (2026-11-27):
- `eval/harness/run-corpus.sh`: 30/30 with `PIPELINE_OPENSET=1` and 30/30 with
  `PIPELINE_OPENSET=0`. The suite is now the original 20 gates plus nine
  open-set cases and the freeform news negative. In ablation mode the unknown
  positive cases are pinned to zero blocks, while straddle retains exactly the
  two library blocks.
- Synthetic positives: rabbi-zidni 10/10 clean and -46dB; 21:87 10/10 clean
  and -46dB (including across forced-cap boundaries); paused unknown 6/6;
  straddle blocks 6/7/6 inside the allowed 6,7–8,6 structure; super-phrase
  collision discovers one intact 8-count block with no bare-subhanallah block.
  Arabic conversation, Arabic refrain, English, news, and Quran negatives open
  zero blocks.
- Real recording replay: all 10 files in
  `~/Library/Application Support/Dhikr/recordings` produced IDENTICAL totals in
  both modes and zero discoveries: istighfar-alazim 5 and 6, istighfar 10, 25,
  and 34, salawat 140, and four zero-block/no-speech sessions. The prior
  false-positive mumbled-stem case now remains the single correct istighfar
  block at count 10.
- Release miner benchmark: 1.143ms per 600-char rolling buffer
  (`swift test -c release --filter ...testMinerPerformanceOnFullRollingBuffer`),
  well inside the single-digit-ms budget. Debug benchmark output is not
  representative.
- Final Phase 3 verification: `swift test` 147/147 and `./build.sh` green with
  both universal slices at minos 14.0 / sdk 27.2.
- Partial transcripts remain volatile-only: no rolling-buffer mutation, no
  miner execution, no block open/switch. Do not regress this invariant.

## Hard-won: CoreAudio CFString ownership (verified in SDK headers)

kAudioDevicePropertyDeviceUID / ModelUID / kAudioObjectPropertyName are +1:
AudioHardwareBase.h states "the caller is responsible for releasing the returned
CFObject". Read them with `var v: Unmanaged<CFString>?` + `takeRetainedValue()`.
The `var value = "" as CFString` pattern leaks on every enumeration (VoiceInk
has the same leak). Some online sources claim the opposite (Get Rule) — the
SDK header is the authority.

## Previously completed

Nawah ONNX → CoreML conversion (eval/nawah-coreml/scripts/convert_nawah.py).
When artifacts land: implement NawahCoreMLTranscriber (SegmentTranscriber protocol)
with greedy TDT decode, wire into AppDelegate via attachRecognizer, validate with
real recitation audio. EnergyVAD is a stopgap — upgrade to Silero VAD after
first working voice loop.

## Input device architecture (hard-won, do not regress)

VoiceInk-pattern (reference: research/VoiceInk — clone with git clone --depth 1
https://github.com/Beingpax/VoiceInk.git, key file Infrastructure/Audio/Devices/AudioDeviceManager.swift):

- NEVER rely on AVCaptureDevice.default(for: .audio) — it binds at construction and
  does not follow routing. AudioDeviceManager resolves through CoreAudio (the honest
  source), AudioCapture binds explicitly by UID. Bridge: AVCaptureDevice.uniqueID IS
  the CoreAudio device UID on macOS (verified on real hardware, all devices match).
- Listen to BOTH kAudioHardwarePropertyDevices (connect/disconnect) AND
  kAudioHardwarePropertyDefaultInputDevice (routing) — a BT connect with pinned
  system input fires only the first.
- Earbuds can mint fresh UIDs across reconnects — match by modelUID as fallback.
- Rebuild throttle must RESCHEDULE, never drop (the original bug: capture stuck on
  stale device forever).
- Deadlock trap: CoreAudio listener blocks fire ON the manager queue — never
  queue.sync onto that same queue (use NSLock for shared state).
- VoiceInk matches devices for recording by inputChannels + clamshell state too —
  not ported, overkill for now.

## UI rewrite (phased, user-specified 2026-11-26 — authoritative scope)

**Invariant: do not modify** `DhikrCore`, `NawahRecognizer`, `NawahCoreMLTranscriber`,
`SileroVAD`, `AudioCapture`, the 98 tests or 20 corpus gates. (Paths since moved:
the ML files now live in `Sources/DhikrAppleML`, AudioCapture/AudioDeviceManager in
`Sources/DhikrAudioMac` — the invariant follows the code, not the folder.) The ONLY core addition
permitted (Phase 3): read-only `DhikrStore.dayLogs(in:)` + pure unit-tested
`HistoryAnalytics` struct. Verified after Phase 1: 98/98 tests, 20/20 corpus gates,
`./build.sh` signed universal build — keep it that way after every phase.

**Phase 1 — Design System: COMPLETE** (`Sources/DhikrApp/Design/`, uncommitted as of
2026-11-26). `Tokens.swift` = `DS.Colors` (calm green accent, dynamic light/dark neutral
surfaces, semantic warning/error), `DS.Typography` (Latin scale + GeezaPro Arabic tokens),
`DS.Spacing`/`DS.Radius`/`DS.Layout`. `Components.swift` = `PanelSurface`, `Card`,
`CardHeader`, `SettingsCard`, `SettingsRow`, `ProgressTrack`, `HairlineDivider`,
`CanvasBarChart` (Canvas-based; named to avoid shadowing SwiftUI.Canvas).

Phase 1 hard-won details (do not regress — user-reviewed):
- `NSColor(srgbRed:)`, NEVER `calibratedRed:` — calibrated shifts hex colors on P3 displays.
- `panelBackground` alpha 0.68 light / 0.42 dark ON PURPOSE: higher values kill the
  `.regularMaterial` vibrancy underneath (Vorssaint pattern). `panelWidth` = 332.
- `SettingsRow` has ZERO vertical padding — `SettingsCard`'s VStack spacing owns inter-row
  rhythm. Rows must sit DIRECTLY in SettingsCard content, NOT wrapped in VStack(spacing: 0).
- `ProgressTrack(showsTrack:)` — false for Phase 3 per-dhikr ranking bars (XStats pattern).
- `hairline` boosts alpha when `accessibilityDisplayShouldIncreaseContrast` (Vorssaint pattern).
- `Card` reads custom `@Environment(\.isPopover)` → compact 8pt padding; Phase 4 popover
  must inject `.environment(\.isPopover, true)` at its root.
- Offscreen-render trap: layer-backed NSControls (Toggle) NEVER draw into NSBitmapImageRep
  captures — even a plain HStack+Toggle control renders blank. Not a component defect;
  don't re-investigate, use drawable placeholders for visual QA of layout instead.
- Visual QA workflow: compile Tokens/Components + a catalog main.swift with plain swiftc
  into /tmp, render light+dark via NSHostingView, inspect PNGs.

**Phase 2 — Unified Main Window** (`Sources/DhikrApp/Window/`): `MainWindowController`
(NSWindow fullSizeContentView, autosaved frame, visibility tracking XStats-pattern,
opened via footer button / right-click menu / ⌘, or ⌘H-safe shortcuts) +
`MainWindowView` (NavigationSplitView, 4 sidebar items: History / Routines / Adhkar /
Settings). Settings uses SettingsCard/SettingsRow layout: Sessions+auto-end, Reminders,
Audio input device, Privacy/recording. Routines = full-width composer (no 300px squeeze).
Adhkar = searchable library, canonical forms + variants, custom dhikr editor with
collision guard.

**Phase 3 — History & Calendar** (`Sources/DhikrCore/HistoryAnalytics.swift` +
`Sources/DhikrApp/History/`): `DhikrStore.dayLogs(in:)` scans existing day-YYYY-MM-DD.json
(sessions populate immediately). Pure unit-tested aggregation: month totals, active days,
streak, relative intensity buckets, per-dhikr breakdown. XStats-inspired interactive
Month Calendar + Week/Month bar chart + Day detail card.

**Phase 4 — Rebuilt Menu-Bar Popover** (`Sources/DhikrApp/Panel/`): rebuild AmbientPanel +
SessionPanelView on PanelSurface/Card: dynamic screen-height-capped scrolling, clean
active-session view (guided & free-form), quick-launch picker (Free listening + custom
routines + quick adhkar search/launch), today's count pill, buttons opening History /
Library / Settings in main window. THEN retire standalone SettingsWindowController and
inline LibraryForms.

## Native popover rebuild (hard-won, do not regress)

- `AmbientPanel` is a real `NSPopover`; AppKit owns the arrow/material/corners. Do not
  reintroduce an outer `PanelSurface` or the old `+26` `contentSize` workaround. A single
  persistent `NSHostingController` with `.preferredContentSize` owns sizing; only the
  root view is replaced per open. `hasFullSizeContent` is macOS 26+ only.
- The popover intentionally uses `.applicationDefined` because the input-device `Picker`
  opens a separate menu window. The outside-click monitors must keep clicks in menu-style
  windows and inside the anchored status-item rect alive; teardown happens in
  `popoverDidClose`. Verified behavior: first Esc closes the open menu, second Esc closes
  the popover; clicking the status item toggles; clicking outside dismisses.
- `OverlayScrollView` is the Vorssaint sizing primitive: `.overlay` scrollers (never a
  legacy right gutter), content width pinned to the clip view, natural height reported
  from `NSHostingView.fittingSize` after every AppKit layout pass, and a 0.5pt guard to
  break measure→resize loops. Do not replace it with SwiftUI `ScrollView` in the popover.
- Measured height is not license to recreate the 900pt skyscraper: lists still need
  product viewport caps (Adhkar 240, Routines 176) in addition to the anchor-screen cap.
  The Adhkar tab once expanded to the full screen when measurement was treated as the
  desired height; compact filtered/search results should shrink instead.
- Popover glass is REAL system glass on macOS 26+ (2026-11-29, user-approved): the backdrop
  is `PanelGlassBackdrop` (NSGlassEffectView via NSViewRepresentable), cards and the tab bar
  use `.glassEffect`. Do NOT reintroduce `.regularMaterial`+overlay or fixed-alpha card fills:
  hand-mixed translucency cannot follow System Settings > Appearance, which is the whole point
  (the glass-level key is NSGlobalDomain `NSGlassTintAmount`, float 0=clear..1=tinted — verified
  live: same binary renders opaque vs bleeding-through glass as it changes). Small control
  fills inside cards (`popoverControlFill`) stay fixed-alpha — they need contrast against the
  card, not the desktop. Pre-26 keeps the legacy path untouched.
- macOS 27 QA breakage: the `menu bar 2` System-Events idiom is gone SYSTEM-WIDE (even
  ControlCenter reports none), and status items never appear in CGWindowList — only the
  popover window does, once open. `screencapture` still works; windows of other apps can be
  composited over QA targets, so floating/QA windows need a high `window.level`. For quick
  surface iteration a standalone host harness beats menu-bar automation.
- THAW INTERFERENCE (diagnosed 2026-11-29, thaw-app/Thaw#1740): Thaw 3 beta on macOS 27 can
  eat Dhikr's status item ENTIRELY (not in bar, not in its own hidden overlay) because the
  live count mutates the title and corrupts Thaw's title-keyed identity tracking. If the
  icon "doesn't exist" during QA, quit Thaw before concluding the app is broken — the item
  renders perfectly without it. The live-count title is a core feature; do not sacrifice it
  to appease menu bar managers.
- GUI QA is possible without Orca: `screencapture` works, System Events can click
  `menu bar item 1 of menu bar 2` of process `Dhikr`, and Quartz mouse/scroll events can
  drive tabs/menus. `CGWindowListCopyWindowInfo` reports the popover's logical bounds
  (panel + shadow/arrow margins), useful for asserting height changes.
## Native-window rewrite handoff (2026-11-27 — supersedes stale phase numbering)

The "UI rewrite" phase numbers above are historical implementation notes, not the
current user-approved native rewrite plan. Current plan status:

1. SDK stamping/bundle metadata: COMPLETE. Both universal slices verify `minos 14.0`,
   `sdk >= 26` (currently 27.2); signing remains `Dhikr Development`.
2. Native popover rebuild: COMPLETE and user-reviewed. Do not regress the invariants above.
3. Main-window chrome, activation policy, and native sidebar: COMPLETE (2026-11-27).
4. Semantic native tokens/surfaces: COMPLETE (2026-11-27).
5. Main-window content polish: COMPLETE (2026-11-27).
6. NEXT: final verification/visual QA.

Current verification baseline is 108/108 `swift test` and 20/20 corpus gates, not the
older 98-test count mentioned above.

Already completed ahead of the old Phase 5 scope: Adhkar and Routines now use pinned
master/detail columns with independent scrolling. Selecting a low list row keeps the
detail/editor visible; search/header remain pinned. Do not redo that work.

Phase 3 hard-won findings (2026-11-27, do not regress):
- `WindowActivationPolicy` is reference-counted. Measured runtime transitions:
  `.accessory` with no main window, `.regular` while open, still `.regular` when
  minimized or hidden, then `.accessory` again after close. `Cmd+W` close and
  `Cmd+M` minimize are native Window-menu shortcuts.
- The main window is `NSWindow(contentViewController:)` with
  `host.sizingOptions = []`; there is no `WindowChrome`, `.fullSizeContentView`,
  forced background color, or empty `NSToolbar`. SwiftUI/`NavigationSplitView` owns
  the native macOS 26 titlebar and floating sidebar. Do not reintroduce
  `.tint(DS.Colors.accent)`: the sidebar now follows the user's system accent.
- `contentMinSize` is not enough in an AutoLayout hosting hierarchy. The hosting
  view also has explicit 840x540 minimum width/height constraints; measured minimum
  outer window frame is 840x592 because the native titlebar occupies 52pt. Frame
  autosave persists the content rect (840x540) and restores the same 840x592 outer
  frame across close/reopen.
- Detail sizing is stable: at an enlarged 1000x700 frame, History/Routines/Adhkar/
  Settings all remained exactly 1000x700 across repeated section switches. The
  `GeometryReader` detail bound is required, not optional.
- Native sidebar verification: toolbar button and `Ctrl+Cmd+S` hide/show it, the
  list exposes native outline rows to accessibility, arrow-up/down changes sections,
  and selection uses the system accent. Popover verification after the activation
  change: status-item click opens/toggles the popover, its Settings button closes it
  and opens the main window, and the main window/status-item interaction still works
  while the window is open.
- GUI QA trap: LaunchServices `open Dhikr.app` can no-op into an already running old
  instance, so screenshots/accessibility inspection may silently show the previous
  build. Quit the running Dhikr before launching a QA build or verify the process
  start time; `terminateSiblingInstances` cannot help when no new process starts.

Phase 4 hard-won findings (2026-11-27, do not regress):
- `Card` is now exactly Vorssaint's `SettingsCard` shape: padding 16, no parameters,
  no border stroke, `.background(.quaternary.opacity(0.35), in: RoundedRectangle(
  cornerRadius: 16, style: .continuous))`. Do not reintroduce opaque fills or hairline
  card borders in the main window. The dead components `PanelSurface` and
  `CanvasBarChart` are deleted, along with the dead `isPopover` environment key
  (the popover uses only `PopoverGlassCard` in `SessionPanelView`).
- Retired opaque surface hex tokens: `windowBackground`, `panelBackground`,
  `sidebarBackground`, `cardBackground`, `cardBackgroundMuted`, `controlBackground`
  are all deleted from `Tokens.swift` with zero references remaining. Kept: `accent`
  family (brand/data emphasis), `warning`/`error`, popover glass tokens
  (`popoverCardFill`, `popoverControlFill`, `popoverHairline`, `popoverBackdrop`),
  `chartTrack`, alpha-based `hairline`, and semantic text colors.
- Typography tokens are native SwiftUI semantic styles: `headline/body/callout/
  subheadline/footnote/caption` map to the same-named `Font` styles, `bodyEmphasis` is
  `.body.weight(.medium)`, `captionEmphasis` is `.caption.weight(.semibold)`. Measured
  truth on macOS 26: semantic `.body` line height is 18pt vs 16pt for manual 13pt
  system font — rows get slightly taller, which is the intended native rhythm.
  `.caption`/`.caption2`/`.footnote` all render at the same 10pt default size on
  macOS, so the old hand-rolled 9pt caption tier no longer exists; the popover was
  visually verified unclipped after this change. Unused `largeTitle/title/title2`
  tokens were deleted; use `Font.title2.bold()` directly if a content header needs it.
- The user-specified Phase 5 empty-calendar-cell fix landed early because it was the
  last `cardBackgroundMuted` usage: empty cells are now `Color.primary.opacity(0.04)`.
  The two `controlBackground` fill sites in `RoutinesView` (step-number badge circle,
  dhikr step picker row) are `Color.primary.opacity(0.07)` as a semantic stopgap;
  Phase 5 replaces that picker with a native `.pickerStyle(.menu)` control anyway.
- GUI QA input trap: coordinate clicks on sidebar rows only land when Dhikr is
  frontmost AND the click target is verified against live AX row positions (rows are
  `window > group > split group > group > scroll area > outline > row`, pitch 32pt).
  Synthetic `key code` arrows only change selection when the list itself holds focus;
  `perform action "AXPress"` on outline rows does NOT change `List(selection:)`.
  When sections won't switch, re-read the live window title and row positions instead
  of trusting earlier measurements.

Phase 5 hard-won findings (2026-11-27, do not regress):
- The routine step picker is a native `Picker.pickerStyle(.menu)` — verified as a real
  `AXPopUpButton` whose menu lists all 32 entries with checkmark and system accent.
  Item labels are transliteration-only (arabic fallback when empty): a combined
  arabic+latin label truncates and bidi-garbles inside NSPopUpButton, and complex
  view labels do not render in native menus. Do not reintroduce the custom `Menu`.
- Add/remove buttons: card-header plus buttons are `.buttonStyle(.bordered)` +
  `.controlSize(.small)` — plain `.borderless` image buttons measure only 10x10pt,
  an unusable hit target. `Add step` is borderless (accent automatic), the step
  remove button is borderless + secondary foreground. `.buttonStyle(.plain)` is for
  custom row hit areas only, never for actions.
- History content column is centered: `.frame(maxWidth: 760)` inside
  `.frame(maxWidth: .infinity)` (Vorssaint's GeneralSettings pattern), verified
  centered at 1100pt width. Month chevrons are borderless small controls.
- Settings no longer uses the GeometryReader+readingGutter hack. A grouped `Form`
  with `.frame(maxWidth: 760).frame(maxWidth: .infinity)` centers cleanly on SDK 26
  at both 840pt and 1100pt widths — verified visually. `readingWidth`/`readingGutter`
  are deleted; do not reintroduce manual margin math.

Remaining amendments to the user-approved native rewrite plan: none. All six
phases are COMPLETE as of 2026-11-27.

Phase 6 verification results (2026-11-27):
- `swift test` 108/108, corpus 20/20, `./build.sh` both slices minos 14.0 / sdk 27.2,
  signed Dhikr Development. Note: `Sources/DhikrCore/DhikrStore.swift` carries a
  pre-existing user-approved additive diff (`dayLogs` read-only enumeration powering
  History, +51 lines, plus 33 lines of tests) — recognition/session logic untouched.
- Popover per-tab heights measured live via CGWindowList: Listen 347, Routines 244,
  Adhkar 472, active guided session 379 — height transitions confirmed across tabs
  and session states. Glass/arrow visually seamless in dark+light+increase-contrast;
  no double bezel. Input chevron on right; resume count unclipped; active guided
  session renders ring/mic-state/pause-end correctly.
- `lsappinfo` reports Dhikr `type="Foreground"` while the main window is open —
  the activation-policy mechanism behind cmd-Tab presence is confirmed working.
- Increase Contrast: verified visually on both main window (History calendar cells
  gain clear separation, heat days stay legible) and popover (rows crisp, hairlines
  stronger, glass intact). Adapts automatically through semantic fills + the
  NSWorkspace-driven popover hairline tokens.
- GUI QA automation traps (hard-won): the popover is NOT exposed as a normal System
  Events window (`windows: 0`) — use CGWindowList geometry + coordinate clicks.
  An inside-the-popover click never closes it; synthetic clicks do dismiss it when
  they land on a control because the first click only activates the panel. Clicking
  End in an active session therefore needs a click-verify-reclick loop.
  `com.apple.universalaccess` is write-protected; System Settings does not expose
  its checkboxes to AX scripting, but coordinate clicks on the open System Settings
  window DO work — activate the app first or the first click only focuses the window.
  Always restore the user's appearance/accessibility settings after a QA pass.
- Independent master/detail scrolling in Adhkar/Routines was user-confirmed complete
  before the rewrite phases; visual spot checks remain consistent with that.

The user-approved native window rewrite is fully delivered. Next sensible step is a
commit strategy conversation: the working tree mixes pre-existing rewrite work with
the phased changes and remains uncommitted.
