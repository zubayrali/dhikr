import Foundation

/// Volatile live-count state layered on top of SessionEngine's committed count.
///
/// SessionEngine remains the only authority that mutates committed counts. This
/// overlay tracks per-segment partial-match placeholders so the UI can show
/// progress while inference is still open, then retires each placeholder when
/// that exact segment's final transcript commits. Counts are monotonic within a
/// step: a conservative partial may race ahead, but the published count never
/// steps backwards when the authoritative final transcript lands.
public struct LiveCountOverlay: Equatable, Sendable {

    public private(set) var step: Int
    /// committed SessionEngine count for the current step (voice finals + taps)
    public private(set) var committedCount: Int
    /// committed + currently uncommitted partial placeholders
    public private(set) var estimatedCount: Int
    /// monotonic count suitable for display
    public private(set) var publishedCount: Int

    private var openSegmentID: Int?
    /// latest whole-segment partial match count, keyed by segment id
    private var partialMatches: [Int: Int] = [:]
    /// closed segments whose final transcript has not committed yet, in close order
    private var pendingFinalOrder: [Int] = []

    public init(step: Int = 0, committedCount: Int = 0) {
        self.step = step
        self.committedCount = committedCount
        self.estimatedCount = committedCount
        self.publishedCount = committedCount
    }

    @discardableResult
    public mutating func beginSegment(_ segmentID: Int) -> Int {
        if let open = openSegmentID, open != segmentID { close(open) }
        openSegmentID = segmentID
        return refresh()
    }

    /// A forced cap closed the previous open segment and immediately continued
    /// speech in a new segment. The old id becomes a pending-final placeholder.
    @discardableResult
    public mutating func rebaseSegment(_ segmentID: Int) -> Int {
        if let open = openSegmentID, open != segmentID {
            close(open)
            // Pre-cap partials scanned the whole unsplit segment. Once the cap
            // partition happens, an unknown portion of those matches belongs to
            // the continuation rather than the emitted prefix, so carrying them
            // as the prefix placeholder can double-count. Discard them instead;
            // the monotonic published count holds while final inference catches up.
            partialMatches.removeValue(forKey: open)
        }
        openSegmentID = segmentID
        return refresh()
    }

    @discardableResult
    public mutating func endSegment(_ segmentID: Int) -> Int {
        close(segmentID)
        return refresh()
    }

    /// Latest partial match count for the whole open segment. Partial snapshots
    /// are replaceable scans, not deltas; stale ids are ignored.
    @discardableResult
    public mutating func updatePartial(segmentID: Int, matches: Int) -> Int {
        guard segmentID == openSegmentID else { return publishedCount }
        partialMatches[segmentID] = max(0, matches)
        return refresh()
    }

    /// Retire one closed segment after its final transcript has been ingested by
    /// SessionEngine. `committedCount` is the engine's cumulative current-step count.
    @discardableResult
    public mutating func commitTranscript(segmentID: Int, committedCount: Int) -> Int {
        self.committedCount = max(0, committedCount)
        if let index = pendingFinalOrder.firstIndex(of: segmentID) {
            pendingFinalOrder.remove(at: index)
        }
        partialMatches.removeValue(forKey: segmentID)
        if openSegmentID == segmentID { openSegmentID = nil }
        return refresh()
    }

    /// Manual taps commit immediately but do not invalidate the open segment's
    /// volatile partial count — they are independent user input.
    @discardableResult
    public mutating func tap(committedCount: Int) -> Int {
        self.committedCount = max(0, committedCount)
        return refresh()
    }

    /// Step transitions invalidate all prior audio context: placeholders belong
    /// to the previous dhikr and must not leak into the next step.
    @discardableResult
    public mutating func reset(step: Int, committedCount: Int) -> Int {
        self.step = step
        self.committedCount = max(0, committedCount)
        openSegmentID = nil
        partialMatches = [:]
        pendingFinalOrder = []
        estimatedCount = self.committedCount
        publishedCount = self.committedCount
        return publishedCount
    }

    private mutating func close(_ segmentID: Int) {
        if openSegmentID == segmentID { openSegmentID = nil }
        if !pendingFinalOrder.contains(segmentID) {
            pendingFinalOrder.append(segmentID)
        }
    }

    private mutating func refresh() -> Int {
        let pending = pendingFinalOrder.reduce(0) { $0 + (partialMatches[$1] ?? 0) }
        let open = openSegmentID.flatMap { partialMatches[$0] } ?? 0
        estimatedCount = committedCount + pending + open
        publishedCount = max(publishedCount, estimatedCount)
        return publishedCount
    }
}
