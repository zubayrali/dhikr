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
            ("اللهم اني اسالك الجنة", "اللهم اني اسالك الهدى"),
        ]
        for (a, b) in shouldKeepSeparate {
            XCTAssertFalse(DiscoveryConsensus.shouldAutoMerge(candidateArabic: a, into: b), "must NOT over-merge: \(a) <-> \(b)")
            XCTAssertFalse(DiscoveryConsensus.shouldAutoMerge(candidateArabic: b, into: a), "must NOT over-merge symmetrically: \(b) <-> \(a)")
        }
    }
    func testConsensusRejectsTrailingGapThatIsNextRepetitionOpening() {
        for gap in ["و", "ف", "واستغفر"] {
            var consensus = DiscoveryConsensus()
            let id = "discovered-tail-\(gap)"
            let phrase = "استغفر الله العظيم ان الله غفور رحيم"
            consensus.seed(id: id, arabic: phrase, occurrenceTexts: [phrase, phrase])
            for _ in 0..<4 {
                consensus.recordOccurrence(id: id, matchedText: phrase, trailingGap: gap)
            }
            XCTAssertNil(consensus.proposedRefinement(for: id, knownLibraryCompactForms: []), "gap \(gap) must not extend into A+prefix(A)")
        }
    }

    func testConsensusSnapshotRestorePreservesLockAndConvergence() {
        var consensus = DiscoveryConsensus()
        let id = "discovered-persist"
        consensus.seed(id: id, arabic: "رب زدني علما", occurrenceTexts: ["رب زدني علما"])
        consensus.lock(id: id, arabic: "رب زدني علما نافعا")
        let snapshot = consensus.snapshot(for: id)

        var restored = DiscoveryConsensus()
        restored.restore(
            id: id,
            arabic: "رب زدني علما نافعا",
            samples: snapshot?.samples ?? [],
            locked: snapshot?.locked ?? false,
            converged: snapshot?.converged ?? false
        )
        for _ in 0..<6 {
            restored.recordOccurrence(id: id, matchedText: "رب زدني علما", trailingGap: nil)
        }

        XCTAssertNil(restored.proposedRefinement(for: id, knownLibraryCompactForms: []))
    }

}
