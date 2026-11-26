import XCTest
@testable import DhikrCore

final class LiveCountOverlayTests: XCTestCase {

    func testPartialMatchesRaisePublishedCountWithoutCommitting() {
        var overlay = LiveCountOverlay()
        overlay.beginSegment(1)

        XCTAssertEqual(overlay.updatePartial(segmentID: 1, matches: 2), 2)
        XCTAssertEqual(overlay.committedCount, 0)
        XCTAssertEqual(overlay.estimatedCount, 2)
        XCTAssertEqual(overlay.publishedCount, 2)
    }

    func testClosedSegmentPlaceholderRetiresWhenFinalCommits() {
        var overlay = LiveCountOverlay()
        overlay.beginSegment(1)
        overlay.updatePartial(segmentID: 1, matches: 3)
        overlay.endSegment(1)

        XCTAssertEqual(overlay.publishedCount, 3)
        overlay.commitTranscript(segmentID: 1, committedCount: 4)

        XCTAssertEqual(overlay.committedCount, 4)
        XCTAssertEqual(overlay.estimatedCount, 4)
        XCTAssertEqual(overlay.publishedCount, 4)
    }

    func testNextSegmentPartialAddsToCommittedCountWithoutDoubleCounting() {
        var overlay = LiveCountOverlay()
        overlay.beginSegment(1)
        overlay.updatePartial(segmentID: 1, matches: 2)
        overlay.endSegment(1)
        overlay.commitTranscript(segmentID: 1, committedCount: 2)

        overlay.beginSegment(2)
        overlay.updatePartial(segmentID: 2, matches: 1)

        XCTAssertEqual(overlay.estimatedCount, 3)
        XCTAssertEqual(overlay.publishedCount, 3)
    }

    func testStalePartialForClosedSegmentIsIgnored() {
        var overlay = LiveCountOverlay()
        overlay.beginSegment(1)
        overlay.updatePartial(segmentID: 1, matches: 2)
        overlay.endSegment(1)

        overlay.updatePartial(segmentID: 1, matches: 5)

        XCTAssertEqual(overlay.estimatedCount, 2)
        XCTAssertEqual(overlay.publishedCount, 2)
    }

    func testFinalRegressionDoesNotLowerPublishedCount() {
        var overlay = LiveCountOverlay()
        overlay.beginSegment(1)
        overlay.updatePartial(segmentID: 1, matches: 3)
        overlay.endSegment(1)

        overlay.commitTranscript(segmentID: 1, committedCount: 2)

        XCTAssertEqual(overlay.committedCount, 2)
        XCTAssertEqual(overlay.estimatedCount, 2)
        XCTAssertEqual(overlay.publishedCount, 3)
    }

    func testTapDuringOpenSegmentAddsToVolatileEstimate() {
        var overlay = LiveCountOverlay()
        overlay.beginSegment(1)
        overlay.updatePartial(segmentID: 1, matches: 2)

        overlay.tap(committedCount: 1)
        XCTAssertEqual(overlay.estimatedCount, 3)

        overlay.updatePartial(segmentID: 1, matches: 3)
        XCTAssertEqual(overlay.estimatedCount, 4)
        XCTAssertEqual(overlay.publishedCount, 4)
    }

    func testForcedCapRebaseDiscardsPreSplitPartialButKeepsMonotonicDisplay() {
        var overlay = LiveCountOverlay()
        overlay.beginSegment(1)
        overlay.updatePartial(segmentID: 1, matches: 2)

        // The pre-cap partial scanned the whole unsplit segment. After the cap,
        // part of that audio belongs to the continuation, so those matches cannot
        // be attributed to the emitted prefix conservatively.
        overlay.rebaseSegment(2)
        XCTAssertEqual(overlay.estimatedCount, 0)
        XCTAssertEqual(overlay.publishedCount, 2)

        overlay.updatePartial(segmentID: 2, matches: 1)
        XCTAssertEqual(overlay.estimatedCount, 1)
        overlay.commitTranscript(segmentID: 1, committedCount: 2)
        XCTAssertEqual(overlay.estimatedCount, 3)

        overlay.endSegment(2)
        overlay.commitTranscript(segmentID: 2, committedCount: 3)
        XCTAssertEqual(overlay.estimatedCount, 3)
        XCTAssertEqual(overlay.publishedCount, 3)
    }

