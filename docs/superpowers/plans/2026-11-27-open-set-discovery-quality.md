# Open-Set Discovery Quality Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Eliminate malformed-at-birth needles, `A + prefix-of-A` boundary run-ons, duplicate ephemeral fragmentation, and premature library-prefix blocks in open-set discovery while preserving all never-hallucinate and compound-adhkar invariants.

**Architecture:** Fix birth-time geometry inside `RepetitionMiner` (fundamental-period run-on rejection, forced-cap truncated-prefix dominance, and medoid-level known-form suppression), add a pure-Swift `DiscoveryConsensus` module that retains bounded occurrence + trailing-gap evidence for stable in-place re-needling and word-bounded ephemeral auto-merge, wire super-phrase mining order and manual edit/merge APIs through `FreeformDetectionPipeline` / `SessionController` / `SessionPanelView`, and pin every failure species with unit tests and synthetic + real-recording harness gates.

**Tech Stack:** Swift 6 / SwiftPM (`DhikrCore` pure logic + `DhikrApp` SwiftUI/AppKit macOS menu-bar popover), XCTest, Python 3 (`say`/`afconvert`) + `pipeline_eval` CoreML harness.

**Spec:** `research/REPORT-discovery-quality-2026-11-27.md` (problem analysis & constraints) and `docs/superpowers/specs/2026-11-27-open-set-repetition-mining-design.md` (baseline open-set architecture).

## Global Constraints

- Never-hallucinate invariant: zero discoveries on non-repetitive speech — all 30 existing `eval/harness/run-corpus.sh` gates (including Alafasy 126s tajwid, Arabic conversation/refrain, English, news) plus Session `22:57-05Z` must stay 0 discoveries.
- Genuine compound adhkar (`bukhari-compound`, `baqiyat`, `superphrase-collision-x8`, and `OpenSetRepetitionTests` compound tests) must survive fundamental-period enforcement as intact single units.
- Published counts are monotonic: never decrease counts retroactively; auto-merge and self-correction are forward-only and preserve `discoveredId` stability.
- `PIPELINE_OPENSET=0` ablation switch must continue to pass all corpus gates as the closed-set baseline.
- Ephemeral discoveries stay ephemeral: never silently write to `UserLibrary` and never silently merge an ephemeral discovery into a builtin or saved custom library entry.
- Pure-logic files in `Sources/DhikrCore/` (`RepetitionMiner.swift`, `DiscoveryConsensus.swift`, `FreeformDetectionPipeline.swift`, `FreeformSessionEngine.swift`, `DhikrStore.swift`) MUST NOT import `AppKit`, `SwiftUI`, `AVFoundation`, or `CoreML`.
- Explicit forced-cap continuity rule (`continuesPreviousSegment` derived only from `segmentRebased`) must not change.
- Native popover invariants: `SessionPanelView` keeps `PopoverGlassCard`, `OverlayScrollView`, and native AppKit `NSPopover` styling without opaque card fills.
- `./build.sh` must produce a universal binary (`arm64` + `x86_64`) with `minos 14.0 / sdk >= 26` on both slices, signed with `"Dhikr Development"`.

## Review Focus

- **Self-echoing phrases (`"رب زدني علما يا رب"` × 4):** a phrase whose final word equals its opening word must NOT be rejected by `A + prefix-of-A` run-on detection — pinned in Task 1 (`testSelfEchoingPhraseSurvivesPeriodicRunOnFilter`).
- **Long forced-cap partials (`3.8` reps where `|p| = 26/30`):** a truncated prefix with `k + 1` occurrences must NOT beat the intact phrase (`k` occurrences) and must NOT escape overlap checking due to the `3/4 = 0.75 < 0.80` trailing-partial gap — pinned in Task 1 (`testCleanThreePointEightRepsSelectsFullPhraseNotTruncatedPrefix`).
- **Distinct unlisted adhkar sharing a prefix (`"اللهم اني اسالك الجنة"` vs `"اللهم اني اسالك الهدى والتقى"`, `"استغفر الله العظيم"` vs `"...واتوب اليه"`):** auto-merge must use whole-word-bounded containment (`ratio >= 0.72`, `fullSim >= 0.72 || wordBoundedContainmentSim >= 0.86`) so distinct phrases never over-merge — pinned in Task 2 (`testAutoMergeRejectsDistinctPhrasesSharingPrefix`).
- **Mid-session ASR drift & user-locked edits:** after convergence (`>= 10` samples, last 6 matches avg sim `>= 0.90`) or an explicit user edit (`lock`), noisy later transcripts must NOT oscillate or overwrite the needle — pinned in Task 2 (`testConsensusConvergesAndResistsLateNoise`) and Task 3 (`testManualEditLocksDiscoveryAgainstSubsequentConsensusUpdates`).
- **End→Resume→Merge/Edit→End persistence coherence:** merging two discovered IDs that both carry `freeformLoggedWatermark` entries must sum their watermarks (preventing double-logging), and refining/editing a label without new counts must still update `DayLog.discoveredLabels` — pinned in Task 4 (`testUpdateDiscoveredLabelsRefreshesExistingDayLogWithoutChangingTotals`, `testMergeDiscoveredWatermarksSumWithoutDoubleLogging`).

---

## File Structure

- **Modify:** `Sources/DhikrCore/RepetitionMiner.swift` — medoid-level `isKnownTemplate` guard, `isPeriodicRunOn` branch in `isHarmonic`, `removeTruncatedPrefixes`, `DiscoveredPattern.occurrenceTexts`, and `internal` visibility on `editDistance`/`substringEditDistance`.
- **Create:** `Sources/DhikrCore/DiscoveryConsensus.swift` — bounded occurrence + trailing-gap retention, consistent-tail recovery, word-level majority consensus + leading-conjunction resolution, anti-oscillation convergence, and word-bounded ephemeral auto-merge predicate.
- **Modify:** `Sources/DhikrCore/FreeformSessionEngine.swift` — `addDiscoveredReps(dhikrId:count:)` helper so auto-merge absorbs counts monotonically into an active or new block.
- **Modify:** `Sources/DhikrCore/FreeformDetectionPipeline.swift` — mine before committing subsumed low-coverage library prefix intervals, auto-merge at birth, per-segment consensus collection + in-place re-needling, and `updateDiscoveredArabic`/`mergeDiscovered` APIs.
- **Modify:** `Sources/DhikrCore/DhikrStore.swift` — `updateDiscoveredLabels(_:on:)` for label coherence without count deltas.
- **Modify:** `Sources/DhikrApp/SessionController.swift` — wire `refined`/`merged` logging, `editDiscoveredArabic`, `mergeDiscovered` (with summed watermark migration), and `updateDiscoveredLabels` on finalize.
- **Modify:** `Sources/DhikrApp/Panel/SessionPanelView.swift` — compact inline `"Edit"` affordance on the active discovered block and `"Edit Phrase"` / `"Merge into…"` context actions on discovered totals chips.
- **Modify:** `eval/harness/pipeline_eval.swift`, `eval/harness/make_openset_corpus.py`, `eval/harness/run-corpus.sh` — log refined labels and add permanent synthetic + real-session regression gates.
- **Test:** `Tests/DhikrCoreTests/OpenSetRepetitionTests.swift`, `Tests/DhikrCoreTests/DiscoveryConsensusTests.swift`, `Tests/DhikrCoreTests/StoreTests.swift`.

