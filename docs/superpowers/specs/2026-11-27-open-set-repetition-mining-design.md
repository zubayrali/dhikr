# Open-Set Repetition Mining (Hybrid) — Design Spec & Implementation Plan

- **Date:** 2026-11-27
- **Status:** User-approved design; ready for implementation
- **Supersedes / Extends:** `docs/superpowers/specs/2026-11-26-freeform-dhikr-detection-design.md` and `research/HANDOFF-open-set-repetition-mining.md`
- **Target audience:** Implementing engineering agent (self-contained — read `AGENTS.md` first, then execute Phase 0 through Phase 5 in order)

---

## 1. Product Intent & Locked Decisions

Free-form listening today is closed-set: it only detects phrases already present in `DhikrLibrary.adhkar` (32 builtins + user-added `customAdhkar`). If a user recites an unlisted phrase (e.g., `رب زدني علما` × 100 or a Quranic dua like 21:87), free-form listening counts nothing.

All product decisions below are **locked by the user**:

1. **Product direction — Option C (Hybrid):**
   - Open-set repetition mining discovers repeating Arabic phrases live during free-form listening without relying on the library to confirm the pattern.
   - Discovered phrases count immediately during the session, displaying their extracted Arabic text.
   - Confirmed discoveries can flow back into `UserLibrary.customAdhkar` so future sessions get exact library matching, targets, routines, and clean transliteration.
2. **Library write-back — Explicit save:**
   - Nothing mutates `UserLibrary` silently.
   - Discovered blocks expose a `"Save to Library"` affordance that opens the pre-filled custom-dhikr editor (editable Arabic to clean ASR blur/add tashkeel, optional transliteration, default target 100).
   - Unsaved discovered counts are still logged to `DayLog` with a human-readable Arabic label so History never shows raw UUID/hash IDs.
3. **Quran-memorization policy — Count if genuinely repeated:**
   - **Never-hallucinate invariant remains #1:** normal, non-repetitive Quran recitation (e.g., Alafasy Fatiha + 21:87 + Ayat al-Kursi, 126s melodic tajwid), English speech, Arabic news, and casual conversation MUST open **zero** blocks.
   - The guard is strictly **repetition structure**, not a Quran blocklist: if a user intentionally repeats the exact same Quranic verse or dua back-to-back (memorization, or reciting 21:87 / `رب زدني علما` as dhikr), open-set discovery counts it.
4. **Architecture — Approach 1 (Rolling-Window Residual Miner + Session-Local Needle Promotion):**
   - The existing closed-set pipeline (`CandidateExtractor` → `SuffixVerifier` → `FreeformDecoder` → `FreeformSessionEngine`) remains primary and untouched as the regression baseline, controlled by an ablation switch (`PIPELINE_OPENSET=0|1`).
   - Unmatched text — plus full segments when closed-set coverage is low — feeds a rolling word-bounded transcript buffer across VAD segment boundaries.
   - Once `RepetitionMiner` gates a repeating pattern, it is promoted into an **ephemeral session-local `Dhikr`** and injected into the session's `CandidateExtractor` + `FreeformSessionEngine`. From that instant forward, live partial counting, tap fallback, straddle switching back to library adhkar, hysteresis, and 33/100 milestones run through the exact same battle-tested machinery.
5. **Git strategy — Commit rewrite first:**
   - The working tree currently contains the completed, uncommitted native-window rewrite (Phases 1–6, verified 2026-11-27).
   - **Phase 0 MUST commit that rewrite cleanly on `main` BEFORE creating or modifying any open-set code**, so diffs remain cleanly separated.

---

## 2. Hard Invariants (Do Not Regress)

Inherited from `AGENTS.md` — verify after every phase:

