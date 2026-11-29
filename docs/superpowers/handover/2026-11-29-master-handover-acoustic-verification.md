# Master Handover — Acoustic Verification for the Dhikr Counter

**Date**: 2026-11-29. **For**: the next engineer/model picking up this work.
**State**: everything is UNCOMMITTED on `main` (HEAD `d82e6c88`). Do not commit without
user sign-off. Validation at handover: **228/228 DhikrCore tests + 4/4 DhikrAudioMac,
corpus 33/33, acoustic fixture PASS**. Read `AGENTS.md` first — it is the project bible.

---

## 1. The problem being solved

**Product**: Dhikr is a privacy-first, on-device macOS menu-bar app that counts
repetitions of Islamic remembrance phrases (adhkar) as the user recites them aloud —
e.g. the user says "سبحان الله" 33 times and the app counts. No cloud: recognition runs
on-device via Nawah-60M (parakeet-TDT Arabic transducer) converted to CoreML.

**The free-form mission** (the current frontier): the user should be able to recite
*anything* — including phrases the app has never seen — and the app should count them
correctly, switch blocks when the user switches phrases, and *discover* unknown repeated
phrases (open-set mining) so the user can save them.

**What actually happens today**: every decision (match, count, switch, discover, label)
is made from the **greedy 1-best transcript** with edit-distance thresholds. Greedy ASR
throws away the model's scores; Arabic ASR errors are *systematic* (the same word blurs
the same way every time). Consequences, all observed on the user's real recitations:

1. **Theft**: `حسبي الله` (hasbiyallahu) fuzzy-matches builtin `hasbunallah` (`حسبنا
   الله ونعم الوكيل`) — repetitions of a long unknown phrase get eaten as a short known one.
2. **False discoveries**: a blurred known phrase looks like a *new* phrase, so the miner
   invents garbage entries (`لا يستغفره الله`, garbled arshi variants).
3. **Absorption**: returning to bare `سبحان الله` after a compound containing it gets
   absorbed into the compound's block instead of opening a new one.
4. **Rotated discovery labels**: in continuous loops the miner picks a mid-phrase start
   (`نعم المولي ونعم النسير حسبي الله ونعم الوكيل` instead of starting at `حسبي`).
5. **Noise instability**: replaying the SAME recording with ±1 LSB of added noise
   (~−90 dB, physically inaudible) flips counts and block structure on most recordings.
   A single replay is one sample of a spread — this is the project's central
   measurement-methodology fact.

**The core thesis (validated)**: *propose with text, decide with acoustics.* Text finds
candidate interpretations cheaply; acoustic likelihoods from the SAME CoreML model
decide among them. Nawah's own likelihoods pick the right answer even where its greedy
text is wrong (measured margins of 6–46 nats on the cases above). This is now proven
end-to-end on real recordings — see §4.

---

## 2. Architecture of what exists

### Production recognition pipeline (unchanged behavior)
mic → 512-sample frames → AGC → Silero VAD → SpeechSegmenter (14s forced cap) →
Nawah transcriber → transcript events → `FreeformDetectionPipeline` (closed-set fuzzy
decode + open-set repetition mining) → `FreeformSessionEngine` (blocks/counts).

### The acoustic verification layer (new, eval-only)
- **`Sources/DhikrCore/AcousticVerification.swift`** — contracts: `SegmentTranscription`
  (encoder frames, token IDs, pieces, emission frames), score types, `AcousticVerifier`
  protocol, `AcousticCoverageSelector` (pure, unit-tested selection logic),
  `AcousticVerdict` enum, and the compact-range→token/frame mapping utilities.
- **`Sources/DhikrAppleML/NawahAcousticScorer.swift`** — real scorer: exported fp32
  decoder + additive joiner (`nawah_joiner.bin`), exact TDT forward log-likelihood,
  batched exact hypotheses, exact repetition-count loop scoring, cyclic loop Viterbi,
  exact Viterbi alignment, blank-only acoustic null. Accelerate/vForce-vectorized.
  Numerically validated against the Python ONNX oracle (fixture error < 0.003 nats).
- **`Sources/DhikrAppleML/NawahBPETokenizer.swift`** — surface tokenizer: valid spaced
  Arabic in, token IDs out. NEVER pass compact normalized keys as scoring input.