---

### Task 1: Fundamental-Period Enforcement, Truncated-Prefix Dominance, & Medoid Known-Form Guard

**Files:**
- Modify: `Sources/DhikrCore/RepetitionMiner.swift:3-19,153-160,359-420,422-550`
- Test: `Tests/DhikrCoreTests/OpenSetRepetitionTests.swift`

**Interfaces:**
- Consumes: `RollingTranscriptBuffer`, `CandidateExtractor.alignAtStart`, `DhikrMatcher.maxDistance`
- Produces:
  - `DiscoveredPattern.occurrenceTexts: [String]` (default `[]` in `init` for source compatibility)
  - `RepetitionMiner.editDistance(_ lhs: [UInt16], _ rhs: [UInt16]) -> Int` (`internal`)
  - `RepetitionMiner.substringEditDistance(_ needle: [UInt16], in haystack: [UInt16]) -> Int` (`internal`)
  - `RepetitionMiner.isKnownTemplate(_ template: [UInt16], knownCompactForms: [String], config: Config) -> Bool` (`internal`)
  - `RepetitionMiner.isSelfHarmonic(_ template: [UInt16], config: Config) -> Bool` (`internal`)

- [ ] **Step 1: Write the failing unit tests in `Tests/DhikrCoreTests/OpenSetRepetitionTests.swift`**

Add five tests covering Session 23:10's exact run-on transcript, the 3.8-rep truncated-prefix trap, the Session 23:02 Trojan-horse medoid escape, the self-echoing phrase protection, and the Bukhari compound protection:

```swift
func testMinerRejectsPeriodicRunOnAndSelectsFundamentalPeriod() {
    // Exact Session 23:10 seg0 transcript (3 full reps + 4th-rep prefix with leading ف)
    let seg0 = "استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم فاستغفر الله العظيم ان الله"
    let buffer = makeBuffer(segments: [(seg0, 15.06)])

    let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

    XCTAssertEqual(pattern?.arabic, "استغفر الله العظيم ان الله غفور رحيم")
    XCTAssertEqual(pattern?.occurrences.count, 3)
    XCTAssertEqual(pattern?.occurrenceTexts.count, 3)
}

func testCleanThreePointEightRepsSelectsFullPhraseNotTruncatedPrefix() {
    let full = "استغفر الله العظيم ان الله غفور رحيم"
    let partial = "استغفر الله العظيم ان الله غفور"
    let text = ([full, full, full, partial]).joined(separator: " ")
    let buffer = makeBuffer(segments: [(text, 0)])

    let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

    XCTAssertEqual(pattern?.arabic, full)
    XCTAssertEqual(pattern?.occurrences.count, 3)
}

func testMinerRejectsBlurredTemplateWhoseMedoidMatchesKnownForm() {
    // Exact Session 23:02 36.78s transcript where blurred template (len 24)
    // smuggled known-duplicate medoid "واستغفر الله العظيم ان الله" past isKnownTemplate
    let seg = "رحيم واستغفر الله على عظيم ان الله غفو واستغفر الله العظيم ان الله غفور رحيم"
    let buffer = makeBuffer(segments: [(seg, 36.78)])
    let known = [ArabicNormalize.compact("استغفر الله العظيم الا الله غفور")]

    let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: known)

    XCTAssertNil(pattern, "medoid must pass isKnownTemplate so a blurred raw template cannot smuggle a duplicate")
}

func testSelfEchoingPhraseSurvivesPeriodicRunOnFilter() {
    let phrase = "رب زدني علما يا رب"
    let text = Array(repeating: phrase, count: 4).joined(separator: " ")
    let buffer = makeBuffer(segments: [(text, 0)])

    let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

    XCTAssertEqual(pattern?.arabic, phrase)
    XCTAssertEqual(pattern?.occurrences.count, 4)
}

func testBukhariCompoundSurvivesPeriodicRunOnFilter() {
    let bukhari = "سبحان الله وبحمده سبحان الله العظيم"
    let text = Array(repeating: bukhari, count: 3).joined(separator: " ")
    let buffer = makeBuffer(segments: [(text, 0)])

    let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

    XCTAssertEqual(pattern?.arabic, bukhari)
    XCTAssertEqual(pattern?.occurrences.count, 3)
}
```

- [ ] **Step 2: Run the new tests to verify they fail**

Run: `swift test --filter "testMinerRejectsPeriodicRunOnAndSelectsFundamentalPeriod|testCleanThreePointEightRepsSelectsFullPhraseNotTruncatedPrefix|testMinerRejectsBlurredTemplateWhoseMedoidMatchesKnownForm"`
Expected: FAIL — `testMinerRejectsPeriodicRunOnAndSelectsFundamentalPeriod` gets the 47-char run-on (`...فاستغفر الله العظيم`), `testCleanThreePointEightRepsSelectsFullPhraseNotTruncatedPrefix` gets the 26-char truncated prefix (`...غفور`), and `testMinerRejectsBlurredTemplateWhoseMedoidMatchesKnownForm` returns non-nil `واستغفر الله العظيم ان الله`.

- [ ] **Step 3: Update `Sources/DhikrCore/RepetitionMiner.swift`**

1. Add `public let occurrenceTexts: [String]` to `DiscoveredPattern` with `occurrenceTexts: [String] = []` in `init`, populated in `makeDiscoveredPattern` from `labels.map(\.spaced)`.
2. Change visibility of `isKnownTemplate`, `isSelfHarmonic`, `substringEditDistance`, and `editDistance` from `private static` to `static` (internal to `DhikrCore`).
3. Pass `knownCompactForms: [String]` into `makeDiscoveredPattern` and validate the chosen `medoid` before returning:
   - `medoid.compactScalars.count >= config.minCompactLength`
   - `Set(medoid.compactScalars).count >= config.minDistinctCharacters`
   - `!isSelfHarmonic(medoid.compactScalars, config: config)`
   - `!isKnownTemplate(medoid.compactScalars, knownCompactForms: knownCompactForms, config: config)`
4. Extend `isHarmonic(_ candidate: CandidatePattern, of shorter: CandidatePattern, config: Config) -> Bool` with a second branch `isPeriodicRunOn(_ candidate:, of shorter:, config:)` when the existing `inner.count >= 2` check does not match:
   - Require `shorter.occurrences.count > candidate.occurrences.count` (strict repetition dominance — separates `A + prefix(A)` from `"رب زدني علما يا رب"` and genuine `AB` compounds).
   - Align `shorter.template` at offset `0` of `candidate.template` using `CandidateExtractor.alignAtStart` with `budget = DhikrMatcher.maxDistance(forTargetLength: shorter.length, baseSimilarity: config.discoveryBaseSimilarity)`. Require `dist <= budget && consumed > 0 && consumed < candidate.length`.
   - Let `rem = Array(candidate.template[consumed...])`, `periodic = repeat(shorter.template, count: (rem.count / shorter.length) + 2)`.
   - Helper `matchesPeriodicPrefix(_ slice: [UInt16]) -> Bool`: `remBudget = max(slice.count >= 6 ? 1 : 0, DhikrMatcher.maxDistance(forTargetLength: slice.count, baseSimilarity: config.discoveryBaseSimilarity))`; align `slice` at offset `0` of `periodic` via `alignAtStart`; require `dist <= remBudget && abs(consumed - slice.count) <= max(1, remBudget)`.
   - Accept `rem` if `matchesPeriodicPrefix(rem)` OR (`rem.count >= 5 && (rem[0] == 0x0648 || rem[0] == 0x0641) && matchesPeriodicPrefix(Array(rem.dropFirst()))`) (handles Arabic `و`/`ف` conjunction glued to the run-on start).
   - Compute `overlapChars` of `shorter.occurrences` against `candidate.runStart..<candidate.runEnd`, and require `Double(overlapChars) / Double(max(1, (candidate.runEnd - candidate.runStart) - min(rem.count, shorter.length))) >= 0.80`.
