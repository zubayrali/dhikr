# Acoustic verification: propose with text, decide with acoustics

Status: Phase 0, Phase 1a, and the Phase 1 coverage layer are implemented, uncommitted.
Phase 1 is a conditional go for Phase 2 fuzzy-match verification. Next: verify-before-commit
using exact coverage-matched comparisons; discovery verification remains the harder follow-on. Supersedes "library-aware compound-sequence discovery" as the next pipeline
investment. Session handover: `docs/superpowers/handover/2026-11-28-acoustic-verification.md`.

## 1. Problem

Real sessions on 2026-11-28 showed three failure classes:

- **Misattribution** (06-45-11Z): Hasbiyallahu counted as `hasbunallah`. Already fixed in
  41bb3525, but the live app (started 2026-11-27 22:22) never ran the fix.
- **False / garbled discoveries** (08-47-58Z, still wrong on HEAD; 21-14-39Z on the stale
  build): `الله ونعم الوكيل نعم المولي ونعم النثير` (dropped `حسبي`, `النصير` → `النثير`),
  `لا اله الا الله وعليك توكلت`, `لا يستغفره الله`.
- **Masking** (03-27-52Z, 22-26-40Z): a composite unit split into library components. Also
  blocked by the miner's 80-char / 12-word cap regardless of masking.

Later the same day (sessions recorded on the Phase 0 build):
- **Near-word fuzzy acceptance** (22-24-16Z, 22-53-36Z): `حسبي الله ونعم الوكيل` (me) is
  accepted as builtin `حسبنا الله ونعم الوكيل` (us): 2 edits on ~17 chars. The tail
  `نعم المولى ونعم النصير` is left to the miner, which discovers a *rotated* unit
  (`نعم المولي ونعم النسير حسبي الله ونعم الوكيل`) at count 1. Live and replay agree.
- **Absorption misattribution** (22-44-48Z): after a `bukhari-compound` block, a clean bare
  `سبحان الله` is absorbed into it as a "blurred extension" (bareStreakThreshold 2), and the
  next one is held by the cold-start gate and lost at session end.
- **Instability**: ±1 LSB noise (~-90 dB) changes counts/blocks on most real recordings
  (scoreboard: spurious reps 20–31 across 5 replays of the same 15 recordings). Int16 WAV
  rounding alone made replay disagree with live (22-25-42Z: live arshi 7, replay 5 +
  false discovery 2).
- **Earbud start silence**: Bluetooth (HFP) capture delivers 0.98–1.15s of exact zeros;
  the first repetition loses its opening words.

## 2. Diagnosis

Not Nawah, not VAD/segmentation/AGC, not the session engine. Two first principles are false:

1. **"The greedy 1-best transcript is a sufficient statistic."** Greedy TDT decoding keeps one
   token per step and discards the model's scores. Every later stage (closed-set match,
   counting, mining, labels) re-guesses from edit-distance thresholds. Symptom: 10 correctness
   patches in ~34h, each tuned to one recording; 59 "do not / never / must not" rules in
   AGENTS.md.
2. **"Repeated unexplained text = a new dhikr."** ASR errors are systematic, so a blurred known
   phrase is also repeated unexplained text. Labels built from text consensus keep the
   consistent errors and drop inconsistently-heard words.

Structural consequence: one hard text threshold separates "known" from "unknown", applied in
a fixed order. It produces both masking and leakage.

## 3. Evidence (offline ONNX spike, exact TDT forward log-likelihood, nats)

| Test | Result |
|---|---|
| Canonical `…ونعم النصير` ×2 vs miner label ×2 (3 segments) | canonical wins by 5–15 in 3/3 |
| `استغفر الله` ×4 vs false `لا يستغفره الله` ×4 | known phrase wins by 8; within 1.5 of greedy |
| Tahlil audio scored as istighfar ×7 | −137: strong cross-dhikr discrimination |
| Tahlil phrase-loop count | exactly 7 (6: −5, 8: −8) |
| Guided earbud session loop counts | ≈8 (8–10) vs pipeline 6 |
| 08-47 Hasbiyallahu segments | inconclusive: canonical wording fits poorly; needs ground truth and edge-tolerant grammar |

