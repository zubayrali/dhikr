# Phase 2 acoustic verify-before-commit implementation plan

> **For agentic workers:** implement test-first, in small vertical slices. Do not change production commit behavior until the shadow harness proves the decision rule on the real recordings and noise ranges.

**Goal:** use acoustic evidence to accept/reject text-proposed library matches before they commit, while preserving the existing text pipeline as the proposal stage.

**Architecture:** text decode remains a superset proposal mechanism. Acoustic verification runs after proposal but before committed ingestion/rolling-buffer residual attribution. A rejected interval becomes unexplained residual text, allowing the miner to see longer units instead of tails. The first production slice is closed-set fuzzy verification only; discovery verification is a later slice.

**Tech stack:** Swift 6, DhikrCore pure value/seam types, DhikrAppleML `NawahAcousticScorer`, CoreML encoder frames retained in `SegmentTranscription`, Accelerate-backed exact TDT scoring.

## Global constraints

- Never score compact normalized keys; construct valid spaced Arabic surface forms.
- Never use raw cyclic-wrap scores or raw local presence as commit evidence.
- Exact forward likelihood is primary; repetition count uses `AcousticCoverageSelector`.
- Compare candidates at matched acoustic/token coverage using `coverageMatchedLoopScore`.
- Preserve `swift test`, corpus 33/33 in both modes, and noise-range evaluation.
- Production behavior remains unchanged until shadow-mode evidence is explicit.

## Key design decisions already evidence-backed

1. **Free cyclic rotation is not the decision grammar.** It is too permissive and lets short rotations exploit partial fits. Rotation/partial handling belongs in candidate construction, guided by speech-onset/continuation metadata and the proposed text interval.
2. **The text decoder can remain a proposer.** It is acceptable for it to include a false short match initially. If acoustics reject that interval before ingest, the same text must become residual so the miner sees the full longer unit.
3. **Aggregate evidence matters.** One startup-damaged segment may prefer the wrong label; decisions for a repeated unit must aggregate across occurrences/segments instead of trusting one segment.

## Task 1: transcript interval → token/frame mapping

**Files:**
- Modify `Sources/DhikrCore/AcousticVerification.swift`
- Test `Tests/DhikrCoreTests/AcousticVerificationMappingTests.swift`

**Interfaces:**
- Produces `SegmentTranscription.tokenSpan(forCompactRange: Range<Int>) -> Range<Int>?`
- Produces `SegmentTranscription.frameSpan(forCompactRange: Range<Int>, marginFrames: Int) -> Range<Int>?`

Steps:
1. Write failing tests mapping compact positions across whitespace, `▁` word markers, multi-token words, and repeated occurrences.
2. Implement normalized-token-piece reconstruction in DhikrCore, replacing the temporary copy inside `eval/harness/pipeline_eval.swift`.
3. Verify exact equality with `SegmentTranscription.text` for fixture/real segments.
4. Update the harness local-probe code to use the shared implementation.

## Task 2: shadow verification in `pipeline_eval`

**Files:**
- Modify `eval/harness/pipeline_eval.swift`
- Create `eval/harness/acoustic_verification_cases.json`

**Interfaces:**
- Consumes `DetailedSegmentTranscriber` output and decoded `DecodedInterval` values.
- Produces lines `ACOUSTIC_VERIFY segment=N dhikr=... accept=... margin=... count=...`.

Steps:
1. For every decoded closed-set interval, map compact range → token range → encoder-frame span.
2. Score the matched library surface form against the next-best plausible alternatives at matched coverage.
3. Print shadow verdicts without changing pipeline behavior.
4. Required measurements:
   - Nasir stream: `hasbunallah` intervals rejected in favor of canonical Nasir.
   - bukhari return: bare `subhan` intervals accepted, bukhari rejected.
   - true bukhari compound: bukhari accepted.
   - 22-59 custom istighfar: false rotation rejected in aggregate.
   - arshi false-discovery regions: canonical arshi preferred.
5. Run original plus noise seeds. Signs must be stable; one startup-damaged segment may fail only if aggregate evidence is correct.

## Task 3: production verification seam (still closed-set only)

**Files:**
- Modify `Sources/DhikrCore/FreeformDetectionPipeline.swift`
- Modify `Sources/DhikrCore/AcousticVerification.swift`
- Modify `Sources/DhikrApp/SessionController.swift`
- Modify `Sources/DhikrApp/NawahRecognizer.swift`
- Modify `Sources/DhikrCore/Recognizer.swift` only if detailed transcription must be carried in events

**Interfaces:**
- `FreeformDetectionPipeline.ingestFinal(..., acousticVerdicts: [AcousticMatchVerdict])`
- `AcousticMatchVerdict` keyed by interval start/end/dhikrId/form.

Steps:
1. Add a verdict type and filtering tests in DhikrCore using synthetic intervals; no CoreML in unit tests.
2. Show that a rejected interval is removed from engine ingestion *and* omitted from explained coverage so it becomes miner residual.
3. Add an async preparation path at the recognizer/controller boundary that computes verdicts before calling `ingestFinal`.
4. Keep a synchronous unverified path for unit tests and fallback if acoustic artifacts are missing.
5. Put production enablement behind an explicit feature flag at first; default measurement/off until gates pass.

## Task 4: aggregate repeated evidence

**Files:**
- Modify `Sources/DhikrCore/AcousticVerification.swift`
- Modify verification call sites

Steps:
1. Add `AcousticEvidenceAccumulator` keyed by normalized candidate identity + library id.
2. Sum log-likelihood margins across independent occurrences/segments.
3. Do not reject a repeated interpretation permanently from one weak segment; aggregate before deciding.
4. Unit-test aggregation with synthetic margins, including one startup-damaged outlier.

## Task 5: validation gate

Required before enabling by default:
- `swift test` all passing.
- corpus 33/33 open-set and closed-set.
- verified 01-43 recording improves structurally: closer to Nasir 9 → arshi 5 → Nasir 6 in 3 blocks, with no hasbunallah theft.
- noise ranges improve as ranges, not one replay.
- 22-44 return block is no longer absorbed into bukhari.
- 22-59 false rotation is rejected in aggregate.
- no regression to 06-45 salawat acceptance or tahlil count.