- **`NawahCoreMLTranscriber.transcribeDetailed`** — retains everything scoring needs.
- **`FreeformDetectionPipeline`** — verify-before-commit seam:
  - `ingestFinalVerified(text:at:...verifier:)` — rejection-only closure variant.
  - `ingestFinalVerifiedFull(text:at:...verdicts:)` — full verdicts incl. substitution.
  - Rejected intervals are filtered before commit AND removed from explained coverage,
    so their text becomes miner residual (the theft fix mechanism). Substituted intervals
    commit as the substitute dhikr at the SAME positions (the propose stage located the
    repetitions correctly even when it misnamed them).
  - The sync `ingestFinal` path is behaviorally unchanged — **the production app does
    not use any of this yet**.
- **`eval/harness/pipeline_eval.swift`** — the measurement cockpit:
  - `PIPELINE_ACOUSTIC_ENFORCE=1` — end-to-end enforce mode: library-form interpretations
    are verified coverage-matched against the acoustic null (margin < 0 → reject), with
    substitution search over all other library forms (bars: positive margin, beats
    rejected score by ≥ 8 nats, leads runner-up by ≥ 3). Prints `ACOUSTIC_ENFORCE` lines.
  - Discovered forms pass through UNVERIFIED in this slice (deliberate — see §5).

### Phase 1a rotation canonicalization (done, production-visible)
`RepetitionMiner` canonicalizes cyclic discovery labels toward speech-onset or
known-opener rotation. `RollingTranscriptBuffer` carries speech-onset metadata. This is
in the build the user last tested live — it improves label orientation but is NOT the
accuracy fix.

---

## 3. Measured evidence — what we know is true

### Positive evidence (acoustics discriminates correctly)
- **22-53 Nasir vs hasbunallah**: canonical Nasir x2 beats hasbunallah x2 by 17.8/46.2
  nats; coverage-matched +20.2/+46.2. Noise-seed stable (+22.7/+44.0).
- **22-44 subhan vs bukhari compound**: correct ownership on every segment, margins
  +8.7..+42.7 either direction, noise-stable.
- **06-45 tahlil**: exact loop count exactly 7 across all seeds; beats istighfar x7 by
  113–126 nats. Dropped salawat strongly accepted.
- **22-59 custom vs false rotation**: correct on clean segments (+6.9..+29.8),
  startup-damaged seg 0 wrong (−2.4). Aggregate correct.
- **Null-margin stability**: theft margins −6..−14 across ±1-LSB seeds; correct accepts
  positive; verdicts never flip.

### End-to-end enforce results (`PIPELINE_ACOUSTIC_ENFORCE=1`)
- **22-53 TRANSFORMATIVE + noise-perfect**: hasbunallah rejected at first segment; miner
  discovers canonical correctly-rotated `حسبي الله ونعم الوكيل نعم المولي ونعم النسير`;
  ONE block count 5. Across all noise seeds: identical discovery id, identical counts —
  the stability property the whole project aimed at. (Baseline: 2 blocks, hasbunallah 5
  + fragment on every seed.)
- **22-44 perfect control**: subhan accepted everywhere, bukhari-compound accepted only
  on its true segment.
- **0143 (user-verified Nasir 9 → arshi 5 → Nasir 6)**: first Nasir section clean; but
  blurred fast arshi FALSE-REJECTS (see §4), and return-section hasbunallah +19.0 accept
  is a genuine acoustic ambiguity (user's articulation drifted toward حسبنا; count
  unaffected either way — documented, not a scorer bug).

### Negative results (just as important — do not retry these blindly)
1. **Unconstrained cyclic free entry/exit is NOT a safe decision grammar** — shorter
   rotations exploit partial fits even excluding wrap 0. Rotation/partial handling must
   come from candidate construction (speech-onset/continuation metadata), not free
   rotation at decision time.
2. **Verifying discovered forms by rejection causes a cascade**: the residual re-mines
   slightly different garbage each time. Discovery verification needs aggregate evidence
   + label resolution, not binary rejection.
3. **Substitution verdicts are SAFE but fired nowhere** (measured 2026-11-29): on 22-59
   the correct custom compound itself scores negative, so no alternative ever clears the
   bar. See §4 — this was the experiment that isolated the binding constraint.
4. **Exact-loop count inference is brittle for long blurred phrases**: fast arshi in
   0143 seg4 scores −17.1 null-margin despite being correct; count-1 vs count-2
   ambiguity (−48.2 vs −52.7). Never use weak positive evidence as proof of anything.