Caveats: ONNX fp32 reference (not CoreML fp16), static gain instead of streaming AGC, 14
segments, loop hypotheses without partial-phrase edges. Reproduce with
`eval/nawah-coreml/scripts/tdt_score.py` + `tdt_score_cases_2026-11-28.py`.

Replay-only injection (`PIPELINE_EXTRA_DHIKR_ARABIC`) of the full النصير phrase as a saved
custom dhikr: 22-53-36Z 5/5 in one block on all 5 replays (was hasbunallah 2–5 + rotated
discovery 1–4); 22-24-16Z one block, 3 of 4–5 (first rep half-lost to start silence).
Ontology is a real lever for common phrases; it does not fix the mechanism.

Single-repetition block opening, measured on 10 real recordings and the corpus: blocks
20 → 40 (ASR-noise `allahuakbar` inside istighfar, `tahlil` inside blurred Hasbiyallahu,
components of the composite), one genuine recovery (06-45 salawat 3 → 4), corpus 33 → 29
(Quran opens `alhamdulillah`×1 from Fatiha; bukhari 10 → 11). Arabic conversation, refrain,
news and English negatives still pass. Conclusion: the k=2 cold-start gate's real job is
filtering ASR noise, not Quran or casual speech.

## 4. Principle

Keep the text pipeline as a fast *proposal* stage (shortlist candidates). Add an acoustic
*verification* stage between proposal and commit: score competing texts against the same
encoder output and commit the one the audio prefers.

## 5. Phases (each gated; stop if a gate fails)

### Phase 0 — trustworthy evidence
- `build.sh run` launches a fresh instance (`open -n`); the new instance retires the old one.
- Recordings carry provenance: a `build` event with the git commit (+`-dirty`).
- `segment` events carry their exact sample range in the WAV (`range=START-END`). Event wall
  time lags audio by up to ~3s because forced caps split at the quietest earlier frame.
- Ground-truth manifest for real recordings, stored next to the recordings (personal data
  stays out of git), plus `eval/harness/real-scoreboard.py`: per recording expected vs
  replayed counts, spurious dhikr ids, block fragmentation. Every later phase is judged here.

Done 2026-11-28 (uncommitted), plus: float32 recordings (bit-exact replay), scoreboard
replays each recording + 4 noise seeds and reports ranges, "Starting mic…" until the first
non-silent buffer. Baseline on 15 recordings: blocks 29.8 (29–31) vs 23 expected, spurious
reps 26.8 (20–31), counts in range 6.6 (4–8) of 15 — all truth still unverified.

### Phase 1a — discovery rotation (text-only, independent, small)
- In continuous repetition every rotation of a unit fits text *and* audio equally, so
  acoustics cannot choose the start. Choose the rotation whose start aligns with a speech
  onset (session start, segment start after `speechEnded`) or that begins with a known
  library phrase or opener; tie-break on the earliest occurrence.
- Gate: unit test with a rotated stream; 22-53-36Z / 22-24-16Z labels start with `حسبي`;
  corpus 33/33 both modes; scoreboard ranges no worse.

### Phase 1 — acoustic scorer (eval-only)
- `DhikrAppleML` scorer: exact TDT log-likelihood of a token sequence, plus Viterbi over a
  cyclic phrase-loop grammar with entry/exit at any token (forced-cap edges) that counts wraps.
- Joiner is `Linear(tanh(enc + pred))` 384 → 1029: batch it with Accelerate from exported
  weights. Transcriber keeps per-segment encoder frames (~290 KB) and greedy token ids
  WITH their emission frame indices, so a decoded text interval maps to an audio span
  (today those frame indices are discarded).
- Validate the Swift scorer against `eval/nawah-coreml/scripts/tdt_score.py`.
- Score a valid spaced surface form, never the compact normalized key: in 22-59-08Z the
  correct phrase x2 scored Δ=-10.84 properly spaced, Δ=-46.60 with the user's missing
  `استغفر الله` space, and Δ=-174.38 fully compacted. Tokenization is part of the scorer contract.