- `swift test`: all 108 existing tests + all new tests pass.
- `./eval/harness/run-corpus.sh`: all 20 existing gates MUST pass with **both** `PIPELINE_OPENSET=0` and `PIPELINE_OPENSET=1`, plus all new open-set positive and negative gates.
- `./build.sh`: universal binary (`arm64` + `x86_64`), both slices `minos 14.0` and `sdk >= 26` (currently `27.2`), signed with `"Dhikr Development"` (never ad-hoc).
- Never reintroduce `AVAudioEngine`, never remove `build.sh` linker/vtool guards, never remove `autoreleasepool` around CoreML predictions, never let partial transcripts enter `SessionEngine` or open/switch freeform blocks.
- Pure-logic files in `Sources/DhikrCore/` (`RollingTranscriptBuffer.swift`, `RepetitionMiner.swift`, `FreeformDetectionPipeline.swift`, `FreeformSessionEngine.swift`, `DhikrLibrary.swift`, `DhikrStore.swift`) MUST NOT import `AppKit`, `SwiftUI`, `AVFoundation`, or `CoreML`. Note that `eval/harness/build.sh` automatically compiles every `Sources/DhikrCore/*.swift` file into `pipeline_eval` with `-O`.
- Native popover invariants (`AGENTS.md`): `AmbientPanel` is a real `NSPopover`, uses `OverlayScrollView` and `PopoverGlassCard`, never reintroduces opaque card fills or `PanelSurface`.
- Non-Arabic litanies caveat: Nawah-60M is Arabic-specialized; non-Arabic phrases transcribe as Arabic-script phonetic approximations. Periodicity may still detect them, but extracted display text will be Arabic script. Do not attempt multi-language ASR in this mission.

---

## 3. Architecture & Component Contracts

### 3.1 `RollingTranscriptBuffer` (`Sources/DhikrCore/RollingTranscriptBuffer.swift`)

Bridges VAD segment boundaries (including 14s forced caps and pauses where each segment holds only 1 repetition) while preserving word boundaries for clean display extraction.

**Data model:**
- Maintains an ordered list of normalized words (`[WordSpan]`), a flat compact UTF-16 scalar buffer (`[UInt16]`, spaces removed), and parallel per-scalar segment timestamps (`[TimeInterval]`) and segment IDs (`[Int]`).
- Each `WordSpan` records:
  - `word: String` (single space-delimited token from `ArabicNormalize.normalize`)
  - `compactStart: Int` (inclusive UTF-16 offset in compact buffer)
  - `compactEnd: Int` (exclusive UTF-16 offset in compact buffer)
  - `time: TimeInterval` (segment wall-clock timestamp)
  - `segmentIndex: Int` (monotonic counter incremented per appended segment)
- **Window bounds (defaults, tunable in Phase 3):**
  - `maxCompactChars = 600` (~40–60s of continuous Arabic recitation)
  - `maxAgeSeconds: TimeInterval = 45.0`
  - Eviction removes oldest complete `WordSpan`s (shifting `compactStart`/`compactEnd` and slicing parallel arrays) whenever either bound is exceeded.
- **Operations:**
  - `append(normalizedText: String, at time: TimeInterval)` — splits on spaces, skips empty tokens, appends words and compact scalars, enforces window bounds.
  - `drainPrefix(upToCompactOffset offset: Int)` — removes all words with `compactStart < offset` (used after a discovered phrase commits its initial `k` reps so those reps cannot double-count).
  - `reset()` — clears all state (used when a library block is actively matching at high coverage).
  - `displayText(compactRange: Range<Int>) -> String` — joins the `WordSpan.word` tokens overlapping `compactRange` (snapping to the nearest word boundaries) into readable spaced Arabic.

**What enters the buffer (residual + low-coverage handoff):**
Given a final segment transcript `rawText` (normalized to `normText`, compact length `N`) and the closed-set decoded path `libraryPath`:
- Compute `coveredChars = libraryPath.reduce(0) { $0 + ($1.end - $1.start) }` and `coverage = N > 0 ? Double(coveredChars) / Double(N) : 0`.
- Case A — **High library coverage** (`coverage >= 0.60` and `freeformEngine.activeBlockId` is a library block or just opened/incremented):
  - Any single contiguous uncovered gap of length `>= 7` compact chars (e.g., a mid-segment straddle where the user switches from `subhanallah` to an unknown phrase) is appended to `RollingTranscriptBuffer`.
  - If there is no such trailing uncovered gap, call `buffer.reset()` so old noise does not linger across library blocks.
- Case B — **Low library coverage** (`coverage < 0.60`, or no library block is open yet):
  - Append the **full** `normText` to `RollingTranscriptBuffer`.
  - **Why:** if the user recites an unknown super-phrase containing a library substring (e.g., `سبحان الله عدد ما خلق في السماء`, where `سبحان الله` alone is 9 of 26 chars = 35% coverage), feeding only the uncovered tail would shred the phrase. Feeding the full segment lets `RepetitionMiner` discover the intact super-phrase.

