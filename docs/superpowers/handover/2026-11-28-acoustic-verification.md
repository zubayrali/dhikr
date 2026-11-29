# Handover — recognition diagnosis, Phase 0, and the road to acoustic verification

Date: 2026-11-28. Design and phases: `docs/superpowers/specs/2026-11-28-acoustic-verification-design.md`.
Everything below is **uncommitted** on `main` (HEAD `d82e6c88`).

## TL;DR

Discovery and fuzzy matching fail for one root reason: every decision (match, count,
switch, discover, label) is made from the **greedy 1-best transcript** with edit-distance
thresholds. Greedy decoding throws away Nawah's scores; ASR errors are systematic; so a
misheard known phrase looks like a new phrase, a near-word looks like a known phrase,
and inaudible input noise flips outcomes. Nawah itself is fine: its own likelihoods pick
the right answer where the text is wrong. The fix is *propose with text, decide with
acoustics*. Phase 0 (trustworthy evidence) is done; Phase 1a (rotation) and Phase 1 (scorer)
are next.

## Findings

| # | Finding | Evidence |
|---|---|---|
| 1 | The live app ran a build 4 commits stale all day (`open` no-ops into a running instance). | process start 2026-11-27 22:22 |
| 2 | 1-best text is not a sufficient statistic. | TDT likelihood spike: canonical `…النصير` beats the miner label by 5–15 nats (3/3); `استغفر الله` beats false discovery `لا يستغفره الله` by 8; wrong dhikr −137; tahlil loop count exact (7) |
| 3 | "Repeated unexplained text = new dhikr" is false: ASR blur is systematic. | false discoveries `لا يستغفره الله`, `واستغفر الله العظيم الا الله الا`, `لا اله الا الله وعليك توكلت` |
| 4 | Labels from text consensus keep shared errors and drop unstable words. | `…ونعم النثير`, dropped `حسبي` |
| 5 | Discovery picks a rotated start in continuous loops (acoustics cannot fix this). | `نعم المولي ونعم النسير حسبي الله ونعم الوكيل` (22-24, 22-53) |
| 6 | Fuzzy accepts near-but-different words. | `حسبي الله ونعم الوكيل` → builtin `hasbunallah` (`حسبنا`), 22-24 / 22-53 |
| 7 | Active-block absorption steals a real switch back to the prefix. | 22-44: return `سبحان الله` absorbed into `bukhari-compound`; next rep held by the k=2 gate and lost |
| 8 | The k=2 cold-start gate's real job is filtering ASR noise, not Quran. | Single-rep opening: blocks 20 → 40 (noise `allahuakbar`, `tahlil`), corpus 33 → 29 (Quran `alhamdulillah`×1, bukhari 11) |
| 9 | Outcomes are unstable under ±1 LSB (~−90 dB) noise. | 3 of 4 recordings changed; scoreboard spurious reps 20–31 across 5 replays |
| 10 | Int16 WAV made replay ≠ live. | 22-25-42Z: live arshi 7; int16 replay 5 + false discovery 2 |
| 11 | BT earbuds deliver ~1s of exact zeros at capture start. | 0.98–1.15s on every soundcore session vs 0–0.8s MacBook |
| 12 | Composite unit (116 chars) cannot be discovered even without masking. | miner cap 80 compact chars / 12 words |
| 13 | Ontology is a real lever for common phrases. | saving the full النصير phrase (replay injection): 22-53 5/5 one block on all seeds |
| 14 | Quran-only enforcement is ~30 lines of eval code; the cost is the k=2 gate (~130 of 452 lines in `FreeformSessionEngine`). | code survey |

## Work done (uncommitted)

