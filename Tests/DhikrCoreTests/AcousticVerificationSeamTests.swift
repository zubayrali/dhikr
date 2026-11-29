import XCTest
@testable import DhikrCore

/// Verify-before-commit seam: acoustic evidence can reject text-proposed closed-set
/// intervals before they commit, turning them back into unexplained residual so the
/// miner can see the longer true unit (the Nasir/hasbunallah theft scenario).
final class AcousticVerificationSeamTests: XCTestCase {

    private func makePipeline() -> FreeformDetectionPipeline {
        FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar)
    }

    func testVerificationRejectionPreventsCommit() async {
        let pipeline = makePipeline()
        let result = await pipeline.ingestFinalVerified(
            text: "سبحان الله سبحان الله",
            at: 10.0,
            verifier: { intervals in
                XCTAssertFalse(intervals.isEmpty, "verifier must receive the proposed decode")
                return ["subhanallah"]
            }
        )
        XCTAssertTrue(result.decodedPath.isEmpty, "rejected intervals must never appear in the committed path")
        XCTAssertEqual(pipeline.engine.totalsByDhikr["subhanallah"] ?? 0, 0)
        XCTAssertTrue(pipeline.engine.blocks.isEmpty)
    }

    func testVerificationAcceptancePreservesNormalCommit() async {
        let pipeline = makePipeline()
        _ = await pipeline.ingestFinalVerified(
            text: "سبحان الله سبحان الله",
            at: 10.0,
            verifier: { _ in [] }
        )
        _ = await pipeline.ingestFinalVerified(
            text: "سبحان الله سبحان الله",
            at: 14.0,
            verifier: { _ in [] }
        )
        XCTAssertGreaterThan(pipeline.engine.totalsByDhikr["subhanallah"] ?? 0, 0,
                             "accepted intervals must commit exactly as the unverified path")
    }

    func testSyncIngestPathIsUnchangedWithoutVerification() {
        let pipeline = makePipeline()
        let result = pipeline.ingestFinal(text: "سبحان الله سبحان الله", at: 10.0)
        XCTAssertFalse(result.decodedPath.isEmpty)
    }

    /// The theft scenario end-to-end in miniature: blurred Nasir-style repetitions
    /// fuzzy-match hasbunallah prefixes in the text decode. When acoustics reject
    /// hasbunallah, its intervals must not consume the transcript — the repetitions
    /// become residual evidence the miner can assemble into the longer true unit.
    func testRejectionLeavesResidualForMining() async {
        let pipeline = makePipeline()
        // Real transcripts from 22-53-36Z: blurred Nasir, no saved Nasir in library.
        let segments = [
            "الله ونعم الوكيل نعم المولى ونعم النثير اثبون الله ونعم الوكيل نعم المولى ونعم النثير اسبغنا الله ونعم الوكيل",
            "نعم المولى ونعم النثير واسبون الله ونعم الوكيل نعم المولى ونعم النسير اثبت من الله ونعم الوكيل",
        ]
        for (index, text) in segments.enumerated() {
            _ = await pipeline.ingestFinalVerified(
                text: text,
                at: TimeInterval(index) * 12.0 + 15.0,
                continuesPreviousSegment: index > 0,
                verifier: { _ in ["hasbunallah"] }
            )
        }
        XCTAssertEqual(pipeline.engine.totalsByDhikr["hasbunallah"] ?? 0, 0,
                       "rejected theft must never commit")
        // The residual miner must retain enough of the repeated unit to discover
        // something — the exact label is the miner's business, but the theft must
        // not have consumed the evidence into nothing.
        XCTAssertFalse(pipeline.discoveredAdhkar.isEmpty,
                       "rejected theft intervals must become residual the miner can assemble")
    }

    /// Substitution: when the blurred propose stage names the wrong library form
    /// but acoustics proves the same spans ARE repetitions of another library
    /// dhikr, the intervals commit as the substitute at the same positions —
    /// counting must reflect the substitute, never the rejected form.
    func testSubstitutionCommitsAsSubstituteAtSamePositions() async {
        let pipeline = makePipeline()
        let result = await pipeline.ingestFinalVerifiedFull(
            text: "سبحان الله سبحان الله",
            at: 10.0,
            verdicts: { intervals in
                XCTAssertFalse(intervals.isEmpty)
                return ["subhanallah": .substitute(dhikrId: "alhamdulillah")]
            }
        )
        XCTAssertEqual(pipeline.engine.totalsByDhikr["subhanallah"] ?? 0, 0,
                       "the rejected form must never commit")
        XCTAssertGreaterThan(pipeline.engine.totalsByDhikr["alhamdulillah"] ?? 0, 0,
                             "the substitute must commit at the same positions")
        XCTAssertTrue(result.decodedPath.allSatisfy { $0.dhikrId == "alhamdulillah" },
                      "committed path must carry the substitute identity")
    }

    /// Verdicts are per-dhikr per-segment: rejecting one dhikr must not affect
    /// another dhikr's intervals in the same segment.
    func testRejectionIsSelectivePerDhikr() async {
        let pipeline = makePipeline()
        let result = await pipeline.ingestFinalVerified(
            text: "سبحان الله الحمد لله",
            at: 10.0,
            verifier: { _ in ["subhanallah"] }
        )
        XCTAssertFalse(result.decodedPath.contains { $0.dhikrId == "subhanallah" })
        XCTAssertTrue(result.decodedPath.contains { $0.dhikrId == "alhamdulillah" },
                      "unrelated accepted dhikr must survive selective rejection")
    }

    // MARK: - Surgical A-vs-B acoustic tie-breakers (Option 2)

    func testAssistedAbsorptionBypassSwitchesCleanlyWhenBareBeatsCompound() async {
        let pipeline = makePipeline()
        let tieBreaker = AcousticTieBreaker { phrases in
            phrases.map { phrase in
                phrase.contains("وبحمده") ? -30.0 : -5.0
            }
        }
        _ = await pipeline.ingestFinalAssisted(
            text: "سبحان الله وبحمده سبحان الله العظيم",
            at: 10.0,
            tieBreaker: tieBreaker
        )
        XCTAssertEqual(pipeline.engine.totalsByDhikr["bukhari-compound"], 1)

        _ = await pipeline.ingestFinalAssisted(
            text: "سبحان الله سبحان الله",
            at: 20.0,
            tieBreaker: tieBreaker
        )
        XCTAssertEqual(pipeline.engine.totalsByDhikr["bukhari-compound"], 1,
                       "bare switch must not be absorbed into bukhari-compound when bare wins acoustically")
        XCTAssertEqual(pipeline.engine.totalsByDhikr["subhanallah"], 2)
    }

    func testAssistedAbsorptionPreservedWhenCompoundBeatsBare() async {
        let pipeline = makePipeline()
        let tieBreaker = AcousticTieBreaker { phrases in
            phrases.map { phrase in
                phrase.contains("وبحمده") ? -5.0 : -25.0
            }
        }
        _ = await pipeline.ingestFinalAssisted(
            text: "سبحان الله وبحمده سبحان الله العظيم",
            at: 10.0,
            tieBreaker: tieBreaker
        )
        _ = await pipeline.ingestFinalAssisted(
            text: "سبحان الله",
            at: 14.0,
            tieBreaker: tieBreaker
        )
        XCTAssertEqual(pipeline.engine.totalsByDhikr["bukhari-compound"], 2,
                       "blurred bare prefix must still absorb when compound wins acoustically")
        XCTAssertNil(pipeline.engine.totalsByDhikr["subhanallah"])
    }

    func testAssistedPrefixRecoverySubstitutesKnownExtensionAtLowCoverage() async {
        let custom = Dhikr(
            id: "custom-istighfar",
            arabic: "استغفر الله العظيم ان الله غفور رحيم",
            transliteration: "",
            defaultTarget: 100,
            origin: .custom
        )
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar + [custom])
        let tieBreaker = AcousticTieBreaker { phrases in
            phrases.map { phrase in
                phrase.contains("غفور") ? -10.0 : -24.0
            }
        }
        let result = await pipeline.ingestFinalAssisted(
            text: "استغفر الله العظيم الا الله في المرا استغفر الله العظيم الا الله غفر",
            at: 15.0,
            tieBreaker: tieBreaker
        )
        XCTAssertFalse(result.decodedPath.isEmpty)
        XCTAssertTrue(result.decodedPath.allSatisfy { $0.dhikrId == custom.id })
        XCTAssertEqual(pipeline.engine.totalsByDhikr[custom.id], 2)
        XCTAssertNil(pipeline.engine.totalsByDhikr["istighfar-alazim-plain"])
    }

    func testAssistedSuperPhraseBeatsFuzzyInitialLibraryPrefix() async {
        let pipeline = makePipeline()
        let tieBreaker = AcousticTieBreaker { phrases in
            phrases.map { phrase in
                phrase.contains("المولي") || phrase.contains("المولى") ? -15.0 : -40.0
            }
        }
        let result = await pipeline.ingestFinalAssisted(
            text: "حزب الله ونعم الوكيل المولى ونعم النسير حسبي الله ونعم الوكيل نعم المولى ونعم النسير حسبي الله ونعم الوكيل",
            at: 15.0,
            tieBreaker: tieBreaker
        )
        XCTAssertNotNil(result.newlyDiscovered, "super-phrase beating hasbunallah acoustically must discover")
        XCTAssertNil(pipeline.engine.totalsByDhikr["hasbunallah"], "subsumed fuzzy-prefix theft must not commit")
        XCTAssertEqual(pipeline.engine.blocks.count, 1)
    }

    func testAssistedPreBirthGuardAttributesFakeDiscoveryToWinningKnownDhikr() async {
        let pipeline = makePipeline()
        let tieBreaker = AcousticTieBreaker { phrases in
            phrases.map { phrase in
                ArabicNormalize.compact(phrase) == ArabicNormalize.compact("أستغفر الله") ? -8.0 : -16.0
            }
        }
        let result = await pipeline.ingestFinalAssisted(
            text: "لا يستغفره الله لا يستغفره الله لا يستغفره الله لا يستغفره الله",
            at: 12.0,
            tieBreaker: tieBreaker
        )
        XCTAssertNil(result.newlyDiscovered, "garbled blur beaten by known istighfar must not birth a discovery")
        XCTAssertEqual(result.mergedInto, "istighfar")
        XCTAssertTrue(pipeline.discoveredAdhkar.isEmpty)
        XCTAssertEqual(pipeline.engine.totalsByDhikr["istighfar"], 4)
    }

    func testAssistedCleanKnownRecitationNeverInvokesScorer() async {
        let pipeline = makePipeline()
        final class Counter: @unchecked Sendable { var calls = 0 }
        let counter = Counter()
        let tieBreaker = AcousticTieBreaker { phrases in
            counter.calls += 1
            return phrases.map { _ in -10.0 }
        }
        _ = await pipeline.ingestFinalAssisted(
            text: "حسبي الله لا إله إلا هو عليه توكلت وهو رب العرش العظيم حسبي الله لا إله إلا هو عليه توكلت وهو رب العرش العظيم",
            at: 15.0,
            tieBreaker: tieBreaker
        )
        XCTAssertEqual(counter.calls, 0, "clean known long-form recitation must bypass acoustic scoring completely")
        XCTAssertEqual(pipeline.engine.totalsByDhikr["hasbiyallahu-arshi"], 2)
    }
}
