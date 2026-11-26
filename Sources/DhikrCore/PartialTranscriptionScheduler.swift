import Foundation

/// Decides when an open speech segment is due for a droppable partial
/// transcription pass. Pure value type shared by live capture and the eval harness.
///
/// A due pass is consumed only when its snapshot is eligible. If inference is
/// busy at that point the pass is dropped rather than deferred; deferring would
/// allow back-to-back partial inference under load. Nothing ever queues behind
/// a partial pass.
public struct PartialTranscriptionScheduler: Equatable, Sendable {

    public let intervalFrames: Int
    public let minimumVoicedFrames: Int

    private var segmentID: Int?
    private var voicedFramesAtLastSnapshot = 0

    public init(intervalFrames: Int = 31, minimumVoicedFrames: Int = 31) {
        self.intervalFrames = max(1, intervalFrames)
        self.minimumVoicedFrames = max(1, minimumVoicedFrames)
    }

    public mutating func reset() {
        segmentID = nil
        voicedFramesAtLastSnapshot = 0
    }

    /// Observe the current open segment after one audio frame.
    /// - Parameters:
    ///   - segmentID: current open segment id, nil when speech is closed
    ///   - voicedFrames: total voiced frames inside that segment (not wall frames)
    ///   - snapshotIsEligible: whether the safety-trimmed snapshot is long enough
    ///   - inferenceBusy: whether the serialized inference chain has any work
    /// - Returns: true exactly when the caller should take and submit a snapshot now.
    public mutating func observe(
        segmentID: Int?,
        voicedFrames: Int,
        snapshotIsEligible: Bool,
        inferenceBusy: Bool
    ) -> Bool {
        guard let segmentID else {
            reset()
            return false
        }
        if self.segmentID != segmentID {
            self.segmentID = segmentID
            voicedFramesAtLastSnapshot = 0
        }
        guard voicedFrames >= minimumVoicedFrames,
              voicedFrames - voicedFramesAtLastSnapshot >= intervalFrames,
              snapshotIsEligible
        else { return false }

        // A busy pass is dropped, not deferred: deferring it would let partial
        // inference run back-to-back under load and violates the cost envelope.
        // Consume the interval here either way so only work that can start now
        // is ever submitted.
        voicedFramesAtLastSnapshot = voicedFrames
        return !inferenceBusy
    }
}