| Change | Files | Verified |
|---|---|---|
| `./build.sh run` uses `open -n` | `build.sh` | relaunch retired the stale instance |
| Build stamp `DhikrGitCommit` in Info.plist; `build` event in every recording | `build.sh`, `SessionRecorder.swift` | `build d82e6c88-dirty` in new logs |
| `segment … range=START-END` WAV sample ranges (incl. the end-of-session flush segment, previously unlogged) | `NawahRecognizer.swift` | contract test; ranges reproduce logged transcripts (match 0.89–1.00) |
| Segmenter contract test | `Tests/DhikrCoreTests/SegmenterTests.swift` (`SegmenterCapTests`) | passes; 207/207 total |
| Float32 WAV recordings (bit-exact replay) | `SessionRecorder.wavData` | soundfile round-trip identical; harness identical int16 vs float |
| Harness reads float32 WAV | `eval/harness/pipeline_eval.swift` | corpus 33/33 |
| "Starting mic…" until first non-silent buffer; `audio` event | `NawahRecognizer.swift`, `SessionController.swift`, `SessionPanelView.swift` | event logged at 1.30s in 22-53-36Z; UI text not visually checked |
| Real-recording scoreboard with noise-seed ranges | `eval/harness/real-scoreboard.py` | runs 75 replays in ~45s |
| TDT likelihood oracle + spike cases | `eval/nawah-coreml/scripts/tdt_score.py`, `tdt_score_cases_2026-11-28.py` | reproduces spike numbers |
| Spec, AGENTS.md notes | `docs/superpowers/specs/…`, `AGENTS.md` | — |

Outside git: `~/Library/Application Support/Dhikr/eval-set/` holds 15 recordings (copied
out of `recordings/`, which is pruned to 10) and `ground-truth.json` (all `verified: false`).

Running app: `Dhikr.app` built from `d82e6c88-dirty` with all of the above, started 17:53.

## How to run

```bash
swift test
./eval/harness/build.sh && ./eval/harness/run-corpus.sh        # 33/33
python3 eval/harness/real-scoreboard.py                         # ranges over 5 replays
python3 eval/harness/real-scoreboard.py --bin <other pipeline_eval>   # compare a variant
PIPELINE_EXTRA_DHIKR_ARABIC="…" python3 eval/harness/real-scoreboard.py --manifest <m>  # "what if saved"
cd eval/nawah-coreml && .venv/bin/python -I scripts/tdt_score.py scripts/tdt_score_cases_2026-11-28.py
```

Single-rep experiment (not kept): copy `.build/evalharness` sources, replace
`let isLongDistinctive = formLength >= longFormLength && m.sim >= longFormSim` with `true`
in `FreeformSessionEngine.swift`, `swiftc -O`, pass via `--bin`.

Baseline (HEAD + Phase 0, 15 recordings, unverified truth): blocks 29.8 (29–31) vs 23,
spurious reps 26.8 (20–31), counts in range 6.6 (4–8) of 15.

## What to do next — discovery and fuzzy

In order. Each step is gated on corpus 33/33 (both modes), `swift test`, and the
scoreboard *ranges* (never a single replay).

1. **Verify ground truth** (user): answers in spec §7; record remaining test sessions
   (earbuds vs MacBook istighfar ×33, 21:87 ×5, guided istighfar ×20).
2. **Phase 1a — rotation canonicalization** (miner, text-only, small). Choose the discovered
   unit's start at a speech onset (session start / after `speechEnded`) or at a known
   library phrase/opener. Fixes finding 5. Files: `RepetitionMiner.swift`
   (`makeDiscoveredPattern`), `DiscoveryConsensus.swift`. Test: rotated stream unit test;
   22-53/22-24 labels start with `حسبي`.
3. **Phase 1 — acoustic scorer** (eval-only first).
   - Transcriber returns token ids + emission frame indices + keeps encoder frames.
   - Swift TDT forward + Viterbi over a cyclic phrase-loop grammar with free entry/exit
     (forced-cap edges); joiner batched with Accelerate (`Linear(tanh(enc+pred))`).
   - `AcousticVerifier` protocol in DhikrCore; real implementation in DhikrAppleML.
   - Match `tdt_score.py` numerically; go/no-go list in spec §5.