5. Add `private static func removeTruncatedPrefixes(_ candidates: [CandidatePattern], config: Config) -> [CandidatePattern]` called right after `removeHarmonics` in `mine(...)`:
   - Drop candidate `short` if there exists another candidate `long` in `candidates` with `long.length > short.length`, `long.occurrences.count >= max(2, short.occurrences.count - 1)`, `long.spanCoverage >= short.spanCoverage + 0.05`, `short.template` aligns to the start of `long.template` within `DhikrMatcher.maxDistance(forTargetLength: short.length, baseSimilarity: config.discoveryBaseSimilarity)` (`abs(consumed - short.length) <= 1`), AND `long.occurrences` overlap `>= 80%` of the prefix-run span `short.occurrences[0].range.lowerBound ..< short.occurrences[max(0, short.occurrences.count - 2)].range.upperBound` (for `short.occurrences.count >= 2`).

- [ ] **Step 4: Run all tests to verify Task 1 passes with zero regressions**

Run: `swift test`
Expected: PASS (163 tests passing, including all 5 new tests and `testMinerPerformanceOnFullRollingBuffer`).

- [ ] **Step 5: Commit Task 1**

```bash
git add Sources/DhikrCore/RepetitionMiner.swift Tests/DhikrCoreTests/OpenSetRepetitionTests.swift
git commit -m "fix(miner): reject A+prefix run-ons, truncated prefixes, and known-duplicate medoids"
```

---

### Task 2: Evidence Retention & Self-Correcting Consensus Substrate (`DiscoveryConsensus`)

**Files:**
- Create: `Sources/DhikrCore/DiscoveryConsensus.swift`
- Test: `Tests/DhikrCoreTests/DiscoveryConsensusTests.swift`

**Interfaces:**
- Consumes: `ArabicNormalize.normalize`, `ArabicNormalize.compact`, `RepetitionMiner.Config`, `RepetitionMiner.editDistance`, `RepetitionMiner.isKnownTemplate`, `RepetitionMiner.isSelfHarmonic`, `DhikrMatcher.maxDistance`, `CandidateExtractor.alignAtStart`
- Produces:
  ```swift
  public struct DiscoveryConsensus: Sendable {
      public init(maxSamples: Int = 16)
      public mutating func seed(id: String, arabic: String, occurrenceTexts: [String])
      public mutating func recordOccurrence(id: String, matchedText: String, trailingGap: String?)
      public mutating func lock(id: String, arabic: String)
      public mutating func remove(id: String)
      public mutating func mergeSamples(from sourceId: String, into targetId: String, incomingTexts: [String])
      public mutating func proposedRefinement(
          for id: String,
          knownLibraryCompactForms: [String],
          config: RepetitionMiner.Config = .default
      ) -> String?
      public static func shouldAutoMerge(candidateArabic: String, into existingArabic: String) -> Bool
  }
  ```

- [ ] **Step 1: Write the failing unit tests in `Tests/DhikrCoreTests/DiscoveryConsensusTests.swift`**

Create `Tests/DhikrCoreTests/DiscoveryConsensusTests.swift` covering all 6 contracts:

```swift
import XCTest
@testable import DhikrCore

final class DiscoveryConsensusTests: XCTestCase {

    func testConsensusRecoversBlurredWordAndConsistentTrailingGap() {
        var consensus = DiscoveryConsensus()
        let id = "discovered-test"
        consensus.seed(id: id, arabic: "استغفر الله العظيم الا الله غفور", occurrenceTexts: [
            "استغفر الله العظيم الا الله غفور",
            "استغفر الله العظيم الا الله غفور",
        ])
        for _ in 0..<3 {
            consensus.recordOccurrence(
                id: id,
                matchedText: "استغفر الله العظيم ان الله غفور",
                trailingGap: "رحيم"
            )
        }

        let refined = consensus.proposedRefinement(for: id, knownLibraryCompactForms: [])
        XCTAssertEqual(refined, "استغفر الله العظيم ان الله غفور رحيم")
    }

    func testConsensusStripsSpuriousLeadingConjunctionButPreservesGenuineOne() {
        var spurious = DiscoveryConsensus()
        spurious.seed(id: "d1", arabic: "واستغفر الله العظيم ان الله", occurrenceTexts: [
            "واستغفر الله العظيم ان الله",
            "واستغفر الله العظيم ان الله",
        ])
        for _ in 0..<3 {
            spurious.recordOccurrence(id: "d1", matchedText: "استغفر الله العظيم ان الله", trailingGap: nil)
        }
        XCTAssertEqual(spurious.proposedRefinement(for: "d1", knownLibraryCompactForms: []), "استغفر الله العظيم ان الله")

        var genuine = DiscoveryConsensus()
        genuine.seed(id: "d2", arabic: "والحمد لله رب العالمين", occurrenceTexts: [
            "والحمد لله رب العالمين",
            "والحمد لله رب العالمين",
        ])
        for _ in 0..<4 {
            genuine.recordOccurrence(id: "d2", matchedText: "والحمد لله رب العالمين", trailingGap: nil)
        }
        XCTAssertNil(genuine.proposedRefinement(for: "d2", knownLibraryCompactForms: []))
    }

    func testConsensusConvergesAndResistsLateNoise() {
        var consensus = DiscoveryConsensus()
        let id = "discovered-stable"
        let clean = "رب زدني علما نافعا"
        consensus.seed(id: id, arabic: clean, occurrenceTexts: [clean, clean, clean])
        for _ in 0..<7 {
            consensus.recordOccurrence(id: id, matchedText: clean, trailingGap: nil)
        }
        XCTAssertNil(consensus.proposedRefinement(for: id, knownLibraryCompactForms: []))

        // Late mic-distance blur must not corrupt a converged needle
        for _ in 0..<5 {
            consensus.recordOccurrence(id: id, matchedText: "رب زدن علما نافع", trailingGap: nil)
        }
        XCTAssertNil(consensus.proposedRefinement(for: id, knownLibraryCompactForms: []))
    }

    func testLockedDiscoveryNeverRefinesAutomatically() {
        var consensus = DiscoveryConsensus()
        consensus.seed(id: "d1", arabic: "رب زدني علما", occurrenceTexts: ["رب زدني علما", "رب زدني علما"])
        consensus.lock(id: "d1", arabic: "رب زدني علما نافعا")
        for _ in 0..<6 {
            consensus.recordOccurrence(id: "d1", matchedText: "رب زدني علما", trailingGap: nil)
        }
        XCTAssertNil(consensus.proposedRefinement(for: "d1", knownLibraryCompactForms: []))
    }

    func testAutoMergeAcceptsAllSamePhraseMalformations() {
        let shouldMerge: [(String, String)] = [
            ("استغفر الله العظيم الا الله غفور", "واستغفر الله العظيم ان الله"),
            ("استغفر الله العظيم الا الله غفور", "استغفر الله العظيم ان الله غفور رحيم"),
            ("واستغفر الله العظيم ان الله", "استغفر الله العظيم ان الله غفور رحيم"),
            ("استغفر الله العظيم الا الله", "واستغفر الله العظيم ان الله غفور رحيم"),
            ("الحمد لله وشكر لله", "والحمد لله والشكر لله"),
            ("لا اله الا انت سبحانك اني كنت من الظالمين", "اني كنت من الظالمين لا اله الا انت سبحانك"),
            ("رب زدني علما", "ورب زدني علما"),
        ]
        for (a, b) in shouldMerge {
            XCTAssertTrue(DiscoveryConsensus.shouldAutoMerge(candidateArabic: a, into: b), "expected merge: \(a) <-> \(b)")
            XCTAssertTrue(DiscoveryConsensus.shouldAutoMerge(candidateArabic: b, into: a), "expected symmetric merge: \(b) <-> \(a)")
        }
    }

    func testAutoMergeRejectsDistinctPhrasesSharingPrefix() {
        let shouldKeepSeparate: [(String, String)] = [
            ("رب اغفر لي وارحمني", "رب اغفر لي واهدني وارزقني"),
            ("اللهم اني اسالك الجنة", "اللهم اني اسالك الهدى والتقى"),
            ("رب زدني علما", "رب اشرح لي صدري"),
            ("سبحان الله وبحمده", "سبحان الله العظيم"),
            ("سبحان الله", "سبحان الله عدد ما خلق في السماء"),
            ("استغفر الله العظيم", "استغفر الله العظيم واتوب اليه"),
            ("اللهم اني اسالك العفو والعافية", "اللهم اني اسالك العفو والعافية في الدنيا والاخرة"),
            ("يا حي يا قيوم برحمتك استغيث", "يا مقلب القلوب ثبت قلبي على دينك"),
        ]
        for (a, b) in shouldKeepSeparate {
            XCTAssertFalse(DiscoveryConsensus.shouldAutoMerge(candidateArabic: a, into: b), "must NOT over-merge: \(a) <-> \(b)")
            XCTAssertFalse(DiscoveryConsensus.shouldAutoMerge(candidateArabic: b, into: a), "must NOT over-merge symmetrically: \(b) <-> \(a)")
        }
    }
}
```