### 3.2 `RepetitionMiner` (`Sources/DhikrCore/RepetitionMiner.swift`)

Pure, deterministic, stateless function over a `RollingTranscriptBuffer` snapshot + existing known compact forms.

**Output struct:**
```swift
public struct DiscoveredPattern: Equatable, Sendable {
    public let id: String               // "discovered-<8-char FNV-1a hex of compact consensus>"
    public let arabic: String           // spaced Arabic medoid snapped to word boundaries
    public let compact: String          // ArabicNormalize.compact(arabic)
    public let occurrences: [Range<Int>] // non-overlapping compact ranges in buffer
    public let consumedUpTo: Int        // end offset of last occurrence in buffer
    public let averageSimilarity: Double
}
```

**Configuration (`RepetitionMiner.Config`, starting defaults — pinned against corpus in Phase 3):**
- `minCompactLength = 8` (covers `رب زدني علما` = 10 chars while rejecting short filler words)
- `maxCompactLength = 80` (fits well within the 14s VAD segment cap)
- `maxWordsPerTemplate = 12`
- `shortPhraseThreshold = 24` (compact chars below which `k >= 3` is required)
- `minRepsShort = 3` (for `compactLen < 24` — explicitly defeats Fatiha 1:1/1:3 `الرحمن الرحيم` = 12 chars appearing twice)
- `minRepsLong = 2` (for `compactLen >= 24` — e.g., 21:87 = 32 chars)
- `discoveryBaseSimilarity = 0.80` (stricter than post-discovery `0.75` to prevent accidental prose self-alignment)
- `maxInterRepGapRatio = 0.50` (inter-occurrence gap `<= max(4, Int(Double(len) * 0.50))` compact chars)
- `maxInterRepTimeGap: TimeInterval = 6.0` (wall-clock seconds between consecutive occurrences across segments; allows calm breathing/1.5s pauses while blocking distant refrains >10s apart)
- `minDistinctCharacters = 4` (entropy guard against Nawah stutter/hallucination loops like `اااااا` or `هوهوهو`)
- `minSpanCoverage = 0.65` (total matched chars / `(last.end - first.start)` across the repeating run)

**Algorithm (runs in single-digit ms on a 600-char buffer in release):**

1. **Candidate template enumeration (word-boundary anchored):**
   - For every word index `w` in `0..<buffer.words.count` and every `spanWords` in `1...min(maxWordsPerTemplate, buffer.words.count - w)`:
     - Let `start = buffer.words[w].compactStart`, `end = buffer.words[w + spanWords - 1].compactEnd`, `len = end - start`.
     - Skip if `len < minCompactLength` or `len > maxCompactLength`.
     - Deduplicate by compact scalar slice (`[UInt16]`).
     - **Entropy guard:** skip if distinct UTF-16 scalar count `< minDistinctCharacters`.
2. **Bigram-frequency pre-filter:**
   - Precompute a frequency table of all 2-grams (`UInt32(s[i]) << 16 | UInt32(s[i+1])`) in `buffer.scalars`.
   - For a candidate template `T` needing `requiredK` occurrences (`len < shortPhraseThreshold ? minRepsShort : minRepsLong`), count how many positions in `buffer.scalars` match `T`'s opening bigram within `<= 1` substitution (same 1-mismatch tolerance as `CandidateExtractor.resolveNeedles`). If count `< requiredK`, skip `T` immediately without running DP.
3. **Sequential fuzzy self-alignment:**
   - Compute `budget = DhikrMatcher.maxDistance(forTargetLength: T.count, baseSimilarity: config.discoveryBaseSimilarity)`.
   - Scan `buffer.scalars` left-to-right using `CandidateExtractor.alignAtStart` (reusing a single preallocated scratch buffer of size `2 * (maxCompactLength + 1)` — zero allocation in the inner loop).
   - Collect all non-overlapping matches `(range, dist, sim)` where `dist <= budget`.