4. **Phase 2 — fuzzy: verify every closed-set match before commit.** Compare the matched
   form vs the next-best library forms vs the greedy text over the match's audio span.
   Fixes 6 (`حسبي` ≠ `حسبنا`), noise matches (8), instability (9). Replace absorption's
   `bareStreakThreshold` with an audio check of the extension tail (7). Then open blocks on
   the first *verified* rep and retire the k=2 gate (8, 14).
5. **Phase 2 — discovery: verify before promote; resolve labels acoustically.** A candidate
   the audio explains as a known phrase is attributed, not discovered (3). Labels =
   best-scoring of {consensus, per-occurrence variants, nearest reference entries}; else
   show "Unverified phrase" (4).
6. **Phase 3 — ontology.** Reference list (labels + verification candidates), Quranic adhkar
   into the library, the النصير phrase and the composite dua. Raise the miner cap (12)
   only after step 5.
7. **Phase 5 — delete** text heuristics the verifier made redundant (fire counts on replay).

Deferred: compound-sequence discovery (revisit after step 5), model switch/fine-tune.

## Traps learned today

- Never align by event `t`: it lags audio by up to ~3s (forced caps split at an earlier
  quiet frame). Use `range=`; old recordings need transcript-match offset search.
- `recordings/` is pruned to 10 per session — copy keepers into `eval-set/`.
- One replay is one sample; compare ranges across noise seeds.
- Run the corpus before `./build.sh`, not concurrently: CPU contention can trip the latency gate.
- `swift test --filter SegmenterTests` does not run `SegmenterCapTests`.
- A float WAV header is 58 bytes: copy bytes, don't bind `Float` pointers (misaligned).
- The live app shows discoveries that fire at session end only briefly; check the day log.

## Open questions

See spec §7. Also: does the user want the Quran corpus gates dropped or narrowed (Phase 3)?

## Phase 1 implementation update (2026-11-28 night, still uncommitted)

Implemented the eval-only acoustic measurement seam. Production matching, discovery,
counting, and commit behavior are unchanged.

New files/areas:
- `Sources/DhikrCore/AcousticVerification.swift`: detailed transcription contract,
  exact/loop score types, exact alignment metadata, `AcousticVerifier` protocol.
- `Sources/DhikrAppleML/NawahBPETokenizer.swift`: Metaspace/BPE surface tokenizer,
  including narrow user-library surface repair (`استغفرالله` → `استغفر الله`) and
  vocalization stripping. Never pass compact normalized keys as candidates.
- `Sources/DhikrAppleML/NawahAcousticScorer.swift`: fp32 decoder + exported additive
  joiner (`nawah_joiner.bin`), exact TDT forward scoring, exact repetition-count scoring,
  batched candidate scoring, cyclic loop Viterbi, exact Viterbi alignment, acoustic null.
- `NawahCoreMLTranscriber.transcribeDetailed`: keeps encoder frames, token IDs, token
  pieces, and emission frames.
- Harness: `acoustic_fixture_eval.swift`, `acoustic_pipeline_cases.json`, local
  transcript-token→frame probes, `acoustic-noise-check.py`.
- `build.sh` now bundles `Decoder_fp32.mlmodelc`, `tokenizer_bpe1024.json`, and
  `nawah_joiner.bin` for eval/future verification use.

Validation after the final edits:
- `swift test`: 204/204 DhikrCore + 4/4 DhikrAudioMac passing.
- Corpus: 33/33 open-set and 33/33 closed-set.
- `./build.sh`: passes Mach-O SDK guard and bundles the acoustic artifacts.
- Fixture parity vs Python ONNX oracle, tolerance 0.25 nats: greedy error −0.0026,
  correct custom x2 −0.0024, false rotation x2 −0.0024, subhanallah x2 −0.0028;
  surface-contract assertions pass.
- Real scoreboard now includes 22-59-08Z (16 recordings, truth still unverified):
  blocks 31.4 (31–32) vs 24 expected, spurious reps 29.8 (20–34), counts in range
  6.6 (5–8) of 16. This is evidence preservation, not a production regression fix.

