import XCTest
@testable import DhikrCore

final class NormalizeTests: XCTestCase {

    func testStripsDiacritics() {
        XCTAssertEqual(ArabicNormalize.normalize("سُبْحَانَ اللَّهِ"), "سبحان الله")
    }

    func testUnifiesHamzaVariants() {
        XCTAssertEqual(ArabicNormalize.normalize("أستغفر الله"), "استغفر الله")
        XCTAssertEqual(ArabicNormalize.normalize("إله"), "اله")
    }

    func testTehMarbutaAndAlefMaqsura() {
        // ة → ه, ى → ي
        XCTAssertEqual(ArabicNormalize.compact("ةى"), "هي")
    }

    func testTatweelRemoved() {
        XCTAssertEqual(ArabicNormalize.normalize("سبحـان الله"), "سبحان الله")
    }

    func testCompactRemovesSpaces() {
        XCTAssertEqual(ArabicNormalize.compact("سبحان الله"), "سبحانالله")
    }
}

final class MatcherTests: XCTestCase {

    let subhanallah = ArabicNormalize.compact("سبحان الله")  // سبحانالله (9 chars)

    func testExactCounting() {
        let transcript = ArabicNormalize.compact("سبحان الله سبحان الله سبحان الله")
        let matches = DhikrMatcher.findMatches(compactTranscript: transcript, compactTarget: subhanallah)
        XCTAssertEqual(matches.count, 3)
        XCTAssertTrue(matches.allSatisfy { $0.exact })
    }

    func testBackToBackNoSpaces() {
        // ASR often emits continuous text — compact matching must catch it
        let transcript = "سبحاناللهسبحانالله"
        let matches = DhikrMatcher.findMatches(compactTranscript: transcript, compactTarget: subhanallah)
        XCTAssertEqual(matches.count, 2)
    }

    func testFuzzyMiddleDeletion() {
        // middle rep missing its final ه — a deletion, not noise: all three reps
        // must match, contiguously, with exactly the middle one fuzzy
        let transcript = "سبحانالله" + "سبحانالل" + "سبحانالله"
        let matches = DhikrMatcher.findMatches(compactTranscript: transcript, compactTarget: subhanallah)
        XCTAssertEqual(matches.count, 3, "deletion variant and both clean reps must all match")
        guard matches.count == 3 else { return }
        XCTAssertTrue(matches[0].exact)
        XCTAssertFalse(matches[1].exact)
        XCTAssertEqual(matches[1].similarity, 8.0 / 9.0, accuracy: 0.01)
        XCTAssertTrue(matches[2].exact)
        XCTAssertEqual(matches[0].end, matches[1].start, "spans must be contiguous — no lost characters")
        XCTAssertEqual(matches[1].end, matches[2].start)
    }

    func testFuzzyInsertion() {
        // ASR inserted an extra char inside one rep: سبحاننالله
        let transcript = "سبحانالله" + "سبحاننالله" + "سبحانالله"
        let matches = DhikrMatcher.findMatches(compactTranscript: transcript, compactTarget: subhanallah)
        XCTAssertEqual(matches.count, 3, "insertion variant should fuzzy-match")
    }

    func testNoFalsePositivesOnSilence() {
        XCTAssertEqual(DhikrMatcher.findMatches(compactTranscript: "", compactTarget: subhanallah).count, 0)
    }

    func testNoFalsePositivesOnUnrelatedArabic() {
        // unrelated speech must not count
        let transcript = ArabicNormalize.compact("السلام عليكم كيف حالك اليوم")
        XCTAssertEqual(DhikrMatcher.findMatches(compactTranscript: transcript, compactTarget: subhanallah).count, 0)
    }

    func testPartialPhraseNotCounted() {
        // half a dhikr is not a dhikr
        let transcript = "سبحان"
        XCTAssertEqual(DhikrMatcher.findMatches(compactTranscript: transcript, compactTarget: subhanallah).count, 0)
    }

    // MARK: - bestMatch (shared by committed ingestion and volatile scans)

    func testBestMatchPicksLongerVariantWhenItProducesMoreMatches() {
        // salawat long-form recitation must resolve to the long form, not the short
        let longForm = ArabicNormalize.compact("اللهم صل وسلم على محمد")
        let shortForm = ArabicNormalize.compact("اللهم صل على محمد")
        let transcript = longForm + longForm
        let best = DhikrMatcher.bestMatch(compactTranscript: transcript, compactTargets: [shortForm, longForm])
        XCTAssertNotNil(best)
        XCTAssertEqual(best?.count, 2)
        // consumedUpTo reaching the end means the long form won; the short form
        // would leave suffix residue unconsumed
        XCTAssertEqual(best?.consumedUpTo, transcript.count)
    }

    func testBestMatchExactnessBreaksTies() {
        // identical count — the form matching exactly must win over a fuzzy one
        let form = ArabicNormalize.compact("سبحان الله")
        let transcript = form + form
        let best = DhikrMatcher.bestMatch(compactTranscript: transcript, compactTargets: [form])
        XCTAssertEqual(best?.exactCount, 2)
    }

    func testBestMatchEmptyTranscript() {
        XCTAssertNil(DhikrMatcher.bestMatch(compactTranscript: "", compactTargets: [subhanallah]))
    }

    func testThresholdsAreLengthAware() {
        let short = DhikrMatcher.maxDistance(forTargetLength: 8)
        let long = DhikrMatcher.maxDistance(forTargetLength: 30)
        XCTAssertLessThanOrEqual(short, long, "short phrases must tolerate fewer edits")
    }

    func testMixedExactAndFuzzy() {
        // two clean, one with deletion (missing one char): سبحاناله
        let transcript = "سبحانالله" + "سبحاناله" + "سبحانالله"
        let matches = DhikrMatcher.findMatches(compactTranscript: transcript, compactTarget: subhanallah)
        XCTAssertEqual(matches.count, 3)
        XCTAssertEqual(matches.filter { $0.exact }.count, 2)
    }
}