    func testStepResetClearsVolatileState() {
        var overlay = LiveCountOverlay()
        overlay.beginSegment(1)
        overlay.updatePartial(segmentID: 1, matches: 4)

        overlay.reset(step: 1, committedCount: 0)

        XCTAssertEqual(overlay.committedCount, 0)
        XCTAssertEqual(overlay.estimatedCount, 0)
        XCTAssertEqual(overlay.publishedCount, 0)
    }
}

final class PartialTranscriptionSchedulerTests: XCTestCase {

    func testFiresOnlyAfterMinimumVoicedAudio() {
        var scheduler = PartialTranscriptionScheduler(intervalFrames: 3, minimumVoicedFrames: 3)
        XCTAssertFalse(scheduler.observe(segmentID: 1, voicedFrames: 2, snapshotIsEligible: true, inferenceBusy: false))
        XCTAssertTrue(scheduler.observe(segmentID: 1, voicedFrames: 3, snapshotIsEligible: true, inferenceBusy: false))
    }

    func testBusyInferenceDropsTheDueSnapshotWithoutQueueing() {
        var scheduler = PartialTranscriptionScheduler(intervalFrames: 3, minimumVoicedFrames: 3)
        XCTAssertFalse(scheduler.observe(segmentID: 1, voicedFrames: 3, snapshotIsEligible: true, inferenceBusy: true))
        // the busy pass was dropped, not queued: the next pass requires another
        // full interval of new voiced audio
        XCTAssertFalse(scheduler.observe(segmentID: 1, voicedFrames: 4, snapshotIsEligible: true, inferenceBusy: false))
        XCTAssertTrue(scheduler.observe(segmentID: 1, voicedFrames: 6, snapshotIsEligible: true, inferenceBusy: false))
    }

    func testNextSnapshotWaitsForAnotherIntervalOfNewVoicedAudio() {
        var scheduler = PartialTranscriptionScheduler(intervalFrames: 3, minimumVoicedFrames: 3)
        XCTAssertTrue(scheduler.observe(segmentID: 1, voicedFrames: 3, snapshotIsEligible: true, inferenceBusy: false))
        XCTAssertFalse(scheduler.observe(segmentID: 1, voicedFrames: 5, snapshotIsEligible: true, inferenceBusy: false))
        XCTAssertTrue(scheduler.observe(segmentID: 1, voicedFrames: 6, snapshotIsEligible: true, inferenceBusy: false))
    }

    func testIneligibleSnapshotDoesNotConsumeTheDuePass() {
        var scheduler = PartialTranscriptionScheduler(intervalFrames: 3, minimumVoicedFrames: 3)
        XCTAssertFalse(scheduler.observe(segmentID: 1, voicedFrames: 3, snapshotIsEligible: false, inferenceBusy: false))
        XCTAssertTrue(scheduler.observe(segmentID: 1, voicedFrames: 3, snapshotIsEligible: true, inferenceBusy: false))
    }

    func testNewSegmentCanSnapshotImmediatelyWhenItAlreadyContainsEnoughAudio() {
        var scheduler = PartialTranscriptionScheduler(intervalFrames: 3, minimumVoicedFrames: 3)
        XCTAssertTrue(scheduler.observe(segmentID: 1, voicedFrames: 3, snapshotIsEligible: true, inferenceBusy: false))
        // forced-cap remainder may already contain several seconds of voiced audio
        XCTAssertTrue(scheduler.observe(segmentID: 2, voicedFrames: 10, snapshotIsEligible: true, inferenceBusy: false))
    }

    func testClosedSegmentNeverProducesPartialSnapshots() {
        var scheduler = PartialTranscriptionScheduler(intervalFrames: 3, minimumVoicedFrames: 3)
        XCTAssertFalse(scheduler.observe(segmentID: nil, voicedFrames: 10, snapshotIsEligible: true, inferenceBusy: false))
    }
}