Measured acoustic evidence:
- 22-53 Nasir: canonical x2 beats hasbunallah x2 by 17.8/46.2 nats on segments 0/1
  and beats the rotated miner label by 6.3/21.4. Noise-seed ranges remain decisive.
- 22-44: bare subhan beats bukhari by roughly 26–42 nats on return segments; bukhari
  beats bare subhan by 8.7–11.0 on its true compound segment. Exact count inference
  is stable across noise seeds.
- 06-45: dropped salawat fits strongly (plain x1 −14.3 segment 0 / −4.6 segment 1,
  negative istighfar much worse). Tahlil loop count is exactly 7 across seeds and beats
  istighfar x7 by 113–126 nats.
- 22-59: custom istighfar-ghafur beats the false rotation decisively on clean/degraded
  segments, but segment 0 still demonstrates the unresolved partial-entry/count problem.
- 21-14 local minimal pairs: the allahuakbar proposal is better explained as
  `الله غفور` by 6.5 and 7.9 nats on segments 5/6, near tie 0.5 on segment 12.
- 08-47 tahlil-vs-`هو` local probes prefer `الله` by 2–6 nats, but the user has not
  verified what was recited; treat this gate as unresolved, not failed.
- Composite 03-27 remains structural: whole-composite hypotheses fit forced-cap halves
  extremely poorly; this is not evidence that acoustic verification fails.

Performance:
- Vectorized Accelerate/vForce softmax reduced exact scoring substantially. On 22-59,
  exact batches of 6 configured candidates plus the acoustic null cost 23.6–31.3 ms per
  segment; exact loop batches for 2 phrases cost 21.9–32.5 ms.
- Longer segments/hypotheses still exceed the nominal ≤30 ms target (salawat/Nasir batches
  roughly 45–92 ms for 4–8 candidates). Cost is promising but not uniformly proven.

Go/no-go judgment: conditional, not a clean go. The scorer is numerically correct and the
core acoustic-discrimination thesis is strongly validated. However Phase 1 must not move
to production yet because whole-segment coverage comparison is still missing: raw exact LL,
raw cyclic wrap scores, and the acoustic null each fail in different partial-coverage cases.
Before Phase 2, implement one comparable coverage framework that combines exact forward
scores, repetition-count selection, Viterbi localization, unexplained-audio penalty, and
partial entry/exit.

## User-verified Nasir/arshi switch test (2026-11-29T01-43-41Z)

The user listened to the recording and verified the intended sequence: Nasir 9,
hasbiyallahu-arshi 5, Nasir 6 (20 repetitions, 3 blocks). The Nasir phrase was still not
saved in the user library. The recording and verified truth are copied into the external
eval-set. Original replay: initial Nasir 9/9 repetitions captured but split as
hasbunallah 2 + discovery 7; arshi 4/5 captured as arshi 3 + false discovery 1; return
Nasir 5/6 captured as hasbunallah 3 + discovery 2. Thus about 18/20 repetition events
were represented, but only 12/20 under the intended identity and the block sequence was
6 instead of 3. Noise-seed scoreboard: blocks 4–6/3, discovered 7–12/15, arshi 3–4/5,
spurious hasbunallah 2–7. Rotation canonicalization improved recurrence/continuity, but
the hasbunallah split, blurred-arshi false discovery, startup-silence damage, and noise
instability remain. Acoustic probes strongly distinguish Nasir from the miner label and
arshi from Nasir, reinforcing the Phase 1 thesis.

## Coverage-aware selector implementation (2026-11-29)

Phase 1 now has its first usable whole-segment comparison primitive. `AcousticCoverageSelector`
is pure DhikrCore and unit-tested; `AcousticVerifier.coverageMatchedLoopScore` exposes it
through the Swift scorer. The policy is deliberately conservative: exact forward acoustic fit
remains primary, counts more than 15 nats below the acoustic best are rejected, and only then
does the greedy token mass choose the nearest plausible repetition count. This controls
short-phrase length bias without letting noisy token counts force impossible overcounts.