- [ ] **Step 2: Run the new tests to verify they fail**

Run: `swift test --filter DiscoveryConsensusTests`
Expected: FAIL with compile error (`cannot find 'DiscoveryConsensus' in scope`).

- [ ] **Step 3: Implement `Sources/DhikrCore/DiscoveryConsensus.swift`**

Pure value type with no AppKit/SwiftUI/AVFoundation/CoreML imports:
- Per-id `Entry`: `currentArabic: String`, `samples: [Sample]` (capped at `maxSamples = 16`, FIFO eviction), `samplesSinceRevision: Int`, `locked: Bool`, `converged: Bool`. Each `Sample` stores `spaced: String` (normalized spaced words) and `trailingGap: String?` (trimmed normalized uncovered gap immediately following the match when non-empty and `<= max(8, currentCompactLen / 2)`).
- `seed(id:arabic:occurrenceTexts:)`: initializes entry with normalized `arabic`, initial samples (no trailing gaps), `samplesSinceRevision = 0`, `locked = false`, `converged = false`.
- `recordOccurrence(id:matchedText:trailingGap:)`: normalizes `matchedText`, skips empty, appends `Sample`, trims to `maxSamples`, increments `samplesSinceRevision`.
- `lock(id:arabic:)`: updates `currentArabic`, sets `locked = true`.
- `mergeSamples(from:into:incomingTexts:)`: appends samples from `sourceId` (if tracked) plus `incomingTexts` into `targetId` (respecting `maxSamples`), removes `sourceId`, resets `converged = false` if `targetId` is not locked so the merged evidence can immediately upgrade a malformed label.
- `proposedRefinement(for:knownLibraryCompactForms:config:)`:
  1. Return `nil` if entry missing or `entry.locked`.
  2. Check **consistent trailing-gap extension** first (even if `converged` was not yet reached): collect non-empty `trailingGap`s in `entry.samples`. If `nonEmptyGaps.count >= 3` and `Double(nonEmptyGaps.count) / Double(entry.samples.count) >= 0.50`, compute medoid `tailMedoid` of `nonEmptyGaps`; require `>= 60%` of `nonEmptyGaps` to match `tailMedoid` at similarity `>= 0.85`. Guard that `tailMedoid` is NOT a prefix of `entry.currentArabic` (via `alignAtStart` of `tailCompact` against `currentCompact`, preventing run-on self-extension). Let `effectiveSamples` append `tailMedoid` to every sample whose trailing gap matched `tailMedoid` (or to all samples when building the extended candidate), then compute word-consensus/medoid on those extended samples.
  3. Otherwise (no consistent tail extension): return `nil` if `entry.converged`. Check convergence first: if `entry.samples.count >= 10`, compute average similarity of the last 6 samples against `entry.currentArabic`; if `>= 0.90`, set `entry.converged = true` and return `nil`.
  4. Require `entry.samples.count >= 4 && entry.samplesSinceRevision >= 2` (or `>= 3` total when a consistent tail extension was found).
  5. Compute `proposed` over `effectiveSamples`:
     - Split each sample into words. Find the modal word count (ties broken toward longer, then more recent). If at least half of `effectiveSamples` have that modal word count, build `proposed` by per-position word majority vote (ties broken toward more recent sample). For word 0, if `proposedWord0` starts with `و` or `ف` and its stem (dropping first char) also appears at word 0 in `effectiveSamples`, pick the bare stem unless the `و`/`ف`-prefixed form accounts for `>= 75%` of word-0 votes.
     - Otherwise, pick the phrase medoid (same pairwise `RepetitionMiner.editDistance` criterion as `RepetitionMiner`, tie-breaking toward median length then latest sample).
  6. Guard `proposedCompact != currentCompact`, `proposedCompact.count >= config.minCompactLength`, `Set(proposedCompactScalars).count >= config.minDistinctCharacters`, `!RepetitionMiner.isSelfHarmonic(proposedCompactScalars, config: config)`, and `!RepetitionMiner.isKnownTemplate(proposedCompactScalars, knownCompactForms: knownLibraryCompactForms, config: config)` (never silently morph into a builtin/saved library entry).
  7. Anti-oscillation hysteresis (when NOT a consistent-tail extension): compute summed edit distance `proposedSumDist` and `currentSumDist` across `entry.samples` plus exact-match counts `proposedExact` and `currentExact`; accept only if `proposedSumDist + 2 <= currentSumDist || (proposedExact >= currentExact + 2 && proposedSumDist < currentSumDist)` (or if `proposed` differs from `current` solely by dropping a spurious leading `و`/`ف` confirmed by `>= 2` bare samples).
  8. On acceptance: set `entry.currentArabic = proposed`, `entry.samplesSinceRevision = 0`, clear consumed trailing gaps if extended, and return `proposed`.