---

## 4. THE BINDING CONSTRAINT — read this before doing anything

**Whole-segment loop tiling cannot verify long blurred phrases.** Exact loop scoring
forces the candidate hypothesis to explain the ENTIRE segment as repetitions of itself.
A fast blurred long phrase (arshi, the istighfar-alazim compound) accumulates enough
per-frame error to score worse than the blank-only null — *even when it is the truth*.

Consequences measured on 22-59 and 0143:
- Prefix forms of the true compound correctly reject (they genuinely cannot tile the
  segment — the audio continues past each prefix).
- The true long form cannot accept either (brittle tiling score goes negative).
- Everything rejects → residual mines garbled discoveries (e.g.
  `استغفر الله العظيم الا الله غفور`) → these match later segments UNVERIFIED (discovery
  verification doesn't exist yet) and steal them from the correct library form.

**Every downstream mechanism — verification, substitution, discovery verification,
absorption fix, count accuracy — is blocked on this one thing.**

### The next slice (highest leverage): per-occurrence localized scoring
Use exact Viterbi alignment to find each occurrence's frame span; score occurrences
individually; aggregate coverage as sum-of-parts with an explicit unexplained-gap cost —
instead of forcing one loop to tile the whole segment. The machinery mostly exists
(`exactAlignment`, token pieces, emission frames, coverage selector). This directly
addresses: fast blurred arshi false-rejection, 22-59 custom verification + substitution,
forced-cap partial entry/exit, and ultimately verification of discovered forms.
This was always the spec's "Viterbi localization + unexplained-audio penalty" layer —
the coverage-matched selector was a deliberate shortcut that deferred it.

---

## 5. Remaining work — prioritized roadmap

Each step is gated on: `swift test` green, corpus 33/33 (both modes), fixture PASS, and
noise-seed scoreboard RANGES (never a single replay).

1. **Per-occurrence localized acoustic scoring** (the binding constraint, §4).
   - CTC/TDT forced alignment per occurrence; coverage accounting with gap costs.
   - Validate on: 0143 arshi section (must accept arshi ×5), 22-59 degraded segments
     (custom must score positive), 22-53/22-44/06-45 (must not regress).
2. **Aggregate evidence across segments** (Phase 2 Task 4): per-segment verdicts should
   aggregate across repeated occurrences before deciding an interpretation's fate — one
   startup-damaged segment must not dominate. Design note: 0143 seg6 hasbunallah +19.0
   shows aggregation must tolerate genuinely ambiguous single occurrences.
3. **Discovery verification** (only after 1+2): verify discovered forms acoustically;
   resolve labels as best-scoring of {consensus, per-occurrence variants, nearest
   reference entries}; attribute-to-known-phrase instead of false discovery. Do NOT use
   binary rejection (cascade — negative result 2).
4. **Absorption fix**: replace `bareStreakThreshold` text heuristic with an acoustic
   check of the extension tail (22-44 absorption is engine behavior, not verification).
5. **Production wiring**: `RecognitionEvent` carrying detailed transcription, async
   ingest ordering in `SessionController`, scorer in the app bundle (artifacts already
   bundle: `Decoder_fp32.mlmodelc`, `tokenizer_bpe1024.json`, `nawah_joiner.bin`).
   Only after the validation gate passes on real recordings.
6. **Retire the k=2 cold-start gate** once blocks open on the first *verified* rep.
7. **Phase 3 ontology**: reference phrase list, Quranic adhkar, composite dua structure.
8. **Phase 5 deletion**: remove text heuristics the verifier made redundant.

---

## 6. Test assets and truths

Recordings live OUTSIDE git in `~/Library/Application Support/Dhikr/eval-set/`
(`recordings/` is pruned to the newest 10 every session — copy keepers).
Key cases (`eval/harness/acoustic_pipeline_cases.json`):

| Recording | Truth | What it tests |
|---|---|---|
| `session-2026-11-29T01-43-41Z` ("0143") | **USER-VERIFIED**: Nasir 9 → arshi 5 → Nasir 6 (20 reps, 3 blocks) | switching, theft, arshi brittleness |
| `session-2026-11-28T22-53-36Z` ("22-53") | Nasir loop, no library entry | hasbunallah theft, rotation, discovery |
| `session-2026-11-28T22-59-08Z` ("22-59") | istighfar-alazim custom loop | false rotation, degraded-segment verification |
| `session-2026-11-28T22-44-48Z` ("22-44") | subhan → bukhari → subhan | absorption, prefix theft control |
| `session-2026-11-28T06-45-11Z` ("06-45") | salawat/tahlil control | clean accept control |

**CRITICAL: the user is deliberately keeping the Nasir phrase
(`حسبي الله ونعم الوكيل نعم المولى ونعم النصير`) UNSAVED from the user library** as the
end-to-end regression test. Do NOT add it. Do not "helpfully" save it in the app either.

The user library (`~/Library/Application Support/Dhikr/user-library.json`) is outside
git and affects harness results (`detectionAdhkar` includes it). Check it before
comparing numbers across sessions.

---

## 7. How to run everything

```bash
swift test                                          # 228/228 + 4/4 audio
./eval/harness/build.sh                             # rebuild harness binary
./eval/harness/run-corpus.sh                        # 33/33 required
python3 eval/harness/real-scoreboard.py             # noise-seed ranges, ~5 replays each

# Single-recording replay with acoustic enforcement:
PIPELINE_ACOUSTIC_ENFORCE=1 .build/evalharness/pipeline_eval \
  "$HOME/Library/Application Support/Dhikr/eval-set/session-2026-11-28T22-53-36Z.wav" freeform

# Noise-seed acoustic stability check:
python3 eval/harness/acoustic-noise-check.py        # compare verdicts across ±1-LSB seeds

# TDT oracle (Python ground truth for scorer parity):
cd eval/nawah-coreml && .venv/bin/python -I scripts/tdt_score.py scripts/tdt_score_cases_2026-11-28.py
```

Other harness env vars: `PIPELINE_ACOUSTIC_LOOP_GRAMMAR=1` (expensive cyclic/forward
diagnostics, opt-in), `PIPELINE_EXTRA_DHIKR_ARABIC="…"` (inject a what-if library entry).

---

## 8. Traps and rules (hard-won, do not regress)

- **Never judge by one replay** — noise that is physically inaudible flips outcomes.
  Compare ranges across seeds.
- **Never align audio by event `t`** — it lags up to ~3s (forced caps split at an
  earlier quiet frame). Use the `range=` sample ranges in recording logs.
- **Never score compact normalized keys** — only valid spaced Arabic surfaces.
  `NawahBPETokenizer` enforces this.
- **BT earbuds deliver ~1s of exact zeros at capture start** (HFP switch) — segment 0
  of earbud recordings is often startup-damaged; don't treat its verdicts as
  representative.
- **Never pass fully-compact text to the miner/scorer**; surface forms carry spaces.
- The acoustic null is a *blanking-through* hypothesis, not a silence hypothesis —
  correct interpretations are positive even when degraded; coverage-forced wrong
  interpretations go negative.
- Corpus runs must not overlap `./build.sh` (CPU contention trips the latency gate).
- Signing/audio/SwiftPM traps: see `AGENTS.md` — they're load-bearing.

## 9. Key documents

- This file — master handover (start here).
- `docs/superpowers/handover/2026-11-28-acoustic-verification.md` — full chronological
  evidence log with every measured number (findings table, all phase updates).
- `docs/superpowers/specs/2026-11-28-acoustic-verification-design.md` — the approved spec:
  problem, thesis, go/no-go criteria, open questions.
- `docs/superpowers/plans/2026-11-29-phase2-acoustic-verification.md` — Phase 2 plan
  with task breakdown (Tasks 1–3 done, 4–5 open).
- `AGENTS.md` — project bible: architecture, build/verify, all hard-won traps.

## 10. Validation state at handover (2026-11-29)

- `swift test`: **228/228 DhikrCore + 4/4 DhikrAudioMac passing** (incl. 6 seam tests,
  14 mapping tests, coverage selector tests).
- Corpus: **33/33** both modes.
- Acoustic fixture: **PASS** tolerance 0.25 nats (actual errors < 0.003).
- Real scoreboard (16 recordings, mostly unverified truth): blocks ~31 vs 24 expected,
  spurious reps ~30, counts in range ~7/16 — this is the baseline the verification work
  must improve; enforcement is not yet wired into the scoreboard.
- Everything uncommitted. The user's last live test (01-43) ran a build containing
  Phase 1a rotation canonicalization only — no verification in production.