Measured results after integration into the acoustic harness:
- 22-59 custom vs false rotation: correct on segments 1–4 (+6.9, +23.4, +3.8, +29.8),
  wrong only on startup-damaged segment 0 (−2.4); aggregate strongly correct. Seed 1 keeps
  the same signs and similar margins.
- 22-53 Nasir vs hasbunallah: +20.2/+46.2 on segments 0/1; seed +22.7/+44.0.
- 22-44 subhan vs bukhari: correct ownership on every segment; bare-subhan margins +22.9
  to +42.7, true bukhari segment margin −20.1 (bukhari correctly wins), stable on seed 1.
- User-verified 01-43 Nasir/arshi/Nasir recording: canonical Nasir beats the garbled miner
  label on every clean Nasir segment and in aggregate; only startup-damaged segment 0 fails.
  Arshi is correctly preferred in its section.

Negative result: unconstrained cyclic free entry/exit is too permissive for decisions even
when wrap 0 is excluded. It remains useful diagnostic evidence, but partial/rotation handling
must be candidate-construction metadata, not a free-for-all decision grammar.

Validation after the selector: 208/208 DhikrCore tests + 4/4 DhikrAudioMac tests passed,
corpus 33/33, and the acoustic fixture still passed. Phase 2 implementation plan is in
`docs/superpowers/plans/2026-11-29-phase2-acoustic-verification.md`.

## Phase 2 verify-before-commit: first end-to-end evidence (2026-11-29)

The production seam exists now: `FreeformDetectionPipeline.ingestFinalVerified` takes an
async verifier closure that receives the proposed decode and returns rejected dhikr ids.
Rejected intervals are filtered before commitment AND removed from explained coverage, so
their text becomes miner residual — tested in `AcousticVerificationSeamTests` (5 tests).
The sync `ingestFinal` path is behaviorally unchanged.

The verdict rule is the acoustic-null margin at coverage-matched count: exact loop score
of the candidate at the coverage-selected repetition count minus the blank-only null over
the same segment. Rejection-only gate (threshold 0): interpretations that explain the audio
worse than blanking through it are rejected; weak positive evidence never rejects. The rule
is noise-stable: theft margins -6..-14 across ±1-LSB seeds, correct accepts positive.

Measured end-to-end with PIPELINE_ACOUSTIC_ENFORCE=1 (library forms only; discoveries
unverified in this slice):
- 22-53 (Nasir theft): TRANSFORMATIVE. hasbunallah rejected at the first segment; the miner
  immediately discovered the canonical correctly-rotated unit
  `حسبي الله ونعم الوكيل نعم المولي ونعم النسير`, ending with ONE block of 5 (baseline:
  hasbunallah 5 + rotated fragment, split).
- 22-59 (false rotation): TRANSFORMATIVE. Theft rejected on every degraded segment, the
  false rotation is never even born, one clean custom block of 4 (baseline: 4 alternating
  custom/false-discovery blocks).
- 22-44: no regression (identical output). The absorption problem is NOT fixed by this
  slice — it is an engine block-structure behavior, not a match-verification one.
- 0143 (verified Nasir 9 / arshi 5 / Nasir 6): first Nasir section is clean — one discovery
  unit, no theft split. Two known costs: (1) blurred fast arshi is false-rejected at the
  segment level (exact-order scoring brittleness + user-variant pronunciation `العش`/`عليك`
  vs canonical `العرش`/`عليه`); (2) return-section hasbunallah at +19 null-margin is accepted
  — genuinely ambiguous audio where articulation drifted toward `حسبنا`; count is unaffected.
- Rejecting DISCOVERED forms was tried and reverted: it does not improve labels, it spawns
  overlapping garbage re-discoveries. Discovery verification needs the aggregate slice.

Open problems for the next slice:
1. Long-phrase brittleness: exact-order loop scoring of blurred fast long forms (arshi)
   scores worse than null even when correct. Either the scorer needs deletion tolerance or
   verification needs user-variant consensus surfaces. False rejection cost is identity
   fragmentation, not count loss (residual re-mines).