- `shouldAutoMerge(candidateArabic:into:)`:
  - Normalize both strings into spaced words and compact `[UInt16]`. Order into `(shorter, longer)` by compact length.
  - Guard `longer.count > 0 && shorter.count > 0`. Let `ratio = Double(shorter.count) / Double(longer.count)`. Guard `ratio >= 0.72`.
  - Compute `fullSim = 1.0 - Double(RepetitionMiner.editDistance(shorter, longer)) / Double(longer.count)`. If `fullSim >= 0.72`, return `true`.
  - Compute `wordBoundedContainmentSim`: iterate every contiguous word span in `longerWords + longerWords` (up to `longerWords.count` words) whose compact length is within `max(4, shorter.count / 3)` of `shorter.count`, take minimum `RepetitionMiner.editDistance(shorter, spanScalars)`, return `1.0 - Double(bestDist) / Double(shorter.count) >= 0.86`.

- [ ] **Step 4: Run tests to verify Task 2 passes**

Run: `swift test --filter DiscoveryConsensusTests`
Expected: PASS (6/6 tests passing).

- [ ] **Step 5: Commit Task 2**

```bash
git add Sources/DhikrCore/DiscoveryConsensus.swift Tests/DhikrCoreTests/DiscoveryConsensusTests.swift
git commit -m "feat(core): add DiscoveryConsensus for evidence retention, self-correction, and auto-merge"
```

---

### Task 3: Pipeline Integration — Super-Phrase Ordering, Live Self-Correction, Auto-Merge, & Manual Edit/Merge API

**Files:**
- Modify: `Sources/DhikrCore/FreeformSessionEngine.swift:232-265`
- Modify: `Sources/DhikrCore/FreeformDetectionPipeline.swift:8-145,232-316`
- Test: `Tests/DhikrCoreTests/OpenSetRepetitionTests.swift`

**Interfaces:**
- Consumes: `DiscoveryConsensus`, `DiscoveredPattern.occurrenceTexts`
- Produces:
  - `FreeformSessionEngine.addDiscoveredReps(dhikrId: String, count: Int)`
  - `FreeformDetectionPipeline.IngestResult` with `public let refinedDiscoveries: [String: String]` (default `[:]`) and `public let mergedInto: String?` (default `nil`)
  - `FreeformDetectionPipeline.updateDiscoveredArabic(id: String, arabic: String) -> Bool`
  - `FreeformDetectionPipeline.mergeDiscovered(from sourceId: String, into targetId: String) -> Bool`

- [ ] **Step 1: Write the failing pipeline integration tests in `Tests/DhikrCoreTests/OpenSetRepetitionTests.swift`**

Add tests replaying the exact real-session transcript sequences (23:02, 23:10, 22:57) plus manual edit/merge contracts:

```swift
func testSession2302TranscriptsSelfCorrectWithoutDuplicateFragmentation() {
    let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.adhkar)
    let segments: [(String, TimeInterval, Bool)] = [
        ("واستغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم الا الله غفور استغفر الله العظيم الا الله", 14.61, false),
        ("غفور واستغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم واستغفر الله العظيم", 26.90, true),
        ("رحيم واستغفر الله على عظيم ان الله غفو واستغفر الله العظيم ان الله غفور رحيم", 36.78, true),
        ("استغفر الله العظيم ان الله ما ففور رحيم استغفر الله العديه إن الله غفور رحيم أستغفر الله لعبد", 51.34, false),
        ("غفور رحيم استغفر الله على الله غفور رحيم ونستغفر الله العظيم الاب", 64.04, true),
    ]
    var discoveryCount = 0
    for (text, t, cont) in segments {
        let res = pipeline.ingestFinal(text: text, at: t, continuesPreviousSegment: cont)
        if res.newlyDiscovered != nil { discoveryCount += 1 }
    }

    XCTAssertEqual(discoveryCount, 1, "must not spawn a second duplicate discovered id")
    XCTAssertEqual(pipeline.discoveredAdhkar.count, 1)
    XCTAssertNil(pipeline.engine.totalsByDhikr["istighfar-alazim-plain"], "must not open a premature library prefix block on seg0")
    let onlyId = pipeline.discoveredAdhkar.keys.first!
    XCTAssertEqual(pipeline.displayArabic(for: onlyId), "استغفر الله العظيم ان الله غفور رحيم")
    XCTAssertGreaterThanOrEqual(pipeline.engine.totalsByDhikr[onlyId] ?? 0, 9)
}

func testSession2310TranscriptsDiscoverFundamentalPhraseAndCountAccurately() {
    let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.adhkar)
    let segments: [(String, TimeInterval, Bool)] = [
        ("استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم فاستغفر الله العظيم ان الله", 15.06, false),
        ("الرحيم استغفر الله العظيم ان الله غفور رحيم استغفر وكالعظيم ان الله غفور", 21.48, true),
        ("واستغفر الله العظيم الا الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم", 28.84, false),
        ("استغفر الله العظيم ان الله رسول استغفر الله العظيم ان الله غفر رحيم", 36.67, false),
        ("استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم", 54.86, false),
        ("استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم", 66.97, true),
        ("استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم", 79.59, true),
    ]
    for (text, t, cont) in segments {
        _ = pipeline.ingestFinal(text: text, at: t, continuesPreviousSegment: cont)
    }

    XCTAssertEqual(pipeline.discoveredAdhkar.count, 1)
    XCTAssertNil(pipeline.engine.totalsByDhikr["istighfar-alazim-plain"])
    let onlyId = pipeline.discoveredAdhkar.keys.first!
    XCTAssertEqual(pipeline.displayArabic(for: onlyId), "استغفر الله العظيم ان الله غفور رحيم")
    XCTAssertGreaterThanOrEqual(pipeline.engine.totalsByDhikr[onlyId] ?? 0, 16)
}

func testSession2257NegativeControlProducesZeroDiscoveries() {
    let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.adhkar)
    let segments: [(String, TimeInterval)] = [
        ("فاستغفر الله العظيم رب رحيم استغناء", 9.75),
        ("استغفر الله على اي منف الله", 19.73),
        ("نستغفر الله العظيم الا الله العظيم", 33.85),
        ("استغفر الله س الا الله مقصود", 41.90),
        ("استاذ ستانف المستوى في ستونس", 57.66),
        ("استغفر الله العظيم إن الله الرحيم استغفر الله العظيم إلا الله", 70.09),
        ("سوف", 82.36), ("المصنع", 91.77), ("كده", 96.23),
    ]
    for (text, t) in segments {
        let res = pipeline.ingestFinal(text: text, at: t)
        XCTAssertNil(res.newlyDiscovered)
    }
    XCTAssertTrue(pipeline.discoveredAdhkar.isEmpty)
}

func testManualEditLocksDiscoveryAgainstSubsequentConsensusUpdates() {
    let pipeline = FreeformDetectionPipeline(libraryAdhkar: [])
    let first = pipeline.ingestFinal(text: "رب زدني علما رب زدني علما رب زدني علما", at: 0)
    let id = first.newlyDiscovered!.id

    XCTAssertTrue(pipeline.updateDiscoveredArabic(id: id, arabic: "رب زدني علما نافعا"))
    XCTAssertEqual(pipeline.displayArabic(for: id), "رب زدني علما نافعا")
    XCTAssertEqual(pipeline.engine.totalsByDhikr[id], 3)

    // Subsequent clean reps of the new text count normally and keep the edited label
    _ = pipeline.ingestFinal(text: "رب زدني علما نافعا رب زدني علما نافعا", at: 5)
    XCTAssertEqual(pipeline.engine.totalsByDhikr[id], 5)
    XCTAssertEqual(pipeline.displayArabic(for: id), "رب زدني علما نافعا")
}

func testManualMergeUnifiesBlocksTotalsAndMilestones() {
    let pipeline = FreeformDetectionPipeline(libraryAdhkar: [])
    let d1 = pipeline.ingestFinal(text: Array(repeating: "رب زدني علما", count: 3).joined(separator: " "), at: 0).newlyDiscovered!
    let d2 = pipeline.ingestFinal(text: Array(repeating: "اللهم بارك لنا في اوقاتنا", count: 2).joined(separator: " "), at: 20).newlyDiscovered!

    XCTAssertTrue(pipeline.mergeDiscovered(from: d2.id, into: d1.id))
    XCTAssertEqual(pipeline.discoveredAdhkar.count, 1)
    XCTAssertNil(pipeline.discoveredAdhkar[d2.id])
    XCTAssertEqual(pipeline.engine.totalsByDhikr[d1.id], 5)
    XCTAssertNil(pipeline.engine.totalsByDhikr[d2.id])
}
```

