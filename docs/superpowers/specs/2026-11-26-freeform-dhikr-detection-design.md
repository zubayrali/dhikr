# Free-form dhikr auto-detection — design spec

Date: 2026-11-26
Status: approved by user (design-level), pending implementation plan
Mission source: AGENTS.md "NEXT MISSION: free-form dhikr auto-detection", extensively
amended by user discussion and an external adversarial review (both folded in below).

---

## 1. Product intent (user-approved decisions)

Free-form mode is a second session type alongside the untouched guided flow:

- **ENTRY**: one-tap "free listen" session — mic opens with no dhikr chosen. The
  guided picker/sets (33/33/34 etc.) remain unchanged as a separate flow.
- **FLOW**: the session follows the recitation. Multiple adhkar in one sitting become
  per-dhikr count blocks within a single session — including switches WITHOUT pauses
  (a single audio segment can straddle two adhkar).
- **COUNTS**: open-ended, no targets. Nudge feedback (haptic+sound) at culturally
  meaningful numbers (33/100). Session ends only manually.
- **FEEDBACK**: count-first-label-later, AMENDED by the cold-start gate (below).
  Within an open block, counting is fully live per-repetition.
- **PAUSE**: sentinel-only — the mic never closes mid-session; silence reduces the
  pipeline to VAD-only cost; speech auto-resumes full processing. The orange dot is
  the honest indicator. No auto-end, no auto-pause machinery.
