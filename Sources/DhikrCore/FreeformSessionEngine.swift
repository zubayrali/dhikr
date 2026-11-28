import Foundation

/// Stage 3 of free-form detection: the session state machine.
///
/// Pure logic, fully testable, no AVFoundation. Consumes decoded intervals from
/// final transcripts (committed authority) and exposes per-dhikr count blocks,
/// cumulative totals, and milestone events.
///
/// Contracts (spec §4/§5):
/// - COLD-START GATE: a block opens only after the 2nd rhythmically-adjacent rep,
///   committing count=2 atomically — never a visible 1-then-correction. Casual
///   Arabic and Quran contain EXACT matches no threshold can reject; rhythm is
///   the hallucination filter. Exception: forms ≥28 compact chars open at k=1
///   when sim ≥ 0.88 (nobody recites hasbunallah-length phrases by accident).
/// - ACTIVE-BLOCK HYSTERESIS: with an extension block open, bare-prefix matches
///   absorb into it as blurred reps unless `bareStreakThreshold` consecutive
///   clean bares occur. Genuine prefix-ward switches are rare; blur is common.
///   Already-absorbed reps are never retroactively moved — published counts are
///   monotonic (live-counting invariants extend per-block).
/// - MILESTONES fire on per-dhikr CUMULATIVE crossings within the session.
public final class FreeformSessionEngine {

    public struct Block: Equatable, Sendable {
        public let id: Int
        public let dhikrId: String
        public internal(set) var count: Int
        /// true once the block is open and counting live; pending evidence is
        /// not a block — blocks only ever exist in committed states
        public init(id: Int, dhikrId: String, count: Int) {
            self.id = id
            self.dhikrId = dhikrId
            self.count = count
        }
    }

    /// k=1 exception threshold (compact form length)
    public var longFormLength = 28
    /// sim required for the k=1 exception
    public var longFormSim = 0.88
    /// max unmatched chars between rhythmically-adjacent reps, as a fraction of
    /// the matched form length (1.0 = up to one rep's worth of noise)
    public var gapRatio = 1.0
    /// max wall-clock seconds between rhythmically-adjacent reps across segments
    public var adjacencyWindow: TimeInterval = 5
    /// consecutive clean bare-prefix matches that defeat absorption
    public var bareStreakThreshold = 2
    /// sim at which a bare-prefix match counts as clean evidence of a real switch
    public var cleanSim = 0.95

    public private(set) var blocks: [Block] = []
    public private(set) var activeBlockId: Int?
    /// milestones fire once per dhikr per threshold per session
    public var onMilestone: ((String, Int) -> Void)?

    /// extension dhikrId → set of atomic dhikrIds whose forms prefix it
    private var atomicPrefixes: [String: Set<String>]

    private struct Pending {
        var dhikrId: String
        var count: Int
        var lastTime: TimeInterval
        var lastFormLength: Int
    }
    private var pending: Pending?
    private var nextBlockId = 1
    private var milestonesFired: [String: Set<Int>] = [:]
    /// extension dhikrId → current consecutive-clean-bare streak
    private var bareStreaks: [String: Int] = [:]
    private var lastMatchTime: TimeInterval?

    public init(adhkar: [Dhikr]) {
        self.atomicPrefixes = FreeformSessionEngine.atomicPrefixes(adhkar: adhkar)
    }

    /// Restore a persisted session — blocks, their committed counts, and the
    /// milestone-crossing memory (a 33 crossed before the crash must not fire
    /// again). Cold-start evidence does not survive restores: pending rhythm is
    /// inherently live. The active block is the most recent one — recitation
    /// continues where the user left off.
    public convenience init(adhkar: [Dhikr], restoring blocks: [FreeformBlock]) {
        self.init(adhkar: adhkar)
        for block in blocks {
            self.blocks.append(Block(id: block.id, dhikrId: block.dhikrId, count: block.count))
            nextBlockId = max(nextBlockId, block.id + 1)
        }
        activeBlockId = blocks.last?.id
        // milestones already fired are derived from restored totals: seed the
        // fired-set for every threshold the totals already cross
        for (dhikrId, total) in totalsByDhikr {
            var fired: Set<Int> = []
            if total >= 33 { fired.insert(33) }
            if total >= 100 { fired.insert(100) }
            if !fired.isEmpty { milestonesFired[dhikrId] = fired }
        }
    }