- [ ] **Step 2: Run the new tests to verify they fail**

Run: `swift test --filter "testSession2302|testSession2310|testManualEdit|testManualMerge"`
Expected: FAIL (missing `updateDiscoveredArabic`/`mergeDiscovered`, Session 23:02 fails label/prefix assertions, Session 23:10 fails count/prefix assertions).

- [ ] **Step 3: Implement `addDiscoveredReps` in `Sources/DhikrCore/FreeformSessionEngine.swift` and wire `DiscoveryConsensus`, super-phrase ordering, auto-merge, and edit/merge in `Sources/DhikrCore/FreeformDetectionPipeline.swift`**

1. In `FreeformSessionEngine.swift`: add `public func addDiscoveredReps(dhikrId: String, count: Int)` — guard `count > 0`; if `activeBlock?.dhikrId == dhikrId`, call `increment(activeId)` `count` times; else call `openDiscoveredBlock(dhikrId: dhikrId, initialCount: count)`.
2. In `FreeformDetectionPipeline.swift`:
   - Add `private var consensus = DiscoveryConsensus()`, seeded in `init(restoring:)` for every restored discovered block (`consensus.seed(id: block.dhikrId, arabic: arabic, occurrenceTexts: [arabic])`).
   - Extend `IngestResult` with `public let refinedDiscoveries: [String: String]` (default `[:]`) and `public let mergedInto: String?` (default `nil`).
   - In `ingestFinal(text:at:continuesPreviousSegment:)`:
     a. Compute `norm`, `scalars`, `finalDecode = decodeFinal(scalars: scalars)`, `coverage = coveredChars / scalars.count`.
     b. **Super-phrase ordering**: when `openSetEnabled && (coverage < 0.60 || engine.activeBlockId == nil)`, append `norm` to `buffer` (capturing `segmentStartInBuffer = max(0, buffer.compactCount - scalars.count)` after append) and run `RepetitionMiner.mine(buffer: buffer, knownCompactForms: knownForms, config: minerConfig)` **before** calling `engine.ingestFinal(intervals: path, at: time)`.
        - If `mine` returns `pattern`, filter out any interval in `path` whose segment-local range overlaps `pattern.occurrences` (shifted by `segmentStartInBuffer`) OR whose dhikr compact form is a proper prefix of `pattern.compact`. Commit only the surviving non-subsumed intervals (e.g., genuine straddle prefix blocks) to `engine.ingestFinal`, then proceed to step (d) for `pattern`.
        - If `mine` returns `nil`, commit all `path` intervals to `engine.ingestFinal` normally.
     c. When `openSetEnabled && coverage >= 0.60 && engine.activeBlockId != nil`, commit `path` to `engine.ingestFinal`, then call `updateRollingBuffer(...)` (existing uncovered-gap/reset path) and run `RepetitionMiner.mine(...)`.
     d. **Per-segment consensus recording** (for all committed within-segment matches of ephemeral `discoveredId`s in `finalDecode.ingestPath` where `interval.start >= segmentGlobalStart && interval.end <= segmentGlobalEnd`):
        - Map each interval's segment-local range to spaced words in `norm`, and extract its optional trailing uncovered gap up to the next decoded interval's start (or segment end) when non-empty and `<= max(8, needleCompactLen / 2)`.
        - Call `consensus.recordOccurrence(id: interval.dhikrId, matchedText: matchedWords, trailingGap: trailingGap)`.
        - For each touched ephemeral id, call `consensus.proposedRefinement(for: id, knownLibraryCompactForms: baseAdhkar.flatMap(\.compactForms), config: minerConfig)`. If a refined Arabic string is returned, replace `discoveredAdhkar[id]` in place (same `id`, `origin: .discovered`), set `refinedDiscoveries[id] = refined`, and mark `needlesDirty = true`.
     e. **Handling mined `pattern` (Auto-merge vs New Discovery):**
        - Check `discoveredAdhkar.values.sorted { $0.id < $1.id }` for the first existing ephemeral `target` where `DiscoveryConsensus.shouldAutoMerge(candidateArabic: pattern.arabic, into: target.arabic)`.
        - If found (auto-merge): call `engine.clearPending()`, `engine.addDiscoveredReps(dhikrId: target.id, count: pattern.occurrences.count)`, `consensus.mergeSamples(from: pattern.id, into: target.id, incomingTexts: pattern.occurrenceTexts)`, check `consensus.proposedRefinement(for: target.id, ...)` to upgrade `target` immediately if `pattern` is cleaner/longer, `buffer.drainPrefix(upToCompactOffset: pattern.consumedUpTo)`, rebuild needles if dirty, and return `IngestResult(decodedPath: committedPath, newlyDiscovered: nil, hadActivity: true, refinedDiscoveries: refinedDiscoveries, mergedInto: target.id)`.
        - If not found (new discovery): insert `ephemeral` into `discoveredAdhkar[pattern.id]`, call `consensus.seed(id: pattern.id, arabic: pattern.arabic, occurrenceTexts: pattern.occurrenceTexts)`, `rebuildNeedles()`, `engine.clearPending()`, `engine.openDiscoveredBlock(dhikrId: pattern.id, initialCount: pattern.occurrences.count)`, `buffer.drainPrefix(upToCompactOffset: pattern.consumedUpTo)`, and return `IngestResult(decodedPath: committedPath, newlyDiscovered: pattern, hadActivity: true, refinedDiscoveries: refinedDiscoveries, mergedInto: nil)`.
   - Implement `updateDiscoveredArabic(id:arabic:)`: trim `arabic`, guard `discoveredAdhkar[id] != nil && ArabicNormalize.compact(trimmed).count >= CandidateExtractor.minimumFormLength`, update `discoveredAdhkar[id]` in place, call `consensus.lock(id: id, arabic: trimmed)`, `rebuildNeedles()`, return `true`.
   - Implement `mergeDiscovered(from:into:)`: guard `sourceId != targetId`, `discoveredAdhkar[sourceId] != nil`, target exists in `discoveredAdhkar` or `baseAdhkar`; remove `sourceId` from `discoveredAdhkar`; if `discoveredAdhkar[targetId] != nil`, call `consensus.mergeSamples(from: sourceId, into: targetId, incomingTexts: [])`, else `consensus.remove(id: sourceId)`; call `engine.migrateBlock(from: sourceId, to: targetId)`; `rebuildNeedles()`; return `true`.
   - Update `promoteDiscovered` to also call `consensus.remove(id: discoveredId)`.