- Verification must compare coverage of the whole acoustic segment. A short phrase really is
  contained in a longer one (`hasbunallah` inside the النصير phrase), so local presence alone
  must not verify it.
- `DhikrCore` gains only a protocol (`AcousticVerifier`); harness passes the real one.
- **Go/no-go** on the scoreboard recordings: reject the measured noise matches (`allahuakbar`
  in 21-14-39Z, `tahlil` in 08-47-58Z, components in 03-27-52Z); accept the dropped first
  salawat in 06-45-11Z; prefer canonical over miner labels; separate `حسبي…` from
  `حسبنا…` (22-53-36Z); prefer bare `سبحان الله` over `bukhari-compound` on the return
  reps of 22-44-48Z; reject the rotated false discovery `غفور استغفر الله العظيم الا الله`
  in 22-59-08Z in favor of the saved custom istighfar-ghafur phrase (measured margins:
  4–12 nats on degraded/cap-cut segments, 25–41 nats on clean segments); handle cap-cut
  edges with partial-phrase entry/exit (exact whole-loop hypotheses alone undercount them);
  decisions stable across noise seeds; cost
  ≤ ~30 ms per segment for ≤ 5 candidates on Apple silicon. Fail → keep text heuristics.

Phase 1 implementation evidence (2026-11-28, eval-only and uncommitted):
- Implemented `SegmentTranscription` token/frame/encoder retention, `NawahBPETokenizer`,
  `NawahAcousticScorer`, exact forward scoring, exact repetition-count scoring, batched
  exact scoring, cyclic loop Viterbi, and transcript-token→frame local probes. Production
  matching, discovery, counting, and commits were not changed.
- Fixture parity with the Python ONNX oracle passes at tolerance 0.25 nats: greedy error
  -0.0026, correct custom x2 -0.0024, false rotation x2 -0.0024, subhanallah x2 -0.0028.
  Surface-contract assertions pass for the user-library missing-space repair and vocalized
  salawat normalization. Fully compact keys remain invalid input by contract.
- Exact-batch cost on 22-59-08Z is 18.5–33.5 ms per segment for 6 candidates after
  Accelerate/vector-softmax optimization; exact loop batches for 2 phrases cost 17.0–22.6 ms.
  Longer segments/hypotheses exceed the nominal target (e.g. salawat/Nasir batches roughly
  45–92 ms for 4–8 candidates), so cost is promising but not uniformly inside the gate yet.
- An exact empty-token acoustic null is now measured with every pipeline batch. It usefully
  rejects hypotheses worse than all-blank audio (e.g. bukhari x1 −30.4 vs null −20.7 on a
  bare-subhan segment), but it is not a sufficient coverage criterion: locally present short
  phrases can still beat the null while leaving much of the segment unexplained.
- Noise stability (0 plus two ±1-LSB seeds) is strong where comparisons use matched coverage:
  canonical Nasir beats hasbunallah by 17.6–20.3 / 43.7–46.2 nats on the two Nasir segments
  and beats the miner rotation by 6.3–8.5 / 20.6–21.4; bare subhan beats bukhari on the
  return segments by roughly 26–42 nats while bukhari wins its true compound segment by
  8.7–11.0; tahlil loop count stays exactly 7 and beats istighfar x7 by 113–126 nats.
- Local minimal-pair probes mapped through retained token pieces show the allahuakbar noise
  match is really better explained as `الله غفور` in 21-14-39Z: margins 6.5 and 7.9 nats on
  segments 5/6, near tie 0.5 on segment 12. This validates local acoustic discrimination but
  also shows candidate quality and occurrence localization are decisive.
- Coverage-aware comparison is now implemented as a pure, unit-tested selector:
  exact forward fit remains primary; counts outside 15 nats of the best exact score are
  rejected, then the count nearest the segment's greedy token mass is chosen. This controls
  short-phrase length bias without letting a noisy token-count estimate force impossible
  overcounts. `AcousticVerifier.coverageMatchedLoopScore` exposes the primitive.
