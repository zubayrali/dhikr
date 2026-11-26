# Dhikr — voice-first tasbih counter (macOS menu bar)

## Project status (MVP in progress)

**Product**: session-based dhikr counter. User starts a session, recites a known dhikr,
the app counts repetitions on-device. Guided tasbih sets (33/33/34), tap fallback,
resume unfinished sessions, streaks, daily reminders. Zero analytics — privacy is a
core differentiator, auditable in the binary.

## Architecture

Single SwiftPM package (no Xcode project), three layers:
- `Sources/DhikrCore` — mostly pure logic, fully tested: normalization, positional fuzzy
  matcher, session state machine, VAD segmenter, frame chunker, JSON store.
  The pure-logic types have no AVFoundation/CoreML imports and are portable;
  AudioCapture/AudioDeviceManager also live in this module but DO import
  AVFoundation/CoreAudio (macOS-only) — a future port would split them out.
- `Sources/DhikrApp` — macOS shell: menu bar (LSUIElement), NSPanel UI,
  AudioCapture (AVCaptureSession, 16kHz mono float32), NawahRecognizer orchestrator,
  feedback (haptics/sounds), reminders (UNUserNotificationCenter).
- `Tests/DhikrCoreTests` — 70+ tests, all passing (count grows; run `swift test`).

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
- Matcher design: sequential positional scanning, fixed-start Sellers alignment,
  length-aware thresholds. Sabbih's normalization table exactly. Salawat variants
  canonicalize to one dhikr id.
- Tap mode is mandatory table stakes, same event pipeline as voice.

## Build & verify

```bash
swift test          # all tests must pass
./build.sh          # produces Dhikr.app (universal arm64+x86_64, LSUIElement), signed with the
                    # stable self-signed "Dhikr Development" identity
./build.sh run      # build + launch in menu bar
```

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

eval/harness/build.sh builds pipeline_eval (core+transcriber as one module);
eval/harness/run-corpus.sh validates the synthetic corpus plus the -54dB quiet regression — must stay 8/8.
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
- Library: 32 adhkar. Quranic verses DELIBERATELY EXCLUDED (21:87, Ayat al-Kursi,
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

Auto-end preference (user-shaped, in Settings): free-form sessions may end after
N minutes without DETECTED DHIKR — not silence, since real environments never go
quiet. Clock refreshes on any decode interval; the 14s segment cap structurally
prevents starvation during continuous recitation.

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