4. **Rhythmically-adjacent run extraction:**
   - Partition matches into contiguous runs where each consecutive pair `(prev, next)` satisfies:
     - `next.start - prev.end <= max(4, Int(Double(T.count) * config.maxInterRepGapRatio))`
     - `buffer.time(at: next.start) - buffer.time(at: prev.end - 1) <= config.maxInterRepTimeGap`
   - Keep the best run with `run.count >= requiredK` AND `spanCoverage >= config.minSpanCoverage`.
5. **Library no-rediscovery check:**
   - Compare `T` against every compact form `L` already in `knownCompactForms` (builtin + custom + already-promoted ephemeral forms).
   - If `T` aligns to `L` within `DhikrMatcher.maxDistance(forTargetLength: max(T.count, L.count))` AND length ratio `Double(T.count) / Double(L.count)` is in `0.75...1.33`, reject `T` (it is already a known phrase, not a new discovery).
   - Note: if `T` is `> 1.33×` longer than `L` (e.g., `سبحان الله عدد ما خلق في السماء` vs `سبحان الله`), `T` is a genuine super-phrase and **survives**!
6. **Anti-harmonic & winner selection:**
   - Across all surviving candidate patterns, reject any candidate `T` whose compact text can be covered by `>= 2` adjacent fuzzy occurrences of another surviving shorter candidate `U` (where `U.occurrences` covers at least 80% of `T`'s total run span). This guarantees fundamental period `A` beats `AA`, while genuine `AB` compounds survive because neither `A` nor `B` repeats adjacently.
   - Among remaining non-harmonic survivors, pick the winner maximizing:
     - `totalMatchedChars * averageSimilarity` (tie-break: higher occurrence count, then shorter length, then earlier start — 100% deterministic).
7. **Medoid consensus label extraction:**
   - For each occurrence range `r` in the winning run, extract its word-snapped spaced Arabic string `s_i = buffer.displayText(compactRange: r)` and compact form `c_i`.
   - Pick the **medoid** `s_m` minimizing `Σ_j editDistance(c_m, c_j)` (tie-breaking toward occurrence whose compact length is closest to median length, then clean exact word boundary alignment at start/end, then latest occurrence).
   - Compute deterministic ID: `"discovered-\(fnv1a32Hex(c_m))"`.

### 3.3 `FreeformDetectionPipeline` (`Sources/DhikrCore/FreeformDetectionPipeline.swift`)

Unifies closed-set detection + open-set mining + session engine in one testable pure-Swift coordinator used by BOTH `SessionController` and `pipeline_eval`.

**Public interface:**
```swift
public final class FreeformDetectionPipeline {
    public struct IngestResult: Equatable, Sendable {
        public let decodedPath: [DecodedInterval]
        public let newlyDiscovered: DiscoveredPattern?
        public let hadActivity: Bool
    }

    public let engine: FreeformSessionEngine
    public private(set) var discoveredAdhkar: [String: Dhikr]
    public var openSetEnabled: Bool

    public init(
        libraryAdhkar: [Dhikr],
        restoring blocks: [FreeformBlock] = [],
        openSetEnabled: Bool = true,
        minerConfig: RepetitionMiner.Config = .default
    )

    public func ingestFinal(text: String, at time: TimeInterval) -> IngestResult
    public func volatileActiveReps(inPartial text: String) -> Int
    public func tap() -> Bool
    public func promoteDiscovered(from discoveredId: String, to savedDhikr: Dhikr)
    public func displayArabic(for dhikrId: String) -> String?
    public func displayLabel(for dhikrId: String) -> String
    public func isDiscovered(_ dhikrId: String) -> Bool
}
```

**Exact `ingestFinal(text:at:)` sequence:**
1. Normalize `norm = ArabicNormalize.normalize(text)` and `compact = ArabicNormalize.compact(text)`, UTF-16 `scalars = Array(compact.utf16)`.
2. Run closed-set stage over current needles (`libraryAdhkar + discoveredAdhkar.values`):
   - `candidates = extractor.extract(compactTranscript: scalars)`
   - `candidates = SuffixVerifier.filter(candidates: candidates, transcript: scalars, relations: prefixRelations)`
   - `path = FreeformDecoder.decode(candidates: candidates)`
3. Feed `engine.ingestFinal(intervals: path, at: time)`.
4. If `!openSetEnabled`, return `IngestResult(decodedPath: path, newlyDiscovered: nil, hadActivity: !path.isEmpty)`.
5. Update `RollingTranscriptBuffer` using the Section 3.1 coverage rule:
   - Compute `coverage` of `path` over `scalars.count`.
   - If `coverage < 0.60` or `engine.activeBlockId == nil`: append full `norm` at `time`.
   - Else: append any uncovered spans (`>= 7` compact chars) mapped back to normalized words; if none, `buffer.reset()`.
6. Run `RepetitionMiner.mine(buffer: buffer, knownCompactForms: allKnownCompactForms, config: minerConfig)`:
   - If `nil`: return `IngestResult(decodedPath: path, newlyDiscovered: nil, hadActivity: !path.isEmpty)`.
   - If `pattern` discovered:
     a. Create ephemeral `Dhikr(id: pattern.id, arabic: pattern.arabic, transliteration: "", defaultTarget: 100, origin: .discovered)`.
     b. Insert into `discoveredAdhkar[pattern.id] = ephemeral` and rebuild `extractor` + `prefixRelations` + `engine` prefix map with `libraryAdhkar + Array(discoveredAdhkar.values)`.
     c. Call `engine.clearPending()` (clears any uncommitted library prefix match from the consumed span).
     d. Call `engine.openDiscoveredBlock(dhikrId: pattern.id, initialCount: pattern.occurrences.count)` (atomic `0 → k`, triggers 33/100 milestones if applicable).
     e. Call `buffer.drainPrefix(upToCompactOffset: pattern.consumedUpTo)`.
     f. Return `IngestResult(decodedPath: path, newlyDiscovered: pattern, hadActivity: true)`.

**Volatile partials (`volatileActiveReps(inPartial:)`):**
- Runs the same `extract → suffixFilter → decode` over `extractor` (which already includes promoted ephemeral needles!).
- Counts intervals matching `engine.activeBlock.dhikrId`.
- **Invariant preserved:** partials NEVER touch `RollingTranscriptBuffer`, NEVER run `RepetitionMiner`, and NEVER open or switch blocks.

**`FreeformSessionEngine` targeted additions (`Sources/DhikrCore/FreeformSessionEngine.swift`):**
- `public func openDiscoveredBlock(dhikrId: String, initialCount: Int)` — opens a committed block atomically with `initialCount` (same internal path as `openBlock`, firing milestones).
- `public func clearPending()` — clears `pending = nil`.
- `public func updatePrefixRelations(adhkar: [Dhikr])` — updates `atomicPrefixes` when a new ephemeral or saved dhikr joins mid-session (so suffix-verified hysteresis works if a discovered super-phrase extends a library prefix).
- `public func migrateBlock(from oldId: String, to newId: String)` — rewrites `dhikrId` on all matching blocks in `blocks` and transfers `milestonesFired[oldId]` to `milestonesFired[newId]` without losing counts or re-firing already-crossed milestones.

### 3.4 Backward-Compatible Persistence (`DhikrLibrary.swift`, `DhikrStore.swift`)

All new Codable fields MUST be **optional** so every existing `user-library.json`, `unfinished-session.json`, and `day-YYYY-MM-DD.json` decodes with zero migration risk:

1. **`DhikrOrigin` & `Dhikr.origin`** (`Sources/DhikrCore/DhikrLibrary.swift`):
   ```swift
   public enum DhikrOrigin: String, Sendable, Equatable, Codable {
       case builtin
       case custom
       case discovered
   }
   ```
   - Add `public let origin: DhikrOrigin?` to `Dhikr` (default `nil` in `init`; existing builtins can remain `nil` or `.builtin` — treat `nil` as `.builtin` for builtin IDs and `.custom` in `userLibrary.customAdhkar`).
2. **`FreeformBlock.discoveredArabic`** (`Sources/DhikrCore/DhikrStore.swift`):
   - Add `public var discoveredArabic: String? = nil` to `FreeformBlock`.
   - On `FreeformDetectionPipeline(libraryAdhkar:restoring:)`, any restored block with non-nil `discoveredArabic` whose `dhikrId` is not in `libraryAdhkar` re-hydrates an ephemeral `Dhikr` automatically.
3. **`DayLog.discoveredLabels`** (`Sources/DhikrCore/DhikrStore.swift`):
   - Add `public var discoveredLabels: [String: String]? = nil` to `DayLog`.
   - Extend `DhikrStore.logCounts(_ byDhikr: [String: Int], discoveredLabels: [String: String] = [:], on date: Date = Date())` so existing call sites stay source-compatible while freeform finalization persists Arabic labels for any unsaved `discovered-...` IDs.

### 3.5 UI & Explicit Save Flow (`Sources/DhikrApp/`)

- **`SessionController.swift`:**
  - Replace the ad-hoc `freeformEngine` / `extractor` / `prefixRelations` fields with `private var freeformPipeline: FreeformDetectionPipeline?`.
  - Respect environment ablation flag: `ProcessInfo.processInfo.environment["PIPELINE_OPENSET"] != "0"` (enabled by default in the app).
  - Extend `FreeformSessionState` with:
    - `var activeArabic: String`
    - `var activeIsDiscovered: Bool`
    - `var discoveredLabels: [String: String]`
  - Add `func saveDiscoveredDhikr(discoveredId: String, arabic: String, transliteration: String, target: Int) -> String`:
    1. Saves the new `Dhikr(..., origin: .discovered)` to `UserLibrary.customAdhkar`.
    2. Calls `freeformPipeline?.promoteDiscovered(from: discoveredId, to: saved)` if the session is active, migrating `freeformLoggedWatermark[discoveredId]` → `freeformLoggedWatermark[saved.id]` as well.
    3. Re-publishes `freeform`, bumps `userLibraryVersion`, persists unfinished session.
- **Popover (`Sources/DhikrApp/Panel/SessionPanelView.swift`):**
  - Active block header renders `ff.activeArabic` (works for both library and discovered blocks) and `ff.activeIsDiscovered ? "Discovered phrase" : ff.activeLabel`.
  - When `ff.activeIsDiscovered` is true, show a compact `"Save to Library"` button (`.buttonStyle(.bordered)` + `.controlSize(.small)`) that invokes a closure/action opening the main window to `.adhkar` with a prefilled draft (`MainWindowModel.pendingDiscoveryDraft`).
  - Totals strip resolves labels via `DhikrLibrary.dhikr(id)?.transliteration ?? ff.discoveredLabels[id] ?? id`.
- **Main window (`MainWindowSection.swift`, `MainWindowController.swift`, `AdhkarView.swift`):**
  - Add `@Published var pendingDiscoveryDraft: DiscoveryDraft?` to `MainWindowModel`, where `struct DiscoveryDraft: Equatable { let discoveredId: String?; let arabic: String }`.
  - Add `func showSaveDiscovered(discoveredId: String?, arabic: String)` on `MainWindowController` that sets `model.pendingDiscoveryDraft` and calls `show(section: .adhkar)`.
  - In `AdhkarView`, observe `model.pendingDiscoveryDraft`: when set, switch `editorMode = .create`, pre-populate the Arabic field with `draft.arabic`, default target `100`, and on Save call `controller.saveDiscoveredDhikr(...)` (if `discoveredId != nil`) or `controller.saveCustomDhikr(..., origin: .discovered)`, then clear `pendingDiscoveryDraft`.
  - Preserve existing collision guard in `AdhkarView` / `LibraryForms.swift`.
- **History (`HistoryViewModel.swift`, `HistoryView.swift`):**
  - Resolve display name for a `DayLog` dhikr ID in order: `DhikrLibrary.dhikr(id)` → `entry.log.discoveredLabels?[id]` → `id`.
  - On unsaved `discovered-...` rows in the day breakdown card, show the Arabic label with a subtle `"Save"` button that triggers `showSaveDiscovered(discoveredId: nil, arabic: label)`.

---

## 4. Corpus-First Validation Suite (`eval/harness/`)

Build the corpus **before** tuning any parameters. All synthetic WAVs are generated under `.build/evalharness/openset/` so git stays clean.

### 4.1 New Generator: `eval/harness/make_openset_corpus.py`
Uses the same `say -v Majed` + `afconvert LEI16@16000` + `trim` + deterministic gap chaining pattern as `eval/harness/make_detection_corpus.py`:

| Case | Phrase / Content | Structure | Expected Result (`PIPELINE_OPENSET=1`) |
|---|---|---|---|
| `rabbi-zidni-x10` | `رب زدني علما` | 10 reps, 150ms gaps | 1 discovered block, count `9...10`, zero library blocks |
| `rabbi-zidni-x10-minus46db` | `rabbi-zidni-x10` × 0.005 (-46dB) | Quiet/blurred | 1 discovered block, count `8...10`, zero library blocks |
| `dhun-nun-x10` | `لا إله إلا أنت سبحانك إني كنت من الظالمين` | 10 reps, 150ms gaps | 1 discovered block, count `9...10` (validates Quran-repeat policy) |
| `dhun-nun-x10-minus46db` | `dhun-nun-x10` × 0.005 (-46dB) | Quiet/blurred | 1 discovered block, count `8...10` |
| `paused-unknown-x6` | `رب زدني علما` | 6 reps, **1500ms** silence gaps (forces 1 rep/segment) | 1 discovered block, count `5...6` (proves cross-segment continuity) |
| `straddle-lib-to-unknown` | `سبحان الله` ×6 → `رب زدني علما` ×8 → `الحمد لله` ×6 | 150ms gaps throughout (no pause) | 3 blocks: `subhanallah` (5–6), `discovered-*` (7–8), `alhamdulillah` (5–6) |
| `superphrase-collision-x8` | `سبحان الله عدد ما خلق في السماء` | 8 reps, 150ms gaps (contains library prefix `سبحان الله`) | Discovers super-phrase block (count `>= 6`); does NOT get trapped permanently in bare `subhanallah` |
| `arabic-conversation-negative` | Casual Arabic multi-sentence dialogue containing repeated natural fillers (`يعني`, `والله`, `إن شاء الله`) | Continuous speech | **0 blocks** |
| `arabic-refrain-negative` | Multi-sentence Arabic prose where a 3-word phrase recurs >10s apart (non-adjacent) | Continuous speech | **0 blocks** |

### 4.2 Existing Negative & Regression Gates (Must Stay Green Under BOTH `PIPELINE_OPENSET=0` and `PIPELINE_OPENSET=1`)
- All 20 existing gates in `eval/harness/run-corpus.sh` (9 guided/latency + 11 freeform detection gates, including `quran-real-recitation` 126s Alafasy Fatiha+21:87+Ayat al-Kursi = **0 blocks**, `quran-negative` = **0 blocks**, `english-negative` = **0 blocks**, `bukhari-x10` / `baqiyat-x10` clean & `-46dB` = **1 library block, 0 discovered blocks**).
- `negative-news.wav` in freeform mode with `PIPELINE_OPENSET=1` = **0 blocks**.
- Real recordings audit: replay WAVs in `~/Library/Application Support/Dhikr/recordings/*.wav` through `pipeline_eval <wav> freeform` with `PIPELINE_OPENSET=0` vs `PIPELINE_OPENSET=1` and verify no spurious discovered blocks and preserved counts.

---

## 5. Phased Implementation Plan

Execute phases strictly in order; do not skip corpus validation before wiring UI.

### Phase 0 — Git Baseline Commit
1. Run verification on current working tree:
   - `swift test` (expect 108/108 pass)
   - `./eval/harness/build.sh && ./eval/harness/run-corpus.sh` (expect 20/20 pass)
   - `./build.sh` (expect both slices `minos 14.0`, `sdk >= 26`, signed `Dhikr Development`)
2. Commit the completed Phases 1–6 native-window rewrite cleanly on `main` (leave `docs/superpowers/specs/2026-11-27-open-set-repetition-mining-design.md` and `research/HANDOFF-open-set-repetition-mining.md` in a separate spec/docs commit or commit them right after).

### Phase 1 — Corpus & Harness Scaffolding
1. Create `eval/harness/make_openset_corpus.py` implementing all 9 cases in §4.1.
2. Update `eval/harness/pipeline_eval.swift`:
   - In `freeform` mode, read `PIPELINE_OPENSET` env var (`!= "0"` defaults ON, matching production `SessionController`, while `PIPELINE_OPENSET=0` runs the exact closed-set baseline for ablation and regression gating).
   - Print structured `DISCOVERED: <id> count=<n> arabic=<text>` lines alongside `BLOCK:`, `BLOCKS_TOTAL:`, and `TOTALS:`.
3. Run `make_openset_corpus.py` and run `pipeline_eval` in transcript-inspection mode on the new WAVs to capture actual Nawah transcripts before finalizing algorithm parameters.

### Phase 2 — Pure Detection Core (`DhikrCore`) + Unit Tests
1. Add `Sources/DhikrCore/RollingTranscriptBuffer.swift`.
2. Add `Sources/DhikrCore/RepetitionMiner.swift`.
3. Add `Sources/DhikrCore/FreeformDetectionPipeline.swift`.
4. Extend `Sources/DhikrCore/FreeformSessionEngine.swift` with `openDiscoveredBlock`, `clearPending`, `updatePrefixRelations`, and `migrateBlock`.
5. Add `Tests/DhikrCoreTests/OpenSetRepetitionTests.swift` covering:
   - Short (`رب زدني علما`) & long (21:87) discovery under exact and blurred transcripts
   - Cross-segment single-rep-per-segment discovery (1.5s pauses)
   - Anti-harmonic suppression (`A` wins over `AA`; genuine `AB` compound preserved)
   - Never-hallucinate unit tests: Fatiha 1:1–1:3 (`الرحمن الرحيم` twice), stutter loops (`اااااا`), distant refrains (>6s apart), casual Arabic prose
   - Super-phrase containing library prefix (`سبحان الله عدد ما خلق في السماء`)
   - Library no-rediscovery suppression
   - In-session `promoteDiscovered` ID migration + milestone non-duplication
   - Release-representative performance check (600-char rolling buffer)
6. Run `swift test` — all existing + new tests pass.

### Phase 3 — Offline Corpus Tuning & Permanent Gates
1. Wire `FreeformDetectionPipeline` into `eval/harness/pipeline_eval.swift` (deleting duplicated inline `extract → filter → decode → ingest` code).
2. Rebuild harness (`./eval/harness/build.sh`).
3. Run the 9 new open-set cases + all 20 existing cases with `PIPELINE_OPENSET=1` AND `PIPELINE_OPENSET=0`.
4. Tune `RepetitionMiner.Config` constants ONLY based on measured corpus failures (never guess). Document any changed default and why in `AGENTS.md`.
5. Replay real recordings in `~/Library/Application Support/Dhikr/recordings/*.wav` comparing `PIPELINE_OPENSET=0` vs `1`; verify zero false discoveries and preserved accuracy.
6. Wire all new open-set positive & negative gates permanently into `eval/harness/run-corpus.sh` (non-zero exit on any failure; zero relaxation of existing 20 gates).

### Phase 4 — Persistence & App Shell Integration (`DhikrCore` + `DhikrApp`)
1. Add optional backward-compatible fields (`Dhikr.origin`, `FreeformBlock.discoveredArabic`, `DayLog.discoveredLabels`) in `DhikrLibrary.swift` and `DhikrStore.swift`.
2. Add decode/migration/round-trip tests in `Tests/DhikrCoreTests/StoreTests.swift` (verifying legacy JSON without new fields still decodes identically).
3. Wire `FreeformDetectionPipeline` into `Sources/DhikrApp/SessionController.swift`, exposing `activeArabic`, `activeIsDiscovered`, `discoveredLabels`, and `saveDiscoveredDhikr(...)`.
4. Update `Sources/DhikrApp/Panel/SessionPanelView.swift` for discovered block display + `"Save to Library"` button.
5. Wire `pendingDiscoveryDraft` routing through `MainWindowSection.swift`, `MainWindowController.swift`, `AppDelegate.swift` (popover-to-main-window callback), and `AdhkarView.swift`.
6. Update `Sources/DhikrApp/History/HistoryViewModel.swift` and `HistoryView.swift` to render `discoveredLabels` with an optional retroactive `"Save"` action.

### Phase 5 — Final Verification & Documentation
1. `swift test` — 100% pass.
2. `./eval/harness/build.sh && ./eval/harness/run-corpus.sh` — 100% pass (all 20 existing + all new open-set gates, both `PIPELINE_OPENSET=0` and `1`).
3. `./build.sh` — verify both universal slices (`minos 14.0`, `sdk >= 26`) and `"Dhikr Development"` signature.
4. Visual QA of active discovered block in popover + Save-to-Library handoff into main window in light & dark mode (remember `AGENTS.md` QA trap: quit any running old `Dhikr.app` before launching).
5. Append measured validation evidence & new test/corpus gate counts to `AGENTS.md`.