- Measured with that selector: 22-59 custom-vs-false margins are +6.9, +23.4, +3.8, +29.8
  on segments 1–4; segment 0 remains false by 2.4 because the first repetition is damaged by
  earbud startup silence, but aggregate evidence correctly favors the custom phrase by ~29 nats.
  Nasir beats hasbunallah by 20.2/46.2 on 22-53; bare subhan beats bukhari by 22.9–42.7 on
  return segments while bukhari wins its true compound segment by 20.1. The same signs persist
  on the tested ±1-LSB seed. On the user-verified 01-43 recording, canonical Nasir beats the
  garbled miner label on every clean Nasir segment and in aggregate; only startup-damaged
  segment 0 still prefers the garbled label.
- Important negative result: free cyclic entry/exit is useful as a diagnostic but is too
  permissive as the primary comparison grammar. It lets shorter rotations exploit partial
  fits. Rotation/partial handling must instead come from text-proposed candidate construction
  (speech onset/continuation metadata and observed interval alignment), not unconstrained
  free rotation at decision time.
- The 08-47 tahlil-vs-`هو` probe acoustically prefers `الله` by 2–6 nats, but the user has not
  verified what was recited, so that gate remains unresolved rather than failed. The composite
  case remains structural: its halves do not form valid whole-segment loop hypotheses.
- Consequence: Phase 1 is now a conditional go for Phase 2 fuzzy-match verification using
  exact coverage-matched comparisons and aggregate evidence. Do not use raw cyclic scores or
  raw local presence as commit evidence.

### Phase 2 — verify before commit; replace the cold-start gate
- Every closed-set match and every discovery is verified against the nearest known phrases
  before it commits. A blurred known phrase is attributed to that phrase, not discovered.
  A near-word library match the audio rejects (`حسبي` ≠ `حسبنا`) stays residual, so the
  miner sees the whole unit instead of its tail.
- Active-block absorption asks the audio instead of `bareStreakThreshold`: a bare prefix
  is absorbed only if the extension's tail scores as present.
- Labels come from the best-scoring candidate text; unverified consensus labels display as
  "Unverified phrase" and prefill the save editor.
- Blocks open on the first *verified* repetition. Success: scoreboard stays ≈20 blocks
  (not 40), 06-45 salawat = 4, corpus green.

### Phase 3 — ontology
- Quranic adhkar join the library directly (21:87, `الحمد لله رب العالمين`). The Quran
  exclusion was already inconsistent (`حسبنا الله ونعم الوكيل` is 3:173). Quran corpus gates
  become "only library Quranic adhkar may open" or are dropped (user decision).
- Reference list of a few hundred adhkar/duas (Hisnul Muslim scope) for labels and
  verification candidates. Source licensing must be checked. First entries known to be
  missing: `حسبي الله ونعم الوكيل نعم المولى ونعم النصير`; the 03-27 composite dua.
- Raise the miner's 80-char / 12-word cap only once verification gates discoveries.

### Phase 4 — acoustic counting in guided mode (lower priority)
- Guided mode knows the phrase: count from loop-grammar wraps, cross-checked with text count.
  Live partials stay text-based (latency gate unchanged).

### Phase 5 — delete what acoustics made redundant
- Instrument each text heuristic's fire count on replays; delete those the verifier now
  decides. First target: the cold-start gate (~130 of 452 lines in FreeformSessionEngine).

## 6. Not now
- Compound-sequence discovery: revisit after Phase 2, gated by verification.
- Switching ASR models; fine-tuning Nawah (needs data and the author's permission for
  derived weights).

## 7. Open questions (user)
- 08-47-58Z: exact wording recited in the second half (`لا إله إلا هو` or `لا إله إلا الله`).
  22-25-42Z shows Nawah turning `هو` into `الله` in 2 of 8 reps, so ASR alone may explain it.
- 21-19-36Z: approximate number of repetitions.
- 22-25-42Z: 7 or 8 Hasbiyallahu. 22-24-16Z / 22-53-36Z: number of النصير reps.
- 03-25-43Z, 03-26-22Z, 21-14-39Z: rough counts.