- **SCOPE**: closed-set detection against an expanded built-in adhkar library
  (30–50+ phrases, up from today's 9), architected so user-added custom phrases are
  pure data later. Custom-entry UI is OUT of scope for this mission.
- Quran recitation and background lectures are explicit NEGATIVE cases: they must
  open zero blocks. The app cannot count Quranic recitation — correct for a tasbih
  counter.

## 2. External review — what it changed

An independent adversarial review audited the existing implementation and attacked
the initial detection design (greedy per-position unified scan, naive
longest-match-wins). Its load-bearing claims were verified against the real code
before acceptance:

**Verified experimentally (matching layer):**

```
straddle text:  سبحانالله + العمدلله   (subhanallah → alhamdulillah, one ح→ع blur)
short needle (subhanallah):        dist=0  consumed=9   sim=1.00   ← correct
long needle (subhanallah-alazim):  dist=2  consumed=13  sim=0.87   ← eats 4 chars of next dhikr
long needle on CLEAN straddle:     dist=3  consumed=13             ← steals even with ZERO noise
compound: one rep of سبحان الله وبحمده سبحان الله العظيم contains exactly 2 atomic
subhanallah matches (1 exact, 1 fuzzy 0.89) → atomics+compounds coexisting naively
double-counts by construction.
```

Consequences, all accepted into this design:

1. **Greedy per-position commit is dead.** A committed weak match consumes text out
   from under a stronger overlapping interpretation and cannot use rhythm evidence
   (it hasn't been produced yet). Decode must be global per segment.
2. **Naive longest-match-wins is dead** — it corrupts counts even on perfect
   transcription (dist=3 theft on clean straddle). Replaced by suffix-verified
   longest-match.
3. **Pure count-first-from-rep-1 is provably incompatible with never-hallucinate**:
   casual Arabic and Quran contain EXACT matches (similarity 1.0) that no threshold
   can reject. User consciously accepted the amendment: blocks OPEN only after the
   2nd rhythmically-adjacent rep (committing count=2 atomically, never a visible
   1-then-correction), except long distinctive phrases. Within an open block,
   counting is fully live.
4. Compound adhkar need containment-aware counting (rep unit = compound, never its
   atomic pieces).

**Verified by inspection (implementation audit — Phase 0 inputs):** standalone hamza
`ء` never stripped in Normalize; `resolveSet` corrupts hyphenated single-dhikr ids
(`single-subhanallah-wabihamdih-100` → `subhanallah`); `finalize` re-logs full counts
on every End→Resume cycle (DayLog inflation); `run-corpus.sh` never exits non-zero.

## 3. Phase 0 — foundation fixes (hard prerequisite)

Free-form sessions are long (sentinel-only, manual end) and hit every long-session
bug. Before ANY detection work:

1. `autoreleasepool` around every CoreML prediction in `NawahCoreMLTranscriber`
   (same IOSurface-leak crash AGENTS.md documents for Silero; fatal in hour-long
   sessions).
2. `NawahRecognizer` lifecycle: serialize start AND stop on `lifecycleChain`;
   synchronize `recorder`/`continuation`/`running`/`pendingDeviceUID` (lock or
   immutable per-session capture); flush tail inference BEFORE finishing the event
   stream so the user's final repetition counts.
3. Delta-logging watermark in SessionController/PersistedSession — End→Resume logs
   only `counts[i] - loggedCounts[i]`; no double-counting in DayLog.
4. Persist `dhikrIds` structurally in `PersistedSession` instead of string-splitting
   setId; keep backward compatibility with existing saves.
5. `LiveCountOverlay` zombie fix: failed final inferences must still retire their
   segment (emit empty transcript for that segmentID alongside the error, or carry
   segmentID on the error event).
6. `AudioCapture.performSwitch`: retry with backoff on rebuild failure, fall back to
   system default / surface error; fix `cfStringProperty` CF leak
   (`Unmanaged.takeRetainedValue`) and `mode` race.
7. `run-corpus.sh` exits non-zero when any case fails.
8. `SessionRecorder` becomes an explicit, visible toggle in the panel.
   USER-APPROVED DEFAULT: ON during personal beta (recordings are the accuracy
   workflow's fuel, single user) — hard rule: defaults OFF before any external
   install. Also fix JSONL hand-formatting (use JSONEncoder).
9. AGENTS.md drift corrections (portability claim, AVAudioEngine mention, test
   counts, universal binary, debounce timing, Silero input name, signing check).

Opportunistic minors (fold in if trivial): EnergyVAD dead ring buffer,
`visibility.log` debug write, reminders stale-reschedule.

## 4. Detection architecture (DhikrCore, pure logic)

Per segment, three deterministic, auditable, unit-testable stages:

### Stage 1 — Candidate extraction

Unified multi-needle scan over the compact transcript: every library form aligning
at every position within its length-aware budget emits a candidate span
`(start, end, dhikrId, form, dist, sim)`. No committing, no consumption — evidence
only.

Performance rewrite (required, not optional):
- UTF-16 scalars (`[UInt16]`) instead of `Character` (compact Arabic is pure BMP).
- Zero-allocation banded DP: two preallocated scratch rows, index-based slicing.
- Early-abandon inside alignment: if `min(curRow) > budget`, abort (~95% of
  non-matching positions die within a few rows).
- 2-gram / first-chars candidate index over library forms: ~100 forms prune to a
  handful per position.
- Matching never runs on `@MainActor`.

### Stage 2 — Global decode

Weighted interval scheduling over candidate spans: choose the non-overlapping
sequence maximizing `Σ (matchedLen × sim) − gapPenalty(unmatched chars) −
switchPenalty(dhikr changes)`. Deterministic; ties broken toward fewer switches,
then earlier start. This is what greedy could never do — all competitors are seen
before committing. Straddles solve themselves: attribution is per-position along
the winning path, so a segment half-istighfar half-salawat counts both correctly.

Parameters (gapPenalty, switchPenalty) are tuned against the harness corpora and
pinned in tests — not guessed.

### Stage 3 — Session state machine (`FreeformSessionEngine`, pure logic)

- **Cold-start gate (user-approved)**: first match for a dhikr goes to pending.
  A second rhythmically-adjacent match (unmatched gap small relative to form
  length; within a few seconds) opens the block, committing count=2 atomically.
  Exception: phrases with compact length ≥ 28 may open at k=1 when sim ≥ 0.88.
  Phrases with compact length < 7 are excluded from free-form detection entirely.
- **Suffix-verified longest-match**: an extension form (subhanallah-wabihamdih)
  beats its prefix (subhanallah) only if the suffix BEYOND the prefix independently
  aligns within the suffix's own length-aware budget. Kills cross-boundary theft
  even on clean text.
- **Active-block hysteresis**: once a block is open on an extension form, a
  bare-prefix match absorbs into it as a blurred repetition, unless 2–3 consecutive
  clean bare-prefix matches occur with no suffix residue. One blurred rep must never
  fragment a block or break a milestone.
- **Compound containment**: the library precomputes a containment graph (which
  compact forms contain which others as subsequences — derived, not hand-authored).
  Along the decode path, compounds always win over their atomic components; the rep
  unit is the compound, never its pieces. (Bukhari compound ×10 counts 10, never 20.)

## 5. Data model

- `FreeformSessionEngine`: ordered `blocks: [(id, dhikrId, count, labelState)]` plus
  derived `totalsByDhikr`. Returning to an earlier dhikr opens a NEW block; totals
  aggregate across blocks.
- **Milestones fire on per-dhikr CUMULATIVE crossings within the session** (33/100
  summed across that dhikr's blocks in this session). Blocks are timeline structure
  underneath; the emotionally meaningful number is "how much istighfar have I done
  in this sitting". Daily totals remain a separate, store-level concern.
- **LiveCountOverlay keyed by blockID, not dhikrId.** Volatile partials may only
  advance the ACTIVE block's count; they never open or switch blocks — final
  transcripts commit those transitions. This kills the tail-trim label-flip: a
  partial that saw "سبحان الله" missing its "وبحمده" tail does not create a phantom
  atomic block. Published counts remain monotonic; the live-counting invariants in
  AGENTS.md (monotonic published count, no retroactive count decrease) extend to
  free-form per-block.
- Persistence: tagged union `guided` / `freeform` in `PersistedSession` (crash-safe
  schema evolution, backward compatible). DayLog uses delta-logging per dhikr
  (depends on Phase 0 #3).
- Normalization: strip standalone hamza `ء`; verify every library phrase against
  ACTUAL Nawah transcription output (hamza/double-alef systematic variance should
  be normalization-handled where systematic, budget-absorbed where random).

## 6. Library expansion

30–50 phrases compiled from hisnul muslim morning/evening adhkar + common wirds.
Each entry verified against real Nawah output — the transcriber's systematic blur
becomes part of the effective match target (variants capture it where stable).
User-added phrases are the same `Dhikr` struct — detection treats them as pure data;
the entry UI is a later mission. Salawat-style variant canonicalization (multiple
forms → one dhikr id) unchanged.

## 7. Shell + UX

- Panel picker gains one **Start listening** button. Active free-form session shows:
  big count + label of the active block (provisional labels render with "…"),
  per-dhikr totals strip underneath, End control. No targets, no ring-fill;
  milestone nudges (haptic+sound) at cumulative 33/100.
- **Tap semantics**: tap increments the active block's dhikr (same pipeline as
  voice). Before any block opens, tap is DISABLED — a tap cannot attribute to a
  dhikr nothing has heard. (User may revisit; spec default as stated.)
- Sentinel behavior needs almost no new machinery: silence already means zero
  transcription cost. No auto-stop, no completion state, manual End only.
- **No correction UI** — no editing counts, no re-labeling. Conservative detection
  IS the correction mechanism; wrong attribution is accuracy work, not UI work.
- Guided flow untouched.

## 8. Validation harness (built alongside the core, not after)

`run-corpus.sh` exits non-zero (Phase 0), then five suites must pass:

1. **Negative/noise** — Arabic news & conversation (containing exact الحمد لله /
   سبحان الله mentions), Quran (Al-Fatiha, 21:87, Ayat al-Kursi), English speech,
   vocal music → ZERO blocks opened.
2. **No-pause straddle** — continuous subhanallah×10 → alhamdulillah×10 →
   allahuakbar×10, ~150ms gaps → 3 blocks in order, each within ±1, zero stray blocks.
3. **Prefix & compound** — subhanallahi-wabihamdih×10 (clean, -46dB, real mumbled);
   Bukhari compound ×10 counts 10 not 20; baqiyat ×10 counts 10 not 40 → zero
   fragmentation, zero double-count.
4. **Live-count** — zero monotonic decreases, zero label-flip count drops, median
   rep latency ≤ 2s after block open.
5. **Blind real recording** — the 474s quiet istighfar replay in free-form mode with
   no dhikr hint → one istighfar block, within ±2% of guided-mode count.

Synthetic generation follows the existing corpus tooling (trimmed-TTS concatenation
with exact boundaries). Negative corpora may use real recorded audio where TTS is
unrepresentative (Quran recitation, music).

## 9. Risk register

- **k=2 gate cost**: first feedback per new block delayed ~2-4s. Conscious,
  user-accepted trade-off.
- **Nawah blur is the ceiling**: detection can never exceed transcription quality.
  Hysteresis absorbs tail-blur; genuinely ambiguous audio stays ambiguous. The
  harness measures rather than wishes.
- **Decode complexity**: weighted interval scheduling is more moving parts than
  greedy — mitigated by purity, determinism, and fuzz-testing against the existing
  single-dhikr matcher as oracle on single-dhikr input.
- **Live-counting regression risk**: free-form must not regress guided-mode live
  counting (the baseline experience). The latency corpus keeps passing throughout.
- **Power**: sentinel sessions keep capture+VAD open indefinitely. Negligible on
  AC; measure and document battery cost on battery power before calling it done.

## 10. Explicit non-goals

- Custom user-added phrase entry UI (architecture-ready, later mission).
- Correction/editing UI for miscounts.
- Auto-detection inside guided sessions.
- Counting Quran recitation or truly unbounded (unknown-phrase) repetition.
- Multiplatform porting of any of this (per the Swift-native MVP-first pivot).