- [ ] **Step 4: Run the full unit test suite to verify Task 3 passes**

Run: `swift test`
Expected: PASS (all existing 158 tests + Task 1 + Task 2 + Task 3 tests passing).

- [ ] **Step 5: Commit Task 3**

```bash
git add Sources/DhikrCore/FreeformSessionEngine.swift Sources/DhikrCore/FreeformDetectionPipeline.swift Tests/DhikrCoreTests/OpenSetRepetitionTests.swift
git commit -m "feat(pipeline): wire self-correcting consensus, auto-merge, super-phrase ordering, and edit/merge API"
```

---

### Task 4: Persistence Coherence & Lightweight Edit/Merge UI

**Files:**
- Modify: `Sources/DhikrCore/DhikrStore.swift:127-143`
- Modify: `Sources/DhikrApp/SessionController.swift:122-145,470-505,707-727`
- Modify: `Sources/DhikrApp/Panel/SessionPanelView.swift:610-698`
- Test: `Tests/DhikrCoreTests/StoreTests.swift`

**Interfaces:**
- Consumes: `FreeformDetectionPipeline.IngestResult` (`refinedDiscoveries`, `mergedInto`), `FreeformDetectionPipeline.updateDiscoveredArabic(id:arabic:)`, `FreeformDetectionPipeline.mergeDiscovered(from:into:)`
- Produces:
  - `DhikrStore.updateDiscoveredLabels(_ discoveredLabels: [String: String], on date: Date = Date())`
  - `DhikrStore.mergeLoggedWatermark(_ watermark: inout [String: Int], from sourceId: String, into targetId: String)`
  - `SessionController.editDiscoveredArabic(discoveredId: String, arabic: String)`
  - `SessionController.mergeDiscovered(from sourceId: String, into targetId: String)`

- [ ] **Step 1: Write the failing store & watermark tests in `Tests/DhikrCoreTests/StoreTests.swift`**

Add tests pinning `DhikrStore.updateDiscoveredLabels` (coherence on End→Resume→Edit→End without changing totals) and `DhikrStore.mergeLoggedWatermark` (summing watermarks without double-logging):

```swift
func testUpdateDiscoveredLabelsRefreshesExistingDayLogWithoutChangingTotals() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = DhikrStore(dir: dir)
    let date = Date(timeIntervalSince1970: 1_764_201_600)

    store.logCounts(["discovered-abc": 5], discoveredLabels: ["discovered-abc": "استغفر الله العظيم الا الله غفور"], on: date)
    store.updateDiscoveredLabels(["discovered-abc": "استغفر الله العظيم ان الله غفور رحيم"], on: date)

    let log = store.dayLog(for: date)
    XCTAssertEqual(log.total, 5)
    XCTAssertEqual(log.totalByDhikr["discovered-abc"], 5)
    XCTAssertEqual(log.discoveredLabels?["discovered-abc"], "استغفر الله العظيم ان الله غفور رحيم")
}

func testUpdateDiscoveredLabelsIsNoOpWhenDayFileDoesNotExist() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = DhikrStore(dir: dir)
    let date = Date(timeIntervalSince1970: 1_764_201_600)

    store.updateDiscoveredLabels(["discovered-abc": "رب زدني علما"], on: date)

    let log = store.dayLog(for: date)
    XCTAssertEqual(log.total, 0)
    XCTAssertNil(log.discoveredLabels)
}

func testMergeDiscoveredWatermarksSumWithoutDoubleLogging() {
    var watermark: [String: Int] = ["discovered-a": 4, "discovered-b": 7]
    DhikrStore.mergeLoggedWatermark(&watermark, from: "discovered-a", into: "discovered-b")

    XCTAssertNil(watermark["discovered-a"])
    XCTAssertEqual(watermark["discovered-b"], 11)
}
```

- [ ] **Step 2: Run the new store tests to verify they fail**

Run: `swift test --filter "testUpdateDiscoveredLabels|testMergeDiscoveredWatermarksSumWithoutDoubleLogging"`
Expected: FAIL with compile error (`value of type 'DhikrStore' has no member 'updateDiscoveredLabels'` / `'mergeLoggedWatermark'`).

- [ ] **Step 3: Implement `DhikrStore.updateDiscoveredLabels`, `DhikrStore.mergeLoggedWatermark`, `SessionController` edit/merge/logging wiring, and `SessionPanelView` inline edit + merge menu**

1. In `Sources/DhikrCore/DhikrStore.swift`:
   - Add `public func updateDiscoveredLabels(_ discoveredLabels: [String: String], on date: Date = Date())`: read `day-\(Self.dayKey(date)).json`; if missing or `discoveredLabels.isEmpty`, return without creating a file. For each `(id, label)` where `log.totalByDhikr[id] != nil || log.discoveredLabels?[id] != nil`, set `labels[id] = label` and write back atomically if changed.
   - Add `public static func mergeLoggedWatermark(_ watermark: inout [String: Int], from sourceId: String, into targetId: String)`: guard `sourceId != targetId`; if `let logged = watermark.removeValue(forKey: sourceId)` { `watermark[targetId, default: 0] += logged` }.
2. In `Sources/DhikrApp/SessionController.swift`:
   - In `handleFreeformTranscript`: log `"refined"` (`"\(id) arabic=\(arabic)"`) for each entry in `result.refinedDiscoveries`, and `"merged"` (`"into=\(targetId)"`) when `result.mergedInto != nil`.
   - In `finalizeCounts`: after the `if !deltas.isEmpty { store.logCounts(...) }` block, if `!pipeline.discoveredAdhkar.isEmpty`, call `store.updateDiscoveredLabels(pipeline.discoveredAdhkar.mapValues(\.arabic))` so resumed sessions with refined/edited labels but zero new counts still refresh `DayLog`.
   - Add `func editDiscoveredArabic(discoveredId: String, arabic: String)`: calls `pipeline.updateDiscoveredArabic(id: discoveredId, arabic: arabic)`; if true and `freeformLoggedWatermark[discoveredId] != nil`, calls `store.updateDiscoveredLabels([discoveredId: pipeline.displayArabic(for: discoveredId) ?? arabic])`; calls `publishFreeform()`.
   - Add `func mergeDiscovered(from sourceId: String, into targetId: String)`: calls `pipeline.mergeDiscovered(from: sourceId, into: targetId)`; if true, calls `DhikrStore.mergeLoggedWatermark(&freeformLoggedWatermark, from: sourceId, into: targetId)`; logs `"merged"` (`"manual \(sourceId)->\(targetId)"`); calls `publishFreeform()`.
   - Update `saveDiscoveredDhikr` to call `DhikrStore.mergeLoggedWatermark(&freeformLoggedWatermark, from: discoveredId, into: savedId)` as well.
