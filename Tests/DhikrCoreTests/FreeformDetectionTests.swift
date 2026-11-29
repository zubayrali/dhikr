import XCTest
@testable import DhikrCore

/// Pinned behaviors of the three-stage free-form detection core (spec §4).
/// The straddle/compound tests encode the verified experiments that killed
/// greedy scanning and naive longest-match.
final class FreeformDetectionTests: XCTestCase {

    // Fixtures: a small library with the prefix-collision family plus a compound.
    private func makeLibrary() -> [Dhikr] {
        [
            Dhikr(id: "subhanallah", arabic: "سبحان الله", transliteration: "", defaultTarget: 33),
            Dhikr(id: "alhamdulillah", arabic: "الحمد لله", transliteration: "", defaultTarget: 33),
            Dhikr(id: "subhanallah-wabihamdih", arabic: "سبحان الله وبحمده", transliteration: "", defaultTarget: 100),
            Dhikr(id: "subhanallah-alazim", arabic: "سبحان الله العظيم", transliteration: "", defaultTarget: 100),
            Dhikr(id: "bukhari-compound", arabic: "سبحان الله وبحمده سبحان الله العظيم", transliteration: "", defaultTarget: 100),
        ]
    }

    private func utf16(_ s: String) -> [UInt16] { Array(ArabicNormalize.compact(s).utf16) }

    private func extract(_ text: String, adhkar: [Dhikr]) -> [MatchCandidate] {
        CandidateExtractor(adhkar: adhkar).extract(compactTranscript: utf16(text))
    }

    private func decodePath(_ text: String, adhkar: [Dhikr]) -> [DecodedInterval] {
        let scalars = utf16(text)
        var candidates = CandidateExtractor(adhkar: adhkar).extract(compactTranscript: scalars)
        candidates = SuffixVerifier.filter(
            candidates: candidates, transcript: scalars,
            relations: SuffixVerifier.relations(adhkar: adhkar))
        return FreeformDecoder.decode(candidates: candidates)
    }

    // MARK: - Stage 1: extraction

    func testExtractionFindsBothReps() {
        let adhkar = makeLibrary()
        let text = "سبحان الله سبحان الله"
        let candidates = extract(text, adhkar: adhkar)
        let subs = candidates.filter { $0.dhikrId == "subhanallah" }
        // at least two distinct start positions for the two reps
        XCTAssertGreaterThanOrEqual(Set(subs.map(\.start)).count, 2,
            "two reps must produce candidates at two positions, got \(subs)")
    }

    func testExtractionEmitsOverlappingEvidenceWithoutConsuming() {
        let adhkar = makeLibrary()
        // one rep of wabihamdih: both the prefix and extension forms must emit
        let candidates = extract("سبحان الله وبحمده", adhkar: adhkar)
        XCTAssertTrue(candidates.contains { $0.dhikrId == "subhanallah" })
        XCTAssertTrue(candidates.contains { $0.dhikrId == "subhanallah-wabihamdih" })
    }

    // MARK: - Stage 2: decode — the theft experiments

    /// The decisive experiment (spec §2): a clean straddle — subhanallah flowing
    /// straight into alhamdulillah. Naive longest-match consumes 13 chars at
    /// dist=3 with ZERO noise, eating 4 chars of the next dhikr. The decode must
    /// attribute both correctly.
    func testCleanStraddleAttributesBothDhikrCorrectly() {
        let adhkar = makeLibrary()
        let path = decodePath("سبحان الله الحمد لله", adhkar: adhkar)
        let ids = path.map(\.dhikrId)
        XCTAssertEqual(ids, ["subhanallah", "alhamdulillah"],
            "clean straddle must decode as the two real dhikr, got \(ids)")
    }

    /// Repeated straddles: 3 reps each without pause.
    func testRepeatedStraddleCountsThreeEach() {
        let adhkar = makeLibrary()
        let text = "سبحان الله سبحان الله سبحان الله الحمد لله الحمد لله الحمد لله"
        let path = decodePath(text, adhkar: adhkar)
        let counts = Dictionary(grouping: path, by: \.dhikrId).mapValues(\.count)
        XCTAssertEqual(counts["subhanallah"], 3)
        XCTAssertEqual(counts["alhamdulillah"], 3)
        XCTAssertNil(counts["subhanallah-wabihamdih"], "no theft into extension forms")
        XCTAssertNil(counts["subhanallah-alazim"], "no theft into extension forms")
    }

    /// Genuine wabihamdih recitation must attribute to the extension, not the prefix.
    func testGenuineExtensionWins() {
        let adhkar = makeLibrary()
        let path = decodePath("سبحان الله وبحمده سبحان الله وبحمده", adhkar: adhkar)
        XCTAssertEqual(path.map(\.dhikrId), ["subhanallah-wabihamdih", "subhanallah-wabihamdih"])
    }

    /// Compound containment (spec §2): one rep of the Bukhari compound contains
    /// exactly 2 atomic subhanallah alignments — without containment-aware decode
    /// it counts 20 for 10 reps. The decode must prefer the single compound.
    func testBukhariCompoundCountsAsOneUnit() {
        let adhkar = makeLibrary()
        let path = decodePath("سبحان الله وبحمده سبحان الله العظيم", adhkar: adhkar)
        // Exactly one interpretation should dominate: either the compound as one
        // unit or its two immediate components — but NEVER stray atomics counting
        // the same text twice.
        let total = path.count
        let ids = Set(path.map(\.dhikrId))
        if ids == ["bukhari-compound"] {
            XCTAssertEqual(total, 1, "compound = one rep unit")
        } else {
            // acceptable alternative: the two real components in order, no overlap,
            // no bare atomic subhanallah double-counts inside compound text
            XCTAssertEqual(path.map(\.dhikrId), ["subhanallah-wabihamdih", "subhanallah-alazim"],
                "components are acceptable; atomic double-counts are not — got \(path.map(\.dhikrId))")
        }
    }

    /// Noise text — Arabic news — must produce empty or negligible decodes.
    func testNoiseProducesNoConfidentPath() {
        let adhkar = makeLibrary()
        let path = decodePath("أعلنت وزارة الخارجية اليوم عن اجتماع جديد", adhkar: adhkar)
        XCTAssertTrue(path.isEmpty, "news text must not decode into dhikr, got \(path)")
    }

    // MARK: - Stage 3: session engine

    private func ingest(_ engine: FreeformSessionEngine, text: String, adhkar: [Dhikr], time: TimeInterval) {
        engine.ingestFinal(intervals: decodePath(text, adhkar: adhkar), at: time)
    }

    /// Cold-start gate: a single exact match — even at similarity 1.0 — opens NO
    /// block. Casual Arabic and Quran contain exact matches; no threshold can
    /// reject them (spec §2).
    func testSingleExactMatchOpensNoBlock() {
        let adhkar = makeLibrary()
        let engine = FreeformSessionEngine(adhkar: adhkar)
        ingest(engine, text: "سبحان الله", adhkar: adhkar, time: 0)
        XCTAssertTrue(engine.blocks.isEmpty, "one rep must never open a block")
    }

