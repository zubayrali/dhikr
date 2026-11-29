import XCTest
@testable import DhikrCore

final class AcousticVerificationMappingTests: XCTestCase {

    // MARK: - compactIndexMap

    func testCompactIndexMapMatchesCompactOutputLength() {
        let raw = "استغفر الله العظيم إلا الله غفور رحيم"
        let compact = ArabicNormalize.compact(raw)
        let map = ArabicNormalize.compactIndexMap(raw)
        XCTAssertEqual(map.count, Array(compact.utf16).count)
    }

    func testCompactIndexMapPointsAtSourceCharacters() {
        let raw = "استغفر الله"
        let compact = ArabicNormalize.compact(raw)
        let compactUTF16 = Array(compact.utf16)
        let rawUTF16 = Array(raw.precomposedStringWithCanonicalMapping.utf16)
        let map = ArabicNormalize.compactIndexMap(raw)
        for (compactIndex, rawOffset) in map.enumerated() {
            XCTAssertEqual(compactUTF16[compactIndex], rawUTF16[rawOffset],
                           "compact index \(compactIndex) must map to the raw character it came from")
        }
        // الله begins at compact index 6 (ا س ت غ ف ر = 6 chars); its raw offset must be 7
        // (after the 6 letters + 1 space).
        XCTAssertEqual(map[6], 7)
    }

    func testCompactIndexMapUnifiesAlefVariantsToBaseLetterPosition() {
        let raw = "أستغفر إلا"
        let compact = ArabicNormalize.compact(raw)
        let map = ArabicNormalize.compactIndexMap(raw)
        XCTAssertTrue(compact.hasPrefix("استغفر"))
        // compact position 0 is plain alef in the output, but came from raw position 0 (أ).
        XCTAssertEqual(map[0], 0)
    }

    func testCompactIndexMapSkipsDiacritics() {
        // shadda + fatha on the lam: diacritics produce no compact output.
        let raw = "اللَّه"
        let compact = ArabicNormalize.compact(raw)
        XCTAssertEqual(compact, "الله")
        let map = ArabicNormalize.compactIndexMap(raw)
        XCTAssertEqual(map.count, 4)
        // compact positions: ا=raw0, ل=raw1, ل=raw2, ه=raw5 (raw3/4 are the diacritics)
        XCTAssertEqual(map, [0, 1, 2, 5])
    }

    func testCompactIndexMapCollapsesWhitespaceWithoutLosingPositions() {
        let raw = "استغفر   الله"
        let compact = ArabicNormalize.compact(raw)
        let map = ArabicNormalize.compactIndexMap(raw)
        // الله still starts at compact index 6; raw offset is 9 (6 letters + 3 spaces).
        XCTAssertEqual(map[6], 9)
    }

    // MARK: - token reconstruction

    private func makeTranscription(
        text: String,
        pieces: [String],
        emissionFrames: [Int],
        encoderFrames: Int = 100
    ) -> SegmentTranscription {
        SegmentTranscription(
            text: text,
            tokenIDs: Array(0..<pieces.count),
            emissionFrames: emissionFrames,
            encoderFrames: [Float](repeating: 0, count: encoderFrames * 384),
            encoderFrameCount: encoderFrames,
            encoderDimension: 384,
            tokenPieces: pieces
        )
    }

    func testTokenReconstructionMatchesDetokenizedText() {
        let detail = makeTranscription(
            text: "استغفر الله العظيم",
            pieces: ["▁استغفر", "▁الله", "▁العظيم"],
            emissionFrames: [3, 10, 18]
        )
        XCTAssertNotNil(detail.reconstructedTokenRanges())
    }

    func testTokenReconstructionHandlesMultiPieceWords() {
        // نعم split across two BPE pieces within one word.
        let detail = makeTranscription(
            text: "نعم المولى",
            pieces: ["▁ن", "عم", "▁المولى"],
            emissionFrames: [2, 4, 9]
        )
        XCTAssertNotNil(detail.reconstructedTokenRanges())
    }

    func testTokenReconstructionFailsOnMismatchedText() {
        let detail = makeTranscription(
            text: "استغفر الله",
            pieces: ["▁استغفر", "▁العظيم"],
            emissionFrames: [3, 10]
        )
        XCTAssertNil(detail.reconstructedTokenRanges())
    }

    // MARK: - compact range → token span

    func testTokenSpanSelectsTokensOverlappingCompactRange() {
        // compact: استغفراللهالعظيم — الله occupies compact [6, 10)
        let detail = makeTranscription(
            text: "استغفر الله العظيم",
            pieces: ["▁استغفر", "▁الله", "▁العظيم"],
            emissionFrames: [3, 10, 18]
        )
        let span = detail.tokenSpan(forCompactRange: 6..<10)
        XCTAssertEqual(span, 1..<2)
    }

    func testTokenSpanAcrossTwoWordsIncludesBothTokens() {
        let detail = makeTranscription(
            text: "استغفر الله العظيم",
            pieces: ["▁استغفر", "▁الله", "▁العظيم"],
            emissionFrames: [3, 10, 18]
        )
        // compact range covering استغفرالله = [0, 10)
        let span = detail.tokenSpan(forCompactRange: 0..<10)
        XCTAssertEqual(span, 0..<2)
    }

    func testTokenSpanWithFuzzyCompactRangeCoversInteriorTokens() {
        // Fuzzy decode intervals don't align exactly with word boundaries in compact
        // space. A range covering compact [4, 12) spans parts of all three words.
        let detail = makeTranscription(
            text: "استغفر الله العظيم",
            pieces: ["▁استغفر", "▁الله", "▁العظيم"],
            emissionFrames: [3, 10, 18]
        )
        let span = detail.tokenSpan(forCompactRange: 4..<12)
        XCTAssertNotNil(span)
        XCTAssertLessThanOrEqual(span?.lowerBound ?? .max, 1)
        XCTAssertGreaterThanOrEqual(span?.upperBound ?? .min, 2)
    }

    // MARK: - frame span

    func testFrameSpanUsesEmissionFramesWithMargin() {
        let detail = makeTranscription(
            text: "استغفر الله العظيم",
            pieces: ["▁استغفر", "▁الله", "▁العظيم"],
            emissionFrames: [3, 10, 18]
        )
        let span = detail.frameSpan(forCompactRange: 6..<10, marginFrames: 2)
        // الله token emits at frame 10; margin 2 → [8, 13)
        XCTAssertEqual(span, 8..<13)
    }

    func testFrameSpanClampsToEncoderBounds() {
        let detail = makeTranscription(
            text: "استغفر الله",
            pieces: ["▁استغفر", "▁الله"],
            emissionFrames: [1, 98],
            encoderFrames: 100
        )
        let span = detail.frameSpan(forCompactRange: 6..<10, marginFrames: 5)
        XCTAssertEqual(span?.lowerBound, 93)
        XCTAssertEqual(span?.upperBound, 100)
    }

    func testFrameSpanEmptyCompactRangeProducesNil() {
        let detail = makeTranscription(
            text: "استغفر الله",
            pieces: ["▁استغفر", "▁الله"],
            emissionFrames: [1, 5]
        )
        XCTAssertNil(detail.frameSpan(forCompactRange: 3..<3, marginFrames: 2))
    }
}