3. In `Sources/DhikrApp/Panel/SessionPanelView.swift`:
   - Add `@State private var editingDiscoveredId: String?` and `@State private var editingDiscoveredDraft = ""`.
   - In `freeformSession`, when `ff.activeIsDiscovered` is true:
     - If `editingDiscoveredId == active.dhikrId`: render a compact inline RTL `TextField` bound to `$editingDiscoveredDraft` plus small `"Apply"` (disabled when `ArabicNormalize.compact(editingDiscoveredDraft).count < CandidateExtractor.minimumFormLength`) and `"Cancel"` buttons.
     - Otherwise: render `HStack(spacing: 6)` with `"Save to Library"` and `"Edit"` (`.buttonStyle(.bordered)`, `.controlSize(.small)`).
   - On discovered chips in the totals strip (`id.hasPrefix("discovered-")`): attach `.contextMenu` with `"Edit Phrase"`, `"Save to Library"`, and (when other tracked IDs exist in `ff.totalsByDhikr`) a `Menu("Merge into…")` listing each other tracked `targetId` labeled by `freeformTotalsLabel(for: targetId, ff: ff)` calling `controller.mergeDiscovered(from: id, into: targetId)`.

- [ ] **Step 4: Run `swift test` and `swift build` to verify DhikrCore and DhikrApp compile and pass**

Run: `swift test && swift build`
Expected: PASS (all unit tests pass and `DhikrApp` compiles cleanly with zero warnings/errors).

- [ ] **Step 5: Commit Task 4**

```bash
git add Sources/DhikrCore/DhikrStore.swift Sources/DhikrApp/SessionController.swift Sources/DhikrApp/Panel/SessionPanelView.swift Tests/DhikrCoreTests/StoreTests.swift
git commit -m "feat(app): persist refined discovery labels and add inline edit/merge controls"
```

---

### Task 5: Eval Harness Diagnostics, Permanent Corpus Gates, & Real-Recording Validation

**Files:**
- Modify: `eval/harness/pipeline_eval.swift:77-92,262-295`
- Modify: `eval/harness/make_openset_corpus.py:75-115`
- Modify: `eval/harness/run-corpus.sh:202-261`

**Interfaces:**
- Consumes: `FreeformDetectionPipeline.IngestResult` (`refinedDiscoveries`, `mergedInto`), `FreeformDetectionPipeline.displayArabic(for:)`
- Produces: 3 new permanent synthetic corpus gates (`runon-clean-x10`, `rotation-waw-x8`, `blurred-first-reps-x10`) bringing `run-corpus.sh` to 33/33 in both `PIPELINE_OPENSET=1` and `PIPELINE_OPENSET=0` modes.

- [ ] **Step 1: Update `eval/harness/pipeline_eval.swift` to print live refinements/merges and final labels**

1. In the `.finalTranscript` loop, log `→ refined at ...` for each entry in `result.refinedDiscoveries` and `→ merged at ... into <id>` when `result.mergedInto != nil`.
2. In `printFreeformSummary`, resolve each discovered id's final label via `ffPipeline.displayArabic(for: discovery.id) ?? discovery.arabic` (not the stale birth-time `discovery.arabic`) and print only surviving active discoveries (`ffPipeline.discoveredAdhkar[discovery.id] != nil`).

- [ ] **Step 2: Add 3 deterministic synthetic regression cases to `eval/harness/make_openset_corpus.py` and gate them in `eval/harness/run-corpus.sh`**

1. In `eval/harness/make_openset_corpus.py`:
   - Synthesize trimmed reference clips:
     - `"istighfar-ghafur"`: `"استغفر الله العظيم ان الله غفور رحيم"`
     - `"istighfar-ghafur-waw"`: `"واستغفر الله العظيم ان الله غفور رحيم"`
     - `"istighfar-ghafur-short"`: `"استغفر الله العظيم ان الله غفور"` (simulating species A tail drop on first 2 reps)
   - Generate:
     - `runon-clean-x10.wav`: `chain([(refs["istighfar-ghafur"], 10)], gap_ms=100)` (tight gapless recitation that triggers 3.5+ rep 14s segments — species B gate).
     - `rotation-waw-x8.wav`: alternating `istighfar-ghafur-waw` and `istighfar-ghafur` × 4 pairs (8 reps total — species C/D gate).
     - `blurred-first-reps-x10.wav`: 2 reps of `istighfar-ghafur-short` followed by 8 reps of `istighfar-ghafur` (species A + self-correction gate).
2. In `eval/harness/run-corpus.sh`:
   - Gate `runon-clean-x10`: in `OPENSET_MODE=1`, require `blocks=1`, `discoveries=1`, `count` in `9..10`, zero `istighfar-alazim-plain` count, AND discovered arabic length `<= 42` chars (proving no 47-char run-on!). In `OPENSET_MODE=0`, require `discoveries=0` and zero `discovered-*` totals.
   - Gate `rotation-waw-x8`: in `OPENSET_MODE=1`, require `blocks=1`, `discoveries=1`, `count` in `7..8`, zero `istighfar-alazim-plain` count. In `OPENSET_MODE=0`, require `discoveries=0` and zero `discovered-*` totals.
   - Gate `blurred-first-reps-x10`: in `OPENSET_MODE=1`, require `blocks=1`, `discoveries=1`, `count` in `9..10`, zero `istighfar-alazim-plain` count. In `OPENSET_MODE=0`, require `discoveries=0` and zero `discovered-*` totals.

- [ ] **Step 3: Rebuild the harness and run full corpus validation in BOTH ablation modes**

Run:
```bash
./eval/harness/build.sh
./eval/harness/run-corpus.sh
PIPELINE_OPENSET=0 ./eval/harness/run-corpus.sh
```
Expected:
- `33 passed, 0 failed` with `PIPELINE_OPENSET=1`
- `33 passed, 0 failed` with `PIPELINE_OPENSET=0`
- `LATENCY_CHECK: PASS` (median `<= 2.0s`, max `<= 3.0s`)

- [ ] **Step 4: Replay the real session recordings from §3 and verify `./build.sh`**

Run:
```bash
.build/evalharness/pipeline_eval "$HOME/Library/Application Support/Dhikr/recordings/session-2026-11-27T23-02-37Z.wav" freeform
.build/evalharness/pipeline_eval "$HOME/Library/Application Support/Dhikr/recordings/session-2026-11-27T23-10-35Z.wav" freeform
.build/evalharness/pipeline_eval "$HOME/Library/Application Support/Dhikr/recordings/session-2026-11-27T22-57-05Z.wav" freeform
./build.sh
```
Expected:
- `23-02-37Z.wav`: 1 discovery (no duplicate), refined label `استغفر الله العظيم ان الله غفور رحيم`, zero premature `istighfar-alazim-plain` block.
- `23-10-35Z.wav`: 1 discovery, label `استغفر الله العظيم ان الله غفور رحيم` (NOT the 47-char run-on), count `>= 15` (up from 11), zero premature `istighfar-alazim-plain` block.
- `22-57-05Z.wav`: 0 discoveries.
- `./build.sh`: exits 0, universal slices `minos 14.0` / `sdk >= 26`, signed with `"Dhikr Development"`.

- [ ] **Step 5: Commit Task 5**

```bash
git add eval/harness/pipeline_eval.swift eval/harness/make_openset_corpus.py eval/harness/run-corpus.sh
git commit -m "test(harness): add run-on, conjunction-rotation, and blurred-birth open-set gates"
```