    /// Two rhythmically-adjacent reps open the block committing count=2 atomically.
    func testTwoRhythmicRepsOpenBlockAtCountTwo() {
        let adhkar = makeLibrary()
        let engine = FreeformSessionEngine(adhkar: adhkar)
        ingest(engine, text: "سبحان الله سبحان الله", adhkar: adhkar, time: 0)
        XCTAssertEqual(engine.blocks.count, 1)
        XCTAssertEqual(engine.blocks.first?.count, 2)
        XCTAssertEqual(engine.blocks.first?.dhikrId, "subhanallah")
    }

    /// Two reps separated by a long silence are NOT rhythmically adjacent.
    func testNonAdjacentRepsDoNotOpen() {
        let adhkar = makeLibrary()
        let engine = FreeformSessionEngine(adhkar: adhkar)
        ingest(engine, text: "سبحان الله", adhkar: adhkar, time: 0)
        ingest(engine, text: "سبحان الله", adhkar: adhkar, time: 30)
        XCTAssertTrue(engine.blocks.isEmpty, "reps 30s apart are not rhythmic")
    }

    /// Within an open block counting is fully live per-rep.
    func testOpenBlockCountsEveryRep() {
        let adhkar = makeLibrary()
        let engine = FreeformSessionEngine(adhkar: adhkar)
        ingest(engine, text: "سبحان الله سبحان الله سبحان الله سبحان الله", adhkar: adhkar, time: 0)
        XCTAssertEqual(engine.blocks.first?.count, 4)
    }

    /// k=1 exception: long distinctive forms open immediately at high similarity.
    func testLongFormOpensImmediately() {
        var adhkar = makeLibrary()
        adhkar.append(Dhikr(
            id: "hasbunallah-long", arabic: "حسبنا الله ونعم الوكيل نعم المولى ونعم النصير",
            transliteration: "", defaultTarget: 100))
        let engine = FreeformSessionEngine(adhkar: adhkar)
        // compact length of this form is ≥ 28 chars
        XCTAssertGreaterThanOrEqual(ArabicNormalize.compact("حسبنا الله ونعم الوكيل نعم المولى ونعم النصير").count, 28)
        ingest(engine, text: "حسبنا الله ونعم الوكيل نعم المولى ونعم النصير", adhkar: adhkar, time: 0)
        XCTAssertEqual(engine.blocks.first?.dhikrId, "hasbunallah-long")
        XCTAssertEqual(engine.blocks.first?.count, 1)
    }

    /// Quranic wirds are long enough for the k=1 shortcut but must still use the
    /// repetition gate: one recitation during prayer or Quran reading is not a wird.
    func testRepetitionRequiredLongFormDoesNotOpenImmediatelyButCountsRhythmicReps() {
        let text = "قل هو الله أحد الله الصمد لم يلد ولم يولد ولم يكن له كفوا أحد"
        let dhikr = Dhikr(
            id: "surah-al-ikhlas",
            arabic: text,
            transliteration: "Surah Al-Ikhlas",
            defaultTarget: 3,
            requiresRepetition: true
        )
        let adhkar = [dhikr]
        let engine = FreeformSessionEngine(adhkar: adhkar)

        ingest(engine, text: text, adhkar: adhkar, time: 0)
        XCTAssertTrue(engine.blocks.isEmpty, "a repetition-gated long form must never open at k=1")

        ingest(engine, text: text, adhkar: adhkar, time: 1)
        XCTAssertEqual(engine.blocks.count, 1)
        XCTAssertEqual(engine.blocks.first?.dhikrId, "surah-al-ikhlas")
        XCTAssertEqual(engine.blocks.first?.count, 2)
    }

    /// Follow-the-flow: mid-segment straddle opens blocks in order; returning to
    /// an earlier dhikr opens a NEW block; totals aggregate (spec §5).
    func testFollowTheFlowBlocksAndTotals() {
        let adhkar = makeLibrary()
        let engine = FreeformSessionEngine(adhkar: adhkar)
        ingest(engine, text: "سبحان الله سبحان الله سبحان الله", adhkar: adhkar, time: 0)
        ingest(engine, text: "الحمد لله الحمد لله الحمد لله", adhkar: adhkar, time: 5)
        ingest(engine, text: "سبحان الله سبحان الله", adhkar: adhkar, time: 10)
        XCTAssertEqual(engine.blocks.count, 3, "return re-opens a new block")
        XCTAssertEqual(engine.blocks.map(\.dhikrId), ["subhanallah", "alhamdulillah", "subhanallah"])
        XCTAssertEqual(engine.totalsByDhikr["subhanallah"], 5)
        XCTAssertEqual(engine.totalsByDhikr["alhamdulillah"], 3)
    }

    /// Hysteresis: extension block open, blurred bare-prefix reps absorb into it.
    func testBlurredBarePrefixAbsorbsIntoExtensionBlock() {
        let adhkar = makeLibrary()
        let engine = FreeformSessionEngine(adhkar: adhkar)
        // open extension block with two genuine reps
        ingest(engine, text: "سبحان الله وبحمده سبحان الله وبحمده", adhkar: adhkar, time: 0)
        XCTAssertEqual(engine.blocks.first?.dhikrId, "subhanallah-wabihamdih")
        XCTAssertEqual(engine.blocks.first?.count, 2)
        // blurred reps: tail dropped — decode sees only the bare prefix. Absorption
        // must count them into the EXTENSION block, never open an atomic one.
        // (slightly-fuzzy bare text simulates mumbled-tail recitation)
        ingest(engine, text: "سبحان الله", adhkar: adhkar, time: 5)
        XCTAssertEqual(engine.blocks.count, 1, "bare prefix must not open an atomic block")
        XCTAssertEqual(engine.blocks.first?.count, 3, "absorbed into the extension block")
    }

    /// A bare-prefix streak means consecutive bare evidence. A genuine full
    /// extension rep interleaved between blurred bares proves the user is still
    /// on the extension and must reset that streak; otherwise sparse tail-drops
    /// accumulate into a false atomic switch.
    func testInterleavedExtensionRepResetsBarePrefixStreak() {
        let adhkar = makeLibrary()
        let engine = FreeformSessionEngine(adhkar: adhkar)
        ingest(engine, text: "سبحان الله وبحمده سبحان الله وبحمده", adhkar: adhkar, time: 0)
        XCTAssertEqual(engine.blocks.first?.dhikrId, "subhanallah-wabihamdih")
        XCTAssertEqual(engine.blocks.first?.count, 2)

        ingest(engine, text: "سبحان الله", adhkar: adhkar, time: 5)
        XCTAssertEqual(engine.blocks.first?.count, 3)
        ingest(engine, text: "سبحان الله وبحمده", adhkar: adhkar, time: 7)
        XCTAssertEqual(engine.blocks.first?.count, 4)
        ingest(engine, text: "سبحان الله", adhkar: adhkar, time: 9)

        XCTAssertEqual(engine.blocks.count, 1, "interleaved extension evidence must prevent an atomic block")
        XCTAssertEqual(engine.blocks.first?.count, 5, "the second bare rep is fresh streak evidence, not a continuation")
    }