2. Aggregate evidence: per-segment verdicts should aggregate across occurrences before
   deciding a repeated interpretation's fate; one startup-damaged segment must not dominate.
3. Production wiring (RecognitionEvent carrying detailed transcription, async ingest
   ordering in SessionController, scorer in app bundle) is NOT done — per the plan, the
   validation gate must pass first.

Noise-seed end-to-end stability of enforce mode (orig + 2 × ±1-LSB seeds):
- 22-53: baseline is consistently bad across all seeds (2 blocks, hasbunallah 5 + fragment).
  Enforced is PERFECTLY stable across all seeds: 1 block, canonical Nasir discovery 5,
  identical discovery id/hash on every seed — the miner finds the same correctly-rotated
  unit regardless of noise. This is the stability property the whole project aimed at.
- 22-59: enforcement exposes a count-coverage gap. On degraded segments the text proposer
  only offers the WRONG library form (istighfar-plain); verification correctly rejects it,
  but the correct custom form is never proposed because the blur exceeds fuzzy thresholds,
  and the residual cannot be mined (custom is a known library form, suppressed). Enforced
  counts drop (orig custom 8→4) even though acoustics proves the custom DOES fit those
  segments (+8..+33). Lesson: binary accept/reject verification is insufficient — the next
  slice needs substitution (when theft is rejected, acoustically test alternative library
  forms and substitute the best positive one at the same positions) or acoustic-assisted
  proposal expansion.

Validation after the seam: 227/227 DhikrCore tests + 4/4 DhikrAudioMac, corpus 33/33.
All work remains uncommitted.

Substitution verdicts (implemented 2026-11-29, measured same day):
- Pipeline: AcousticVerdict enum (accept/reject/substitute) + ingestFinalVerifiedFull;
  substituted intervals commit as the substitute dhikr at the SAME positions (the propose
  stage located the repetitions correctly even when it misnamed them). Seam tests 6/6.
- Harness: on rejection, all other library forms are scored coverage-matched;
  substitution fires only if exactly one alternative is positive AND beats the rejected
  score by >= 8 nats AND leads the runner-up by >= 3 nats.
- Measured outcome — substitution is SAFE but fired NOWHERE:
  - 22-53: hasbunallah rejected (-6.3), best alternative alhamdulillah -6.5 (negative)
    → no substitution → residual → canonical Nasir discovery count 5 in ONE block.
    The discovery path is unharmed.
  - 22-44: perfect control — subhan accepted +8.5..+19.7 everywhere, bukhari-compound
    accepted +19.1 on its true segment.
  - 22-59: substitution cannot fire because THE CORRECT CUSTOM COMPOUND ITSELF scores
    negative on degraded segments. Best alternatives are short forms at -1.8..-7.0.
    Everything rejects → residual mines garbled discoveries (e.g.
    استغفر الله العظيم الا الله غفور) which then match subsequent segments UNVERIFIED
    and steal them from the correct library form.
- THE BINDING CONSTRAINT IS NOW EXACTLY IDENTIFIED: exact-loop whole-segment scoring is
  brittle for long blurred phrases (the same arshi problem from Phase 1). Loop tiling
  forces the candidate to explain the entire segment as repetitions of itself; a blurred
  fast long phrase accumulates enough per-frame error to score worse than the blank null,
  even when it is the truth. Prefix forms of the true compound correctly reject (they
  genuinely cannot tile the segment), but the true long form cannot accept either.
  Neither verification nor substitution can credit correct long forms on degraded audio
  until scoring is localized per-occurrence instead of tiling whole segments.
- NEXT SLICE (highest leverage, everything downstream is blocked on it): per-occurrence
  localized acoustic scoring — use Viterbi alignment to find each occurrence's frame
  span, score occurrences individually, and aggregate coverage as sum-of-parts with
  explicit unexplained-gap cost, rather than forcing a single loop to tile the segment.
  This directly addresses: fast blurred arshi false-rejection, 22-59 custom verification,
  forced-cap partial entry/exit, and eventually verification of discovered forms.
