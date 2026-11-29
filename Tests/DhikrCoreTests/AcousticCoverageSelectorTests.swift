import XCTest
@testable import DhikrCore

final class AcousticCoverageSelectorTests: XCTestCase {
    func testCoverageAnchorChoosesPlausibleCountNearestTokenMass() {
        let selection = AcousticCoverageSelector.select(
            scoresByCount: [1: -25.8, 2: -28.7, 3: -81.7],
            phraseTokenCount: 14,
            targetTokenCount: 24,
            plausibilityWindow: 15
        )
        XCTAssertEqual(selection?.repetitionCount, 2)
        XCTAssertEqual(selection?.candidateTokenCount, 28)
        XCTAssertEqual(selection?.tokenDelta, 4)
        XCTAssertEqual(selection?.logLikelihood, -28.7)
    }

    func testCoverageAnchorDoesNotForceAcousticallyImplausibleOvercount() {
        let selection = AcousticCoverageSelector.select(
            scoresByCount: [1: -41.6, 2: -39.8, 3: -107.1],
            phraseTokenCount: 17,
            targetTokenCount: 45,
            plausibilityWindow: 15
        )
        XCTAssertEqual(selection?.repetitionCount, 2)
        XCTAssertEqual(selection?.candidateTokenCount, 34)
        XCTAssertEqual(selection?.tokenDelta, -11)
    }

    func testEqualCoverageMismatchPrefersBetterAcousticScore() {
        let selection = AcousticCoverageSelector.select(
            scoresByCount: [1: -10.0, 2: -8.0],
            phraseTokenCount: 10,
            targetTokenCount: 15,
            plausibilityWindow: 15
        )
        XCTAssertEqual(selection?.repetitionCount, 2)
    }

    func testEmptyOrIneligibleScoresProduceNoSelection() {
        XCTAssertNil(AcousticCoverageSelector.select(
            scoresByCount: [:],
            phraseTokenCount: 10,
            targetTokenCount: 10
        ))
        XCTAssertNil(AcousticCoverageSelector.select(
            scoresByCount: [1: -1],
            phraseTokenCount: 0,
            targetTokenCount: 10
        ))
    }
}