    /// The streak reset must also discard uncommitted atomic-prefix pending
    /// evidence. Otherwise a bare,bare,full sequence leaves one stale atomic
    /// rep in pending even though the trailing full extension proves the user
    /// never switched, and the next blurred bares open an atomic block too early.
    func testInterleavedExtensionRepClearsAtomicPendingEvidence() {
        let adhkar = makeLibrary()
        let engine = FreeformSessionEngine(adhkar: adhkar)
        ingest(engine, text: "سبحان الله وبحمده سبحان الله وبحمده", adhkar: adhkar, time: 0)
        XCTAssertEqual(engine.blocks.first?.count, 2)

        ingest(engine, text: "سبحان الله سبحان الله سبحان الله وبحمده", adhkar: adhkar, time: 5)
        XCTAssertEqual(engine.blocks.count, 1)
        XCTAssertEqual(engine.blocks.first?.count, 5, "the ambiguous bare rep must be reabsorbed once extension evidence arrives")

        ingest(engine, text: "سبحان الله", adhkar: adhkar, time: 7)
        XCTAssertEqual(engine.blocks.first?.count, 6)
        ingest(engine, text: "سبحان الله", adhkar: adhkar, time: 9)

        XCTAssertEqual(engine.blocks.count, 1, "stale pre-extension pending evidence must not accelerate an atomic switch")
        XCTAssertEqual(engine.blocks.first?.count, 6)
    }

    /// Regression for a saved custom discovery overlapping a builtin: exact
    /// `الحمد لله وشكر لله` recitation can intermittently decode as only its
    /// builtin `الحمد لله` prefix when Nawah drops/blurs the tail. So long as
    /// full extension reps keep appearing, those bare decodes are blur evidence
    /// for the custom block, not repetitions of the builtin.
    func testSavedCustomExtensionKeepsInterleavedBarePrefixBlur() {
        let atomic = Dhikr(id: "alhamdulillah", arabic: "الحمد لله", transliteration: "", defaultTarget: 33)
        let custom = Dhikr(id: "custom-shukr", arabic: "الحمد لله وشكر لله", transliteration: "", defaultTarget: 100, origin: .discovered)
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [atomic, custom])
        let full = "الحمد لله وشكر لله"
        let bare = "الحمد لله"

        _ = pipeline.ingestFinal(text: [full, full].joined(separator: " "), at: 0)
        XCTAssertEqual(pipeline.engine.activeBlock?.dhikrId, custom.id)
        XCTAssertEqual(pipeline.engine.activeBlock?.count, 2)

        _ = pipeline.ingestFinal(text: bare, at: 1)
        _ = pipeline.ingestFinal(text: full, at: 2)
        _ = pipeline.ingestFinal(text: bare, at: 3)

