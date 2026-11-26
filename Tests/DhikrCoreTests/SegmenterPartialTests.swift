import XCTest
@testable import DhikrCore

final class SegmenterPartialTests: XCTestCase {

    let frame = [Float](repeating: 0.1, count: 512)

    func testOpenSegmentSnapshotTrimsSafetyTail() {
        var seg = SpeechSegmenter()
        for _ in 0..<5 { _ = seg.feed(frame: frame, speechProbability: 0.1) }
        for _ in 0..<20 { _ = seg.feed(frame: frame, speechProbability: 0.9) }

        // 5 pre-roll/speech-start frames + 17 later frames = 25 open frames;
        // trimming 320ms removes 10 frames.
        let snapshot = seg.openSegmentSnapshot(trimmingTailMs: 320)
        XCTAssertEqual(seg.openSegmentVoicedFrames, 20)
        XCTAssertEqual(snapshot?.count, 15 * 512)
    }

    func testOpenSegmentSnapshotDisappearsWhenSpeechCloses() {
        var seg = SpeechSegmenter()
        for _ in 0..<10 { _ = seg.feed(frame: frame, speechProbability: 0.9) }
        XCTAssertNotNil(seg.openSegmentSnapshot(trimmingTailMs: 0))
        for _ in 0..<16 { _ = seg.feed(frame: frame, speechProbability: 0.1) }
        XCTAssertNil(seg.openSegmentSnapshot(trimmingTailMs: 0))
        XCTAssertNil(seg.openSegmentID)
    }

    func testForcedCapRebasesTheOpenSegmentID() {
        var cfg = SpeechSegmenter.Config()
        cfg.maxSegmentMs = 2000
        var seg = SpeechSegmenter(config: cfg)
        var closedIDs: [Int] = []
        var rebasedIDs: [Int] = []

        for i in 0..<100 {
            // distinct quiet dip late in the first cap window, so the forced cut
            // leaves a short remainder instead of pathologically recapping every frame
            let energy: Float = (i == 50) ? 0.02 : 0.1
            let frame = [Float](repeating: energy, count: 512)
            for output in seg.feed(frame: frame, speechProbability: 0.9) {
                switch output {
                case .segment(_, segmentID: let id):
                    closedIDs.append(id)
                case .segmentRebased(segmentID: let id):
                    rebasedIDs.append(id)
                case .speechStarted, .speechEnded:
                    break
                }
            }
        }

        XCTAssertEqual(closedIDs.count, 1)
        XCTAssertEqual(rebasedIDs.count, 1)
        XCTAssertNotEqual(closedIDs.first, rebasedIDs.first)
        XCTAssertEqual(seg.openSegmentID, rebasedIDs.first)
        XCTAssertGreaterThan(seg.openSegmentVoicedFrames, 0)
    }

    func testSegmentLifecycleOutputsCarryOneStableSegmentID() {
        var seg = SpeechSegmenter()
        var startedID: Int?
        var closedID: Int?
        var endedID: Int?

        for _ in 0..<10 {
            for output in seg.feed(frame: frame, speechProbability: 0.9) {
                if case .speechStarted(segmentID: let id) = output { startedID = id }
            }
        }
        for _ in 0..<16 {
            for output in seg.feed(frame: frame, speechProbability: 0.1) {
                switch output {
                case .segment(_, segmentID: let id): closedID = id
                case .speechEnded(segmentID: let id): endedID = id
                default: break
                }
            }
        }

        XCTAssertNotNil(startedID)
        XCTAssertEqual(closedID, startedID)
        XCTAssertEqual(endedID, startedID)
    }
}