    /// Prefix relations keyed by dhikr id pair, derived from the library's
    /// compact forms — never hand-authored. extension dhikrId → atomic dhikrIds
    /// whose forms are proper string-prefixes of one of its forms.
    public static func atomicPrefixes(adhkar: [Dhikr]) -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for ext in adhkar {
            for pre in adhkar where pre.id != ext.id {
                let preForms = pre.compactForms.filter { $0.count >= CandidateExtractor.minimumFormLength }
                let extForms = ext.compactForms.filter { $0.count >= CandidateExtractor.minimumFormLength }
                let related = extForms.contains { ef in
                    preForms.contains { pf in pf.count < ef.count && ef.hasPrefix(pf) }
                }
                if related { result[ext.id, default: []].insert(pre.id) }
            }
        }
        return result
    }

    private var prefixMap: [String: Set<String>] { atomicPrefixes }

    // MARK: - committed ingestion

    /// Process one final segment's winning decode path. `time` is wall-clock
    /// seconds at segment end — rhythm evidence across segments.
    public func ingestFinal(intervals: [DecodedInterval], at time: TimeInterval) {
        var previousEnd: Int?
        for interval in intervals {
            let gapChars = previousEnd.map { interval.start - $0 } ?? 0
            ingestOne(interval, at: time, gapChars: max(0, gapChars))
            previousEnd = interval.end
        }
        lastMatchTime = time
    }

    private func ingestOne(_ m: DecodedInterval, at time: TimeInterval, gapChars: Int) {
        // 1. absorption: active extension block + bare atomic-prefix match
        if let activeId = activeBlockId,
           let active = blocks.first(where: { $0.id == activeId }),
           let atomics = prefixMap[active.dhikrId],
           atomics.contains(m.dhikrId) {
            let streak = bareStreaks[active.dhikrId, default: 0]
            let clean = m.sim >= cleanSim
            if streak + (clean ? 1 : 0) < bareStreakThreshold || !clean {
                if clean { bareStreaks[active.dhikrId] = streak + 1 } else { bareStreaks[active.dhikrId] = 0 }
                increment(activeId)
                return
            }
            // streak threshold reached: stop absorbing — fall through to normal
            // processing. Already-absorbed reps stay (monotonicity).
        }

        // 2. already-open block for this dhikr keeps counting — the active block
        //    or a return to an earlier dhikr re-opens a NEW block (spec §5), but
        //    reps of the ACTIVE dhikr always increment it directly
        if let activeId = activeBlockId,
           let idx = blocks.firstIndex(where: { $0.id == activeId }),
           blocks[idx].dhikrId == m.dhikrId {
            let activeDhikrId = blocks[idx].dhikrId
            bareStreaks[activeDhikrId] = 0
            if let p = pending,
               prefixMap[activeDhikrId]?.contains(p.dhikrId) == true {
                for _ in 0..<p.count { increment(activeId) }
                pending = nil
            }
            increment(activeId)
            return
        }

        // 3. cold-start gate
        let formLen = m.form.count
        let isLongDistinctive = formLen >= longFormLength && m.sim >= longFormSim
        if isLongDistinctive {
            openBlock(dhikrId: m.dhikrId, initialCount: 1)
            pending = nil
            return
        }

        let formLength = max(1, m.form.count)
        let rhythmicallyAdjacent: Bool
        if let p = pending, p.dhikrId == m.dhikrId {
            let timeOK = time - p.lastTime <= adjacencyWindow
            let gapOK = Double(gapChars) <= Double(formLength) * gapRatio || previousSegmentContinuity(time: time)
            rhythmicallyAdjacent = timeOK && gapOK
        } else {
            rhythmicallyAdjacent = false
        }

        if rhythmicallyAdjacent, var p = pending {
            p.count += 1
            p.lastTime = time
            pending = p
            if p.count >= 2 {
                openBlock(dhikrId: m.dhikrId, initialCount: p.count)
                pending = nil
            }
        } else {
            pending = Pending(dhikrId: m.dhikrId, count: 1, lastTime: time, lastFormLength: formLength)
        }
    }

    /// Consecutive segments in continuous recitation arrive within the adjacency
    /// window; char-gap evidence only exists within a segment.
    private func previousSegmentContinuity(time: TimeInterval) -> Bool {
        guard let last = lastMatchTime else { return false }
        return time - last <= adjacencyWindow
    }

    private func openBlock(dhikrId: String, initialCount: Int) {
        let block = Block(id: nextBlockId, dhikrId: dhikrId, count: initialCount)
        nextBlockId += 1
        blocks.append(block)
        activeBlockId = block.id
        bareStreaks[dhikrId] = 0
        fireMilestones(dhikrId: dhikrId)
    }

    private func increment(_ blockId: Int) {
        guard let idx = blocks.firstIndex(where: { $0.id == blockId }) else { return }
        blocks[idx].count += 1
        activeBlockId = blockId
        fireMilestones(dhikrId: blocks[idx].dhikrId)
    }

    private func fireMilestones(dhikrId: String) {
        let total = totalsByDhikr[dhikrId] ?? 0
        for threshold in [33, 100] {
            guard total >= threshold else { continue }
            var fired = milestonesFired[dhikrId, default: []]
            if fired.insert(threshold).inserted {
                milestonesFired[dhikrId] = fired
                onMilestone?(dhikrId, threshold)
            }
        }
    }

    /// Open a session-local discovered block atomically at its already-confirmed
    /// repetition count. This deliberately shares the exact committed-block path
    /// used by closed-set openings so totals and milestone memory stay identical.
    public func openDiscoveredBlock(dhikrId: String, initialCount: Int) {
        openBlock(dhikrId: dhikrId, initialCount: initialCount)
    }

    /// Add already-confirmed discovered repetitions monotonically. Auto-merge
    /// uses this when a newly mined duplicate is evidence for an existing
    /// ephemeral unit rather than a new discovery.
    public func addDiscoveredReps(dhikrId: String, count: Int) {
        guard count > 0 else { return }
        if let activeId = activeBlockId,
           let active = blocks.first(where: { $0.id == activeId }),
           active.dhikrId == dhikrId {
            for _ in 0..<count { increment(activeId) }
        } else {
            openDiscoveredBlock(dhikrId: dhikrId, initialCount: count)
        }
    }

    /// Discard uncommitted cold-start evidence. Used when a discovery explains
    /// text that a library needle had only tentatively matched.
    public func clearPending() {
        pending = nil
    }

    /// Refresh prefix-derived hysteresis after session-local needles join the
    /// detector mid-session. This keeps the absorption rule data-derived rather
    /// than freezing it to whatever library existed at session start.
    public func updatePrefixRelations(adhkar: [Dhikr]) {
        atomicPrefixes = FreeformSessionEngine.atomicPrefixes(adhkar: adhkar)
    }

    /// Retarget all committed blocks from an ephemeral discovery id to the id of
    /// the saved library dhikr. Milestone memory moves with them as a union so
    /// already-published crossings can never duplicate after promotion.
    public func migrateBlock(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        for index in blocks.indices where blocks[index].dhikrId == oldId {
            blocks[index] = Block(id: blocks[index].id, dhikrId: newId, count: blocks[index].count)
        }
        if let oldFired = milestonesFired.removeValue(forKey: oldId) {
            milestonesFired[newId, default: []].formUnion(oldFired)
        }
    }

    // MARK: - derived state

    public var totalsByDhikr: [String: Int] {
        var totals: [String: Int] = [:]
        for block in blocks { totals[block.dhikrId, default: 0] += block.count }
        return totals
    }

    public var activeBlock: Block? {
        guard let id = activeBlockId else { return nil }
        return blocks.first { $0.id == id }
    }

    // MARK: - taps & volatile display

    /// Tap increments the active block — before any block opens, a tap cannot
    /// attribute to a dhikr nothing has heard (spec §7) and is rejected.
    @discardableResult
    public func tap() -> Bool {
        guard let id = activeBlockId else { return false }
        increment(id)
        return true
    }

    /// Volatile partial-transcript evidence may ONLY advance the active block's
    /// displayed count upward; it never opens or switches blocks. The overlay
    /// keys on blockID — committed transcripts are the only authority for
    /// structural transitions. Returns the published count for the active block.
    public func volatileAdvance(activeBlockMatches: Int) -> Int {
        guard let idx = blocks.firstIndex(where: { $0.id == activeBlockId }) else { return 0 }
        // volatile matches estimate reps in the CURRENT open segment only —
        // display = committed + uncommitted overflow, never backwards
        return blocks[idx].count + max(0, activeBlockMatches)
    }
}