        XCTAssertEqual(pipeline.engine.blocks.count, 1, "interleaved full reps must prevent a false atomic block")
        XCTAssertEqual(pipeline.engine.blocks.first?.dhikrId, custom.id)
        XCTAssertEqual(pipeline.engine.blocks.first?.count, 5)
        XCTAssertNil(pipeline.engine.totalsByDhikr[atomic.id])
    }

    /// Hysteresis fall-through: consecutive CLEAN bare reps defeat absorption and
    /// the atomic dhikr eventually opens its own block (spec: genuine prefix-ward
    /// switches are rare but must terminate absorption).
    func testCleanBareStreakDefeatsAbsorption() {
        let adhkar = makeLibrary()
        let engine = FreeformSessionEngine(adhkar: adhkar)
        ingest(engine, text: "سبحان الله وبحمده سبحان الله وبحمده", adhkar: adhkar, time: 0)
        XCTAssertEqual(engine.blocks.first?.count, 2)
        // first clean bare: absorbed (streak 1 < threshold 2)
        ingest(engine, text: "سبحان الله", adhkar: adhkar, time: 5)
        XCTAssertEqual(engine.blocks.count, 1)
        XCTAssertEqual(engine.blocks.first?.count, 3)
        // second clean bare: streak reached — NOT absorbed; goes to atomic pending
        ingest(engine, text: "سبحان الله", adhkar: adhkar, time: 7)
        XCTAssertEqual(engine.blocks.count, 1, "streak-evidence rep goes to pending, not extension")
        XCTAssertEqual(engine.blocks.first?.count, 3)
        // third: pending pair completes — atomic block opens at count 2
        ingest(engine, text: "سبحان الله", adhkar: adhkar, time: 9)
        XCTAssertEqual(engine.blocks.count, 2, "genuine switch eventually opens the atomic block")
        XCTAssertEqual(engine.blocks.last?.dhikrId, "subhanallah")
    }

    /// Milestones fire on cumulative per-dhikr crossings — across blocks.
    func testMilestonesCumulativeAcrossBlocks() {
        let adhkar = makeLibrary()
        let engine = FreeformSessionEngine(adhkar: adhkar)
        var milestones: [(String, Int)] = []
        engine.onMilestone = { milestones.append(($0, $1)) }
        let ten = Array(repeating: "سبحان الله", count: 10).joined(separator: " ")
        // 20 reps in first sitting
        ingest(engine, text: ten, adhkar: adhkar, time: 0)
        ingest(engine, text: ten, adhkar: adhkar, time: 20)
        XCTAssertEqual(engine.totalsByDhikr["subhanallah"], 20)
        XCTAssertFalse(milestones.contains { $0.1 == 33 })
        // switch away and back — cumulative crossing still fires at 33+
        ingest(engine, text: Array(repeating: "الحمد لله", count: 3).joined(separator: " "), adhkar: adhkar, time: 40)
        ingest(engine, text: ten, adhkar: adhkar, time: 60)
        ingest(engine, text: Array(repeating: "سبحان الله", count: 5).joined(separator: " "), adhkar: adhkar, time: 80)
        XCTAssertEqual(engine.totalsByDhikr["subhanallah"], 35)
        XCTAssertTrue(milestones.contains { $0 == ("subhanallah", 33) },
            "cumulative crossing must fire even though split across blocks")
        XCTAssertEqual(milestones.filter { $0 == ("subhanallah", 33) }.count, 1, "fires once")
    }

    /// Taps before any block opens are rejected; after, they increment the active block.
    func testTapSemantics() {
        let adhkar = makeLibrary()
        let engine = FreeformSessionEngine(adhkar: adhkar)
        XCTAssertFalse(engine.tap(), "no block — tap cannot attribute")
        ingest(engine, text: "سبحان الله سبحان الله", adhkar: adhkar, time: 0)
        XCTAssertTrue(engine.tap())
        XCTAssertEqual(engine.blocks.first?.count, 3)
    }

    // MARK: - oracle consistency (spec risk register)

    /// On pure single-dhikr input the decode must agree with the guided-mode
    /// matcher — the fuzz oracle. Blurred reps included.
    func testDecodeConsistentWithGuidedOracle() {
        let adhkar = makeLibrary()
        let texts = [
            "سبحان الله سبحان الله سبحان الله",
            "سبحان الله سبحان اللة سبحان الله",   // one blurred rep (ه→ة→ه normalization aside, substitution)
            "الحمد لله الحمد لله",
        ]
        for text in texts {
            let compact = ArabicNormalize.compact(text)
            let guided = DhikrMatcher.bestMatch(
                compactTranscript: compact,
                compactTargets: Dhikr(id: "subhanallah", arabic: "سبحان الله", transliteration: "", defaultTarget: 33).compactForms
            )
            let path = decodePath(text, adhkar: adhkar)
            if text.contains("سبحان") {
                let subCount = path.filter { $0.dhikrId == "subhanallah" }.count
                if let guidedCount = guided?.count, text.contains("الحمد") == false {
                    XCTAssertEqual(subCount, guidedCount,
                        "decode must agree with guided oracle on single-dhikr input '\(text)'")
                }
            }
        }
    }


    func testExtractionPerformanceBenchmark() {
        let adhkar = DhikrLibrary.adhkar
        let extractor = CandidateExtractor(adhkar: adhkar)
        // worst realistic case: a 14s capped segment of continuous fast recitation,
        // roughly 400 compact chars, against the full 33-dhikr library
        let rep = ArabicNormalize.compact("سبحان الله وبحمده ")
        var text = ""
        while text.count < 400 { text += rep }
        let scalars = Array(text.utf16)
        let start = Date()
        var total = 0
        for _ in 0..<20 {
            total += extractor.extract(compactTranscript: scalars).count
        }
        let elapsed = Date().timeIntervalSince(start) / 20
        print("EXTRACTION_BENCH: \(elapsed * 1000)ms per 400-char segment, \(total) candidates")
        // the real budget is release-mode (measured 2.5ms) — debug numerics run
        // ~100x slower in Swift, so the gate is relaxed there but still catches
        // order-of-magnitude regressions
        #if DEBUG
        XCTAssertLessThan(elapsed, 0.8, "extraction regression (debug budget)")
        #else
        XCTAssertLessThan(elapsed, 0.050, "extraction must stay far below segment cadence")
        #endif
    }

    /// Restore: blocks and counts survive; milestones already crossed do not
    /// refire; counting continues live after restore.
    func testRestorePreservesBlocksCountsAndMilestoneMemory() {
        let adhkar = makeLibrary()
        let engine = FreeformSessionEngine(adhkar: adhkar)
        let thirty5 = Array(repeating: "سبحان الله", count: 35).joined(separator: " ")
        ingest(engine, text: thirty5, adhkar: adhkar, time: 0)
        XCTAssertEqual(engine.totalsByDhikr["subhanallah"], 35)
        let snapshot = engine.blocks.map { FreeformBlock(id: $0.id, dhikrId: $0.dhikrId, count: $0.count) }

        let restored = FreeformSessionEngine(adhkar: adhkar, restoring: snapshot)
        var milestones: [(String, Int)] = []
        restored.onMilestone = { milestones.append(($0, $1)) }
        XCTAssertEqual(restored.totalsByDhikr["subhanallah"], 35)
        XCTAssertEqual(restored.activeBlock?.dhikrId, "subhanallah")
        // continue reciting: count advances live on the restored block
        ingest(restored, text: "سبحان الله سبحان الله", adhkar: adhkar, time: 5)
        XCTAssertEqual(restored.totalsByDhikr["subhanallah"], 37)
        // 33 was crossed pre-restore — must NOT refire
        XCTAssertFalse(milestones.contains { $0.1 == 33 }, "33 already fired pre-restore")
    }


    func testUserLibraryRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = DhikrStore(dir: dir)
        var library = UserLibrary()
        library.customAdhkar.append(Dhikr(id: "custom-test", arabic: "سبحان ربي العظيم", transliteration: "test", defaultTarget: 33))
        library.customSets.append(DhikrSet(id: "custom-set-test", name: "Morning wird", steps: [
            SetStep(dhikrId: "istighfar", target: 100),
            SetStep(dhikrId: "custom-test", target: 33),
        ]))
        store.saveUserLibrary(library)
        let loaded = store.loadUserLibrary()
        XCTAssertEqual(loaded.customAdhkar.count, 1)
        XCTAssertEqual(loaded.customSets.count, 1)
        XCTAssertEqual(loaded.customSets[0].steps.count, 2)
        XCTAssertEqual(loaded.customAdhkar[0].arabic, "سبحان ربي العظيم")
        try? FileManager.default.removeItem(at: dir)
    }

    /// a custom dhikr struct must flow through detection exactly like a builtin —
    /// extraction is struct-blind, but pin the promise anyway
    func testCustomDhikrDetectedInFreeformPipeline() {
        let custom = Dhikr(id: "custom-x", arabic: "سبحان ربي العظيم", transliteration: "", defaultTarget: 33)
        let adhkar = makeLibrary() + [custom]
        let engine = FreeformSessionEngine(adhkar: adhkar)
        ingest(engine, text: "سبحان ربي العظيم سبحان ربي العظيم سبحان ربي العظيم", adhkar: adhkar, time: 0)
        XCTAssertEqual(engine.blocks.first?.dhikrId, "custom-x")
        XCTAssertEqual(engine.blocks.first?.count, 3)
    }


    /// The hasbunallah family in the REAL library: Hasbiyallahu al-arshi is a
    /// deliberately different morning/evening wird, not an orthographic variant
    /// of حسبنا الله ونعم الوكيل. Attribution must follow the recited form.
    func testHasbiyallahuArshiAttributesToStandaloneEntry() {
        let adhkar = DhikrLibrary.builtinAdhkar
        let longEngine = FreeformSessionEngine(adhkar: adhkar)
        let longForm = "حسبي الله لا إله إلا هو عليه توكلت وهو رب العرش العظيم"
        ingest(longEngine, text: [longForm, longForm].joined(separator: " "), adhkar: adhkar, time: 0)
        XCTAssertEqual(longEngine.blocks.count, 1)
        XCTAssertEqual(longEngine.blocks.first?.dhikrId, "hasbiyallahu-arshi")
        XCTAssertEqual(longEngine.blocks.first?.count, 2)
        XCTAssertNil(longEngine.totalsByDhikr["hasbunallah"])

        let shortEngine = FreeformSessionEngine(adhkar: adhkar)
        let shortForm = "حسبنا الله ونعم الوكيل"
        ingest(shortEngine, text: [shortForm, shortForm].joined(separator: " "), adhkar: adhkar, time: 0)
        XCTAssertEqual(shortEngine.blocks.count, 1)
        XCTAssertEqual(shortEngine.blocks.first?.dhikrId, "hasbunallah")
        XCTAssertEqual(shortEngine.blocks.first?.count, 2)
        XCTAssertNil(shortEngine.totalsByDhikr["hasbiyallahu-arshi"])
    }

    /// The istighfar-alazim family in the REAL library: deliberate alternative
    /// forms are separate entries. Reciting the plain form must attribute
    /// entirely to istighfar-alazim-plain; the wa-atubu-ilayh form cannot match
    /// (its tail is absent).
    func testAlazimPlainFormAttributesToStandaloneEntry() {
        let adhkar = DhikrLibrary.adhkar
        let engine = FreeformSessionEngine(adhkar: adhkar)
        ingest(engine, text: "أستغفر الله العظيم أستغفر الله العظيم أستغفر الله العظيم", adhkar: adhkar, time: 0)
        XCTAssertEqual(engine.blocks.count, 1)
        XCTAssertEqual(engine.blocks.first?.dhikrId, "istighfar-alazim-plain")
        XCTAssertEqual(engine.blocks.first?.count, 3)
    }

    /// The reverse direction: reciting the FULL wa-atubu-ilayh form must not
    /// leak into istighfar-alazim-plain even though the plain form is a perfect
    /// prefix of every rep — suffix verification rejects each plain match
    /// because و (of وأتوب) continues the Arabic.
    func testAlazimFullFormDoesNotLeakIntoPlain() {
        let adhkar = DhikrLibrary.adhkar
        let engine = FreeformSessionEngine(adhkar: adhkar)
        ingest(engine, text: "أستغفر الله العظيم وأتوب إليه أستغفر الله العظيم وأتوب إليه أستغفر الله العظيم وأتوب إليه",
               adhkar: adhkar, time: 0)
        XCTAssertEqual(engine.blocks.count, 1)
        XCTAssertEqual(engine.blocks.first?.dhikrId, "istighfar-alazim")
        XCTAssertEqual(engine.blocks.first?.count, 3)
        XCTAssertFalse(engine.blocks.contains { $0.dhikrId == "istighfar-alazim-plain" })
    }

    func testSuffixVerifierToleratesPrefixDeletionInLongExtension() {
        let adhkar = DhikrLibrary.builtinAdhkar
        let seg0 = "لا إلا الله وحده لا شريك لا اله الملك وأنا والحمد فهو على كل شهر قدير"
        let path = decodePath(seg0, adhkar: adhkar)
        XCTAssertEqual(path.map(\.dhikrId), ["tahlil-wahdahu"],
                       "prefix deletion (لا إلا الله vs لا إله إلا الله) must not make SuffixVerifier overshoot the suffix")

        // Negative guard: symmetric slack must never allow clean bare prefix theft.
        let barePath = decodePath("سبحان الله سبحان الله", adhkar: adhkar)
        XCTAssertEqual(barePath.map(\.dhikrId), ["subhanallah", "subhanallah"])
    }

    func testCanonicalQulSurahsAreBuiltinRepetitionGatedWirds() {
        let expected: [(String, String)] = [
            ("surah-al-ikhlas", "قل هو الله أحد الله الصمد لم يلد ولم يولد ولم يكن له كفوا أحد"),
            ("surah-al-falaq", "قل أعوذ برب الفلق من شر ما خلق ومن شر غاسق إذا وقب ومن شر النفاثات في العقد ومن شر حاسد إذا حسد"),
            ("surah-an-nas", "قل أعوذ برب الناس ملك الناس إله الناس من شر الوسواس الخناس الذي يوسوس في صدور الناس من الجنة والناس"),
        ]
        for (id, arabic) in expected {
            guard let dhikr = DhikrLibrary.builtinAdhkar.first(where: { $0.id == id }) else {
                XCTFail("missing builtin \(id)")
                continue
            }
            XCTAssertEqual(dhikr.arabic, arabic)
            XCTAssertEqual(dhikr.defaultTarget, 3)
            XCTAssertTrue(dhikr.requiresRepetition)
            XCTAssertTrue(dhikr.variants.contains { $0.hasPrefix("بسم الله الرحمن الرحيم") })
        }
    }

    func testSurahAlIkhlasDoesNotOpenOnceThenCountsAcrossForcedCapContinuation() {
        let phrase = "بسم الله الرحمن الرحيم قل هو الله أحد الله الصمد لم يلد ولم يولد ولم يكن له كفوا أحد"
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar)

        _ = pipeline.ingestFinal(text: phrase, at: 14.5, continuesPreviousSegment: false, continuesIntoNextSegment: true)
        XCTAssertTrue(pipeline.engine.blocks.isEmpty, "one recitation of Al-Ikhlas must open zero blocks")

        _ = pipeline.ingestFinal(text: phrase, at: 27.3, continuesPreviousSegment: true, continuesIntoNextSegment: true)
        XCTAssertEqual(pipeline.engine.blocks.count, 1)
        XCTAssertEqual(pipeline.engine.blocks.first?.dhikrId, "surah-al-ikhlas")
        XCTAssertEqual(pipeline.engine.blocks.first?.count, 2)

        _ = pipeline.ingestFinal(text: phrase, at: 40.1, continuesPreviousSegment: true, continuesIntoNextSegment: false)
        XCTAssertEqual(pipeline.engine.totalsByDhikr["surah-al-ikhlas"], 3)
    }

    func testSurahAlIkhlasRealTranscriptReplayCountsAllFiveRepetitions() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar, openSetEnabled: false)
        let segments: [(String, TimeInterval, Bool, Bool)] = [
            ("بسم الله الرحمن الرحيم قل هو الله احد الله الصمد لم يلد ولم يولد ولم", 14.40, false, true),
            ("كله كفوا احد بسم الله الرحمن الرحيم قل هو الله احد الله الصمد", 26.18, true, true),
            ("لم يلد ولم يولد ولم يكن له كفوا هد بسم الله الرحمن الرحيم قل هو الله احد الله الصمد", 37.22, true, true),
            ("لم يلد ولم يولد ولم يكن له كفوا احد بسم الله الرحمن الرحيم قل هو الله احد", 50.82, true, true),
            ("الله الصمد لم يلد ولم يولد ولم يكن له كفوا احد", 58.72, true, false),
            ("بسم الله الرحمن الرحيم قل هو الله احد الله الصمد لم يلد ولم يولد ولم يكن له", 76.87, false, true),
            ("كفوا احده", 79.98, true, false),
        ]
        var trace: [String] = []
        for (text, time, cont, intoNext) in segments {
            let result = pipeline.ingestFinal(text: text, at: time, continuesPreviousSegment: cont, continuesIntoNextSegment: intoNext)
            trace.append("\(time): " + result.decodedPath.map { "\($0.dhikrId)[\($0.start)-\($0.end)] sim\($0.sim)" }.joined(separator: " ") + " total=\(pipeline.engine.totalsByDhikr["surah-al-ikhlas"] ?? 0)")
        }

        XCTAssertEqual(pipeline.engine.totalsByDhikr["surah-al-ikhlas"], 5, trace.joined(separator: "\n"))
        XCTAssertNil(pipeline.discoveredAdhkar.keys.first { $0.hasPrefix("discovered-") })
    }

    /// Real transcript replay of session-2026-11-29T19-18-03Z: five chained
    /// Al-Ikhlas recitations in one unbroken forced-cap stream. Rep 1's span
    /// re-decodes slightly fuller in segment 2 — a deduped same-occurrence
    /// re-decode must never destroy the pending evidence it duplicates.
    func testSurahAlIkhlasChainedReplayCountsFiveDespiteSameOccurrenceRedecode() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar, openSetEnabled: false)
        let segments: [(String, TimeInterval, Bool, Bool)] = [
            ("بسم الله الرحمن الرحيم قل هو الله احد الله السمد لم يلد الم يولد ولم يكن له", 14.91, false, true),
            ("هان بسم الله الرحمن الرحيم قل هو الله احد الله الصمد لم يلد ولم يولد", 26.78, true, true),
            ("ولم يكن له كفوانا بسم الله الرحمن الرحيم قل هو الله احد الله الصمد", 38.10, true, true),
            ("لم يلد ولم يولد ولم يكن له كفوا بسم الله الرحمن الرحيم قل هو الله احد", 49.52, true, true),
            ("الله الصحمد لم يلد ولم يولد ولم يكن له كفوا احد بسم الله الرحمن الرحيم", 61.30, true, true),
            ("قل هو الله احد الله الصمد لم يلد ولم يولد ولم يكن له كفوانا هاد", 70.13, true, false),
        ]
        var trace: [String] = []
        for (text, time, cont, intoNext) in segments {
            let result = pipeline.ingestFinal(text: text, at: time, continuesPreviousSegment: cont, continuesIntoNextSegment: intoNext)
            trace.append("\(time): " + result.decodedPath.map { "\($0.dhikrId)[\($0.start)-\($0.end)] sim\($0.sim)" }.joined(separator: " ") + " total=\(pipeline.engine.totalsByDhikr["surah-al-ikhlas"] ?? 0)")
        }

        XCTAssertEqual(pipeline.engine.totalsByDhikr["surah-al-ikhlas"], 5, trace.joined(separator: "\n"))
    }

    /// Real transcript replay of session-2026-11-29T20-36-51Z: three chained
    /// Al-Ikhlas recitations. Rep 2's opening is too corrupted to decode in
    /// segment 2, so its first evidence arrives one segment later — inside an
    /// unbroken forced-cap chain, wall-clock segment-processing time must not
    /// evict the pending repetition.
    func testSurahAlIkhlasChainedReplayCountsThreeWhenOpeningDecodeSkipsSegment() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar, openSetEnabled: false)
        let segments: [(String, TimeInterval, Bool, Bool)] = [
            ("قل هو الله احد الله الصمد لم يلد ولم يولد ولم يكن له كفوا احد", 14.90, false, true),
            ("بسم الله الرحمن الرحيم قل هو الله احد بسم الله الصمد", 28.30, true, true),
            ("لم يلد ولم يولد ولم يكن له كف أن أهد بسم الله الرحمن الرحيم", 40.85, true, true),
            ("قل هو الله أحد الله الصمد لم يلد ولم يولد ولم يكن له خفوا أحيث", 53.87, true, false),
        ]
        var trace: [String] = []
        for (text, time, cont, intoNext) in segments {
            let result = pipeline.ingestFinal(text: text, at: time, continuesPreviousSegment: cont, continuesIntoNextSegment: intoNext)
            trace.append("\(time): " + result.decodedPath.map { "\($0.dhikrId)[\($0.start)-\($0.end)] sim\($0.sim)" }.joined(separator: " ") + " total=\(pipeline.engine.totalsByDhikr["surah-al-ikhlas"] ?? 0)")
        }

        XCTAssertEqual(pipeline.engine.totalsByDhikr["surah-al-ikhlas"], 3, trace.joined(separator: "\n"))
    }

    func testClosedSetLongDhikrStitchesAcrossForcedCapAndOpensAcrossFourteenSecondInterval() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar, openSetEnabled: false)
        let segments: [(String, TimeInterval, Bool, Bool)] = [
            ("لا إلا الله وحده لا شريك لا اله الملك وأنا والحمد فهو على كل شهر قدير لا إله إلا الله وحده لا شري", 15.21, false, true),
            ("فعلا له الملك الحمد وهو على كل شيء قدر لا اله الا الله وحده لا جريك لا", 28.13, true, true),
            ("لا بالملك على بالحمد وهو على كل شيء من قليل لا اله الا الله لا جريم ولا لا بالمايك ولا الهام", 39.14, true, false),
        ]
        var trace: [String] = []
        for (text, t, cont, intoNext) in segments {
            let result = pipeline.ingestFinal(
                text: text,
                at: t,
                continuesPreviousSegment: cont,
                continuesIntoNextSegment: intoNext
            )
            trace.append("\(t): " + result.decodedPath.map { "\($0.dhikrId)[\($0.start)-\($0.end)] sim\($0.sim)" }.joined(separator: " "))
        }

        XCTAssertEqual(pipeline.engine.totalsByDhikr["tahlil-wahdahu"] ?? 0, 4,
                       "closed-set long adhkar must stitch across explicit forced caps, bridge 14s forced-cap intervals, and absorb trailing prefix blur\n" + trace.joined(separator: "\n"))
        XCTAssertTrue(pipeline.discoveredAdhkar.isEmpty)
    }

    func testIndependentSegmentsBeyondAdjacencyWindowStillDoNotOpenBlock() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar, openSetEnabled: false)
        let blurred = "لا إلا الله وحده لا شريك لا اله الملك وأنا والحمد فهو على كل شهر قدير"
        _ = pipeline.ingestFinal(text: blurred, at: 15.0, continuesPreviousSegment: false)
        _ = pipeline.ingestFinal(text: blurred, at: 28.0, continuesPreviousSegment: false)

        XCTAssertTrue(pipeline.engine.blocks.isEmpty,
                      "non-continuation segments >5s apart must not bridge via forced-cap continuity")
    }

    func testForcedCapContinuityDoesNotLinkDistantShortMatches() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar, openSetEnabled: false)
        let filler = "اعلنت وزاره التعليم اليوم عن جدول الاختبارات النهائيه وقال المتحدث ان النتائج ستصدر الاسبوع المقبل"
        _ = pipeline.ingestFinal(text: "سبحان الله \(filler)", at: 14.0, continuesPreviousSegment: false)
        _ = pipeline.ingestFinal(text: "\(filler) سبحان الله", at: 27.0, continuesPreviousSegment: true)

        XCTAssertTrue(pipeline.engine.blocks.isEmpty,
                      "short matches separated by long intervening speech inside a forced cap are not rhythmically adjacent")
    }

    func testPrefixColdStartRelabelsToLongTahlilWhenExtensionEvidenceArrives() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar, openSetEnabled: false)
        _ = pipeline.ingestFinal(text: "يا اله الا الله من كل الحمد لا اله الا الله وحجنا", at: 29.89, continuesPreviousSegment: true)
        _ = pipeline.ingestFinal(text: "شريكنا له الملك وله الحمد وهو على كل شيء قدير لا اله الا الله وحده لا شريك لا له الملك وله الحمد وهو على", at: 41.70, continuesPreviousSegment: true)

        XCTAssertEqual(pipeline.engine.blocks.count, 1)
        XCTAssertEqual(pipeline.engine.blocks.first?.dhikrId, "tahlil-wahdahu",
                       "once repetitive count evidence exists, stronger long-form evidence must resolve the label instead of leaving a mislabeled atomic block")
    }


    func testLongFormLabelRefinementDoesNotRewriteEarlierPrefixBlocks() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar, openSetEnabled: false)
        _ = pipeline.ingestFinal(text: "لا إله إلا الله لا إله إلا الله", at: 0, continuesPreviousSegment: false)
        _ = pipeline.ingestFinal(text: "الحمد لله الحمد لله", at: 2, continuesPreviousSegment: false)
        _ = pipeline.ingestFinal(text: "لا إله إلا الله لا إله إلا الله", at: 4, continuesPreviousSegment: false)
        _ = pipeline.ingestFinal(text: "لا إله إلا الله وحده لا شريك له له الملك وله الحمد وهو على كل شيء قدير", at: 6, continuesPreviousSegment: false)

        XCTAssertEqual(pipeline.engine.blocks.map(\.dhikrId), ["tahlil", "alhamdulillah", "tahlil-wahdahu"],
                       "long-form evidence may retarget only the active ambiguous prefix block, never an earlier bare-prefix block")
        XCTAssertEqual(pipeline.engine.totalsByDhikr["tahlil"], 2)
    }


    func testLongFormSwitchAfterEstablishedBarePrefixBlockDoesNotRewriteHistory() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar, openSetEnabled: false)
        _ = pipeline.ingestFinal(text: "لا إله إلا الله لا إله إلا الله لا إله إلا الله", at: 0, continuesPreviousSegment: false)
        _ = pipeline.ingestFinal(text: "لا إله إلا الله وحده لا شريك له له الملك وله الحمد وهو على كل شيء قدير", at: 3, continuesPreviousSegment: false)

        XCTAssertEqual(pipeline.engine.totalsByDhikr["tahlil"], 3,
                       "once a bare-prefix block is established beyond the cold-start ambiguity window, switching to the long form must not rewrite those committed bare reps")
        XCTAssertEqual(pipeline.engine.blocks.last?.dhikrId, "tahlil-wahdahu")
    }

    func testTahlilForcedCapReplayDoesNotAbsorbClosePrefixFragmentsAsExtraReps() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar, openSetEnabled: false)
        let segments: [(String, TimeInterval, Bool)] = [
            ("لا إلا الله وحده لا شريك لا اله الملك وأنا والحمد فهو على كل شهر قدير لا إله إلا الله وحده لا شري", 15.21, false),
            ("فعلا له الملك الحمد وهو على كل شيء قدر لا اله الا الله وحده لا جريك لا", 28.13, true),
            ("لا بالملك على بالحمد وهو على كل شيء من قليل لا اله الا الله لا جريم ولا لا بالمايك ولا الهام", 39.14, true),
            ("الله لا شيء قدي إلا إلى إلا الله وحنا هنا شهريك أنا له الملك وله لحم تضغو عليه", 51.14, true),
            ("كل شاوي القدير", 52.33, true),
            ("الآن", 54.83, false),
        ]
        for (text, t, cont) in segments {
            _ = pipeline.ingestFinal(text: text, at: t, continuesPreviousSegment: cont)
        }

        XCTAssertEqual(pipeline.engine.totalsByDhikr["tahlil-wahdahu"] ?? 0, 5,
                       "the 01-52-59 replay contains five actual tahlil-wahdahu repetitions; close prefix fragments must not multiply into extra absorbed reps")
    }

    func testCompositeDuaTasbihNeedleDecodesAcrossConcatenatedForcedCapText() {
        let composite = Dhikr(
            id: "eval-composite",
            arabic: "اللهم اغفر لي اللهم وارزقني اللهم وانصرني على من ظلمني سبحان الله والحمد لله ولا إله إلا الله والله أكبر ولا حول ولا قوة إلا بالله العلي العظيم",
            transliteration: "",
            defaultTarget: 100,
            origin: .custom
        )
        let text = "اللهم اغفر لي اللهم ارزقني اللهم اغفرني على من ظلمني سبحان الله والحمد لله ولا اله الا الله اكبر ولا عول ولا قوه الا بالله العالم العظيم"
        let candidates = extract(text, adhkar: DhikrLibrary.builtinAdhkar + [composite])
        let longCandidates = candidates.filter { $0.dhikrId == composite.id }
        XCTAssertFalse(longCandidates.isEmpty, "116-char composite should extract from 110-char blurred forced-cap text")
        let path = decodePath(text, adhkar: DhikrLibrary.builtinAdhkar + [composite])
        XCTAssertEqual(path.first?.dhikrId, composite.id)
    }

    func testCompositeDuaTasbihCountsBothRepsAcrossForcedCapReplay() {
        let composite = Dhikr(
            id: "eval-composite",
            arabic: "اللهم اغفر لي اللهم وارزقني اللهم وانصرني على من ظلمني سبحان الله والحمد لله ولا إله إلا الله والله أكبر ولا حول ولا قوة إلا بالله العلي العظيم",
            transliteration: "",
            defaultTarget: 100,
            origin: .custom
        )
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar + [composite])
        let segments: [(String, TimeInterval, Bool, Bool)] = [
            ("اللهم اغفر لي اللهم ارزقني اللهم اغفرني على من ظلمني سبحان الله والحمد لله", 14.34, false, true),
            ("ولا اله الا الله اكبر ولا عول ولا قوه الا بالله العالم العظيم", 25.57, true, true),
            ("اللهم اغفر لي واللهم ارزقني اللهم وانصرني على من ظلمني سبحان الله والحمد لله", 36.58, true, true),
            ("اله الا الله والله اكبر ولا عول ولا قوه الا بالله العلي العظيم", 45.51, true, false),
        ]
        var trace: [String] = []
        for (text, t, cont, intoNext) in segments {
            let result = pipeline.ingestFinal(
                text: text,
                at: t,
                continuesPreviousSegment: cont,
                continuesIntoNextSegment: intoNext
            )
            trace.append("\(t): " + result.decodedPath.map { "\($0.dhikrId)[\($0.start)-\($0.end)] sim\($0.sim)" }.joined(separator: " "))
        }
        XCTAssertEqual(pipeline.engine.totalsByDhikr[composite.id] ?? 0, 2, trace.joined(separator: "\n"))
        XCTAssertNil(pipeline.engine.totalsByDhikr["rabbi-ghfirli"], trace.joined(separator: "\n"))
    }

    func testCompositeDuaTasbihFrontierCanStartInCarryoverSegment() {
        let composite = Dhikr(
            id: "eval-composite",
            arabic: "اللهم اغفر لي اللهم وارزقني اللهم وانصرني على من ظلمني سبحان الله والحمد لله ولا إله إلا الله والله أكبر ولا حول ولا قوة إلا بالله العلي العظيم",
            transliteration: "",
            defaultTarget: 100,
            origin: .custom
        )
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar + [composite])
        let segments: [(String, TimeInterval, Bool, Bool)] = [
            ("حديث عادي جدا اللهم اغفر لي", 14.34, false, true),
            ("اللهم وارزقني اللهم اغفرني على من ظلمني سبحان الله والحمد لله", 25.57, true, true),
            ("ولا إله إلا الله والله أكبر ولا حول ولا قوة إلا بالله العلي العظيم", 36.58, true, false),
        ]
        var trace: [String] = []
        for (text, t, cont, intoNext) in segments {
            let result = pipeline.ingestFinal(
                text: text,
                at: t,
                continuesPreviousSegment: cont,
                continuesIntoNextSegment: intoNext
            )
            trace.append("\(t): " + result.decodedPath.map { "\($0.dhikrId)[\($0.start)-\($0.end)] sim\($0.sim)" }.joined(separator: " "))
        }
        XCTAssertEqual(pipeline.engine.totalsByDhikr[composite.id] ?? 0, 1, trace.joined(separator: "\n"))
        XCTAssertNil(pipeline.engine.totalsByDhikr["rabbi-ghfirli"], trace.joined(separator: "\n"))
    }

    func testRepeatedBarePrefixDoesNotProduceCompositeFrontierDeferral() {
        let composite = Dhikr(
            id: "eval-composite",
            arabic: "اللهم اغفر لي اللهم وارزقني اللهم وانصرني على من ظلمني سبحان الله والحمد لله ولا إله إلا الله والله أكبر ولا حول ولا قوة إلا بالله العلي العظيم",
            transliteration: "",
            defaultTarget: 100,
            origin: .custom
        )
        let extractor = CandidateExtractor(adhkar: DhikrLibrary.builtinAdhkar + [composite])
        let bare = ArabicNormalize.compact("اللهم اغفر لي")
        let repeated = Array(repeating: bare, count: 5).joined()
        let hypotheses = extractor.extractFrontierPrefixes(compactTranscript: Array(repeated.utf16))
        XCTAssertFalse(hypotheses.contains { $0.dhikrId == composite.id })
    }

    func testHighConfidenceLongFormDoesNotClobberPendingLowSimEvidence() {
        let dhikr = Dhikr(id: "eval-long", arabic: "حسبي الله لا إله إلا هو عليه توكلت وهو رب العرش العظيم", transliteration: "", defaultTarget: 7)
        let engine = FreeformSessionEngine(adhkar: [dhikr])
        let form = ArabicNormalize.compact(dhikr.arabic)
        _ = engine.ingestFinal(intervals: [
            DecodedInterval(start: 0, end: 43, dhikrId: dhikr.id, form: form, dist: 10, sim: 0.767),
            DecodedInterval(start: 43, end: 86, dhikrId: dhikr.id, form: form, dist: 0, sim: 1.0),
        ], at: 0)

        XCTAssertEqual(engine.blocks.count, 1)
        XCTAssertEqual(engine.blocks.first?.count, 2,
                       "a high-confidence long-form rep is rhythm evidence for the same unit; it must not discard a prior within-budget blurred rep")
    }

    func testHasbiyallahuArshiRealTranscriptReplayCountsAllRepetitions() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar, openSetEnabled: false)
        let segments: [(String, TimeInterval, Bool, Bool)] = [
            ("حسبي الله لا اله الا هو كذوه رب العش العظيم الله لا اله الا وعليه توكل وهو رب العش العظيم حسبي الله لا اله الا هو عليه توكل وهو رب العش العظيم حسبي الله لا اله الا هو عليه توك", 108.44, false, true),
            ("رب العرش العظيم حسبي الله لا اله الا هو عليه توكلته وهو رب العش العظيم حسبي الله لا اله الا هو عليه توكلت وهو رب العش العظيم حسبي الله لا اله الا هو عليه توكل", 120.88, true, true),
            ("وكلت وهو رب العش العظيم حسبي الله لا اله الا هو عليه توكلت وهو رب العرش العظيم", 124.21, true, false),
        ]
        var trace: [String] = []
        for (text, t, cont, intoNext) in segments {
            let result = pipeline.ingestFinal(
                text: text,
                at: t,
                continuesPreviousSegment: cont,
                continuesIntoNextSegment: intoNext
            )
            trace.append("\(t): " + result.decodedPath.map { "\($0.dhikrId)[\($0.start)-\($0.end)] sim\($0.sim)" }.joined(separator: " "))
        }

        XCTAssertEqual(pipeline.engine.totalsByDhikr["hasbiyallahu-arshi"] ?? 0, 8,
                       "the 06-45-11 transcript stream aligns best to eight repetitions; ASR blur and forced caps must not drop two\n" + trace.joined(separator: "\n"))
        XCTAssertNil(pipeline.engine.totalsByDhikr["hasbunallah"])
    }

    func testSavedCustomLongIstighfarStitchesAcrossForcedCapReplay() {
        let custom = Dhikr(
            id: "custom-istighfar-full",
            arabic: "استغفر الله العظيم ان الله غفور رحيم",
            transliteration: "",
            defaultTarget: 100,
            origin: .discovered
        )
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar + [custom])
        let segments: [(String, TimeInterval, Bool)] = [
            ("الله العظيم إن الله غفور رحيم أستغفر الله العظيم إلا الله غفور رحيم فاستغفر الله العظيم", 15.13, false),
            ("فإلا الله غفور رحم واستغفر الله العظيم إلا الله غفور رحيم", 24.35, true),
            ("استغفر الله عن العزين الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم", 37.32, true),
            ("استغفرنا العظيم الا الله غفور استغفر الله العظيم الا الله غفور رحيم", 49.68, true),
        ]
        for (text, t, cont) in segments {
            _ = pipeline.ingestFinal(text: text, at: t, continuesPreviousSegment: cont)
        }

        XCTAssertEqual(pipeline.engine.totalsByDhikr[custom.id] ?? 0, 6,
                       "the 01-51-24 replay starts mid-rep: six confident full repetitions must count without splitting into a rotated discovery; the tail-missing blurred attempt must not be inflated into a full repetition")
        XCTAssertTrue(pipeline.discoveredAdhkar.isEmpty)
    }

    // MARK: - normalization

    func testHamzaStripped() {
        XCTAssertEqual(ArabicNormalize.compact("شيء"), "شي")
        XCTAssertEqual(ArabicNormalize.compact("سبحان الله"), "سبحانالله")
    }
}
