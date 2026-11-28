import Foundation

/// Coordinates closed-set free-form detection, open-set repetition mining, and
/// committed session state behind one pure-Swift seam. Final transcripts are the
/// only committed input; partials are read-only volatile estimates.
public final class FreeformDetectionPipeline {

    public struct IngestResult: Equatable, Sendable {
        public let decodedPath: [DecodedInterval]
        public let newlyDiscovered: DiscoveredPattern?
        public let hadActivity: Bool
        public let refinedDiscoveries: [String: String]
        public let mergedInto: String?

        public init(
            decodedPath: [DecodedInterval],
            newlyDiscovered: DiscoveredPattern?,
            hadActivity: Bool,
            refinedDiscoveries: [String: String] = [:],
            mergedInto: String? = nil
        ) {
            self.decodedPath = decodedPath
            self.newlyDiscovered = newlyDiscovered
            self.hadActivity = hadActivity
            self.refinedDiscoveries = refinedDiscoveries
            self.mergedInto = mergedInto
        }
    }

    public let engine: FreeformSessionEngine
    public private(set) var discoveredAdhkar: [String: Dhikr]
    public var openSetEnabled: Bool

    private var baseAdhkar: [Dhikr]
    private var extractor: CandidateExtractor
    private var prefixRelations: [SuffixVerifier.PrefixRelation]
    private var buffer = RollingTranscriptBuffer()
    private var consensus = DiscoveryConsensus()
    private let minerConfig: RepetitionMiner.Config
    private var stitchTail: [UInt16] = []
    private var cumulativeCompactChars = 0
    private var ingestedIntervals: [(dhikrId: String, range: Range<Int>, committed: Bool)] = []
    private let stitchCarryoverCompactChars = 120
    private let frontierDeferralMinimumFormLength = 81
    private var discoveryBirthCompacts: [String: [String]] = [:]

    /// Decode evidence that already became committed session evidence. Rolling
    /// buffer offsets are unstable across drains/eviction, so duplicate birth
    /// accounting uses timestamped word-bounded text provenance instead.
    private struct CommittedMatch: Equatable, Sendable {
        var time: TimeInterval
        var compact: String
    }
    private var committedMatches: [CommittedMatch] = []

    private struct FinalDecode {
        var ingestPath: [DecodedInterval]
        var coverageRanges: [Range<Int>]
        var fullyWithinSegment: [Bool]
        var globalRanges: [Range<Int>]
        var clearsSubsumedPending: Bool = false
    }

    public init(
        libraryAdhkar: [Dhikr],
        restoring blocks: [FreeformBlock] = [],
        openSetEnabled: Bool = true,
        minerConfig: RepetitionMiner.Config = .default
    ) {
        self.baseAdhkar = libraryAdhkar
        let libraryIds = Set(libraryAdhkar.map(\.id))
        var restoredDiscoveries: [String: Dhikr] = [:]
        for block in blocks {
            guard let arabic = block.discoveredArabic,
                  !libraryIds.contains(block.dhikrId),
                  restoredDiscoveries[block.dhikrId] == nil
            else { continue }
            restoredDiscoveries[block.dhikrId] = Dhikr(
                id: block.dhikrId,
                arabic: arabic,
                transliteration: "",
                defaultTarget: 100,
                origin: .discovered
            )
        }
        self.discoveredAdhkar = restoredDiscoveries
        for (id, dhikr) in restoredDiscoveries {
            let stateBlock = blocks.first(where: { $0.dhikrId == id })
            consensus.restore(
                id: id,
                arabic: dhikr.arabic,
                samples: stateBlock?.discoverySamples ?? [dhikr.arabic],
                locked: stateBlock?.discoveryLocked ?? false,
                converged: stateBlock?.discoveryConverged ?? false
            )
            if let aliases = stateBlock?.discoveryBirthCompacts, !aliases.isEmpty {
                discoveryBirthCompacts[id] = aliases
            } else {
                discoveryBirthCompacts[id] = [ArabicNormalize.compact(dhikr.arabic)]
            }
        }
        self.openSetEnabled = openSetEnabled
        self.minerConfig = minerConfig
        self.engine = FreeformSessionEngine(adhkar: libraryAdhkar, restoring: blocks)
        self.extractor = CandidateExtractor(adhkar: libraryAdhkar)
        self.prefixRelations = SuffixVerifier.relations(adhkar: libraryAdhkar)
        rebuildNeedles()
    }

    public func ingestFinal(
        text: String,
        at time: TimeInterval,
        continuesPreviousSegment: Bool = false,
        continuesIntoNextSegment: Bool = false
    ) -> IngestResult {
        if !continuesPreviousSegment { resetStitchingState() }
        let norm = ArabicNormalize.normalize(text)
        let compact = ArabicNormalize.compact(text)
        let scalars = Array(compact.utf16)
        let finalDecode = applyingFrontierDeferral(
            decodeFinal(scalars: scalars),
            scalars: scalars,
            continuesIntoNextSegment: continuesIntoNextSegment
        )
        let path = finalDecode.ingestPath
        let coveredChars = finalDecode.coverageRanges.reduce(0) { $0 + max(0, $1.upperBound - $1.lowerBound) }
        let coverage = scalars.count > 0 ? Double(coveredChars) / Double(scalars.count) : 0

        var refinedDiscoveries: [String: String] = [:]
        var mergedInto: String?
        var pattern: DiscoveredPattern?
        var committedPath = path
        var appendedForPrecommitMining = false
        var segmentStartInBuffer = 0

        // Exact high-coverage library text must commit normally; however, while
        // no block is active a high-coverage short super-phrase is still only a
        // hypothesis. Mining before the cold-start gate is what prevents its
        // library prefix from opening the wrong block first. Near-total coverage
        // (>=0.95) is treated as explained library text rather than residual.
        if openSetEnabled && (coverage < 0.60 || (engine.activeBlockId == nil && coverage < 0.95)) {
            // High-coverage library text is mined on a speculative copy. If it
            // does not produce a super-phrase, only its unexplained residual may
            // enter the rolling buffer; retaining the whole stitched/capped
            // segment would duplicate carryover and manufacture cross-boundary
            // pseudo-repetitions. Low-coverage text is mostly unknown evidence
            // and is retained in full either way.
            var speculativeBuffer = buffer
            speculativeBuffer.append(normalizedText: norm, at: time)
            segmentStartInBuffer = max(0, speculativeBuffer.compactCount - scalars.count)
            pattern = RepetitionMiner.mine(
                buffer: speculativeBuffer,
                knownCompactForms: knownMiningCompactForms(),
                config: minerConfig
            )
            var rejectedCrossBoundaryTheft = false
            if let mined = pattern,
               !patternRespectsDecodedIntervals(
                   mined,
                   path: path,
                   segmentStartInBuffer: segmentStartInBuffer,
                   segmentLength: scalars.count
               ) {
                // A shifted window inside repeated library text can look like a
                // long repeated template once a few unknown tail words arrive.
                // That is cross-boundary theft, not a super-phrase: reject it
                // conservatively and let the library decode commit normally.
                pattern = nil
                rejectedCrossBoundaryTheft = true
            }
            if pattern != nil || (coverage < 0.60 && !rejectedCrossBoundaryTheft) {
                buffer = speculativeBuffer
                appendedForPrecommitMining = true
            }
            if let pattern {
                committedPath = filterSubsumedIntervals(
                    path,
                    pattern: pattern,
                    segmentStartInBuffer: segmentStartInBuffer,
                    segmentLength: scalars.count
                )
            }
        }

        let segmentGlobalStart = cumulativeCompactChars
        if finalDecode.clearsSubsumedPending {
            engine.clearPending()
        }
        let committedFlags = engine.ingestFinal(
            intervals: committedPath,
            at: time,
            continuesPreviousSegment: continuesPreviousSegment,
            segmentCompactLength: scalars.count
        )
        recordIngestedIntervals(finalDecode: finalDecode, committedPath: committedPath, committedFlags: committedFlags)
        recordCommittedMatches(committedPath, normalizedText: norm, compactLength: scalars.count, at: time)
        advanceStitchingState(appending: scalars)
        guard openSetEnabled else {
            return IngestResult(decodedPath: committedPath, newlyDiscovered: nil, hadActivity: !committedPath.isEmpty)
        }

        if !appendedForPrecommitMining {
            updateRollingBuffer(normalizedText: norm, compactLength: scalars.count, coverageRanges: finalDecode.coverageRanges, at: time)
            pattern = RepetitionMiner.mine(
                buffer: buffer,
                knownCompactForms: knownMiningCompactForms(),
                config: minerConfig
            )
        }

        for (id, refined) in recordConsensusEvidence(finalDecode: finalDecode, committedPath: committedPath, normalizedText: norm, compactLength: scalars.count) {
            refinedDiscoveries[id] = refined
        }

        guard let pattern else {
            return IngestResult(
                decodedPath: committedPath,
                newlyDiscovered: nil,
                hadActivity: !committedPath.isEmpty,
                refinedDiscoveries: refinedDiscoveries,
                mergedInto: nil
            )
        }

        // The deterministic birth hash can recur after a refinement or manual
        // correction. That is additional evidence for the same ephemeral unit,
        // never authority to overwrite a lock or delete/reseed its consensus.
        if discoveredAdhkar[pattern.id] != nil {
            engine.clearPending()
            let additionalCount = uncommittedOccurrenceCount(pattern)
            if additionalCount > 0 {
                engine.addDiscoveredReps(dhikrId: pattern.id, count: additionalCount)
            }
            for text in pattern.occurrenceTexts {
                consensus.recordOccurrence(id: pattern.id, matchedText: text, trailingGap: nil)
            }
            if let refined = consensus.proposedRefinement(
                for: pattern.id,
                knownLibraryCompactForms: baseAdhkar.flatMap(\.compactForms),
                config: minerConfig
            ) {
                replaceDiscoveredArabic(id: pattern.id, arabic: refined)
                refinedDiscoveries[pattern.id] = refined
                rebuildNeedles()
            }
            buffer.drainPrefix(upToCompactOffset: pattern.consumedUpTo)
            return IngestResult(
                decodedPath: committedPath,
                newlyDiscovered: nil,
                hadActivity: true,
                refinedDiscoveries: refinedDiscoveries,
                mergedInto: nil
            )
        }

        if let target = discoveredAdhkar.values.sorted(by: { $0.id < $1.id }).first(where: {
            $0.id != pattern.id && DiscoveryConsensus.shouldAutoMerge(candidateArabic: pattern.arabic, into: $0.arabic)
        }) {
            engine.clearPending()
            let additionalCount = uncommittedOccurrenceCount(pattern)
            if additionalCount > 0 {
                engine.addDiscoveredReps(dhikrId: target.id, count: additionalCount)
            }
            consensus.mergeSamples(from: pattern.id, into: target.id, incomingTexts: pattern.occurrenceTexts)
            mergeBirthAliases(from: pattern.id, into: target.id, extraCompact: pattern.compact)
            if let refined = consensus.proposedRefinement(
                for: target.id,
                knownLibraryCompactForms: baseAdhkar.flatMap(\.compactForms),
                config: minerConfig
            ) {
                replaceDiscoveredArabic(id: target.id, arabic: refined)
                refinedDiscoveries[target.id] = refined
                rebuildNeedles()
            }
            buffer.drainPrefix(upToCompactOffset: pattern.consumedUpTo)
            mergedInto = target.id
            return IngestResult(
                decodedPath: committedPath,
                newlyDiscovered: nil,
                hadActivity: true,
                refinedDiscoveries: refinedDiscoveries,
                mergedInto: mergedInto
            )
        }

        let ephemeral = Dhikr(
            id: pattern.id,
            arabic: pattern.arabic,
            transliteration: "",
            defaultTarget: 100,
            origin: .discovered
        )
        discoveredAdhkar[pattern.id] = ephemeral
        discoveryBirthCompacts[pattern.id] = [pattern.compact]
        consensus.seed(id: pattern.id, arabic: pattern.arabic, occurrenceTexts: pattern.occurrenceTexts)
        rebuildNeedles()
        engine.clearPending()
        let initialCount = max(1, uncommittedOccurrenceCount(pattern))
        engine.openDiscoveredBlock(dhikrId: pattern.id, initialCount: initialCount)
        recordDiscoveredIngestedOccurrences(
            pattern: pattern,
            segmentStartInBuffer: appendedForPrecommitMining ? segmentStartInBuffer : max(0, buffer.compactCount - scalars.count),
            segmentGlobalStart: segmentGlobalStart,
            segmentLength: scalars.count
        )
        buffer.drainPrefix(upToCompactOffset: pattern.consumedUpTo)
        return IngestResult(
            decodedPath: committedPath,
            newlyDiscovered: pattern,
            hadActivity: true,
            refinedDiscoveries: refinedDiscoveries,
            mergedInto: nil
        )
    }

    /// Volatile partial evidence for the active block only. This performs a
    /// fresh decode but never mutates the rolling buffer, miner state, or engine.
    public func volatileActiveReps(inPartial text: String) -> Int {
        guard let active = engine.activeBlock else { return 0 }
        let scalars = Array(ArabicNormalize.compact(text).utf16)
        let path = decodePath(scalars: scalars)
        return path.filter { $0.dhikrId == active.dhikrId }.count
    }

    @discardableResult
    public func tap() -> Bool {
        engine.tap()
    }

    public func promoteDiscovered(from discoveredId: String, to savedDhikr: Dhikr) {
        guard discoveredAdhkar.removeValue(forKey: discoveredId) != nil else { return }
        consensus.remove(id: discoveredId)
        discoveryBirthCompacts.removeValue(forKey: discoveredId)
        if let existingIndex = baseAdhkar.firstIndex(where: { $0.id == savedDhikr.id }) {
            baseAdhkar[existingIndex] = savedDhikr
        } else {
            baseAdhkar.append(savedDhikr)
        }
        engine.migrateBlock(from: discoveredId, to: savedDhikr.id)
        rebuildNeedles()
    }

    @discardableResult
    public func updateDiscoveredArabic(id: String, arabic: String) -> Bool {
        let trimmed = ArabicNormalize.normalize(arabic)
        guard var existing = discoveredAdhkar[id],
              ArabicNormalize.compact(trimmed).count >= CandidateExtractor.minimumFormLength else { return false }
        existing = Dhikr(
            id: existing.id,
            arabic: trimmed,
            transliteration: existing.transliteration,
            defaultTarget: existing.defaultTarget,
            variants: existing.variants,
            origin: existing.origin
        )
        discoveredAdhkar[id] = existing
        consensus.lock(id: id, arabic: trimmed)
        rebuildNeedles()
        return true
    }

    @discardableResult
    public func mergeDiscovered(from sourceId: String, into targetId: String) -> Bool {
        guard sourceId != targetId,
              discoveredAdhkar[sourceId] != nil,
              discoveredAdhkar[targetId] != nil || baseAdhkar.contains(where: { $0.id == targetId }) else { return false }
        discoveredAdhkar.removeValue(forKey: sourceId)
        mergeBirthAliases(from: sourceId, into: targetId, extraCompact: nil)
        if discoveredAdhkar[targetId] != nil {
            consensus.mergeSamples(from: sourceId, into: targetId, incomingTexts: [])
        } else {
            consensus.remove(id: sourceId)
        }
        engine.migrateBlock(from: sourceId, to: targetId)
        rebuildNeedles()
        return true
    }

    public func discoverySnapshot(for dhikrId: String) -> DiscoveryConsensus.Snapshot? {
        consensus.snapshot(for: dhikrId)
    }

    public func discoveryBirthCompacts(for dhikrId: String) -> [String] {
        discoveryBirthCompacts[dhikrId] ?? []
    }

    public func displayArabic(for dhikrId: String) -> String? {
        allAdhkar().first { $0.id == dhikrId }?.arabic
    }

    public func displayLabel(for dhikrId: String) -> String {
        guard let dhikr = allAdhkar().first(where: { $0.id == dhikrId }) else { return dhikrId }
        return dhikr.transliteration.isEmpty ? dhikr.arabic : dhikr.transliteration
    }

    public func isDiscovered(_ dhikrId: String) -> Bool {
        discoveredAdhkar[dhikrId] != nil
    }

    private func applyingFrontierDeferral(
        _ decode: FinalDecode,
        scalars: [UInt16],
        continuesIntoNextSegment: Bool
    ) -> FinalDecode {
        guard continuesIntoNextSegment, !decode.ingestPath.isEmpty else { return decode }
        let windowScalars = stitchTail + scalars
        let windowBase = cumulativeCompactChars - stitchTail.count
        let hypotheses = extractor.extractFrontierPrefixes(
            compactTranscript: windowScalars,
            minimumFormLength: frontierDeferralMinimumFormLength
        )
        guard !hypotheses.isEmpty else { return decode }
        var result = decode
        result.ingestPath = []
        result.fullyWithinSegment = []
        result.globalRanges = []
        for (index, interval) in decode.ingestPath.enumerated() {
            guard index < decode.globalRanges.count else { continue }
            let globalRange = decode.globalRanges[index]
            let intervalLength = max(1, globalRange.count)
            let deferred = hypotheses.contains { hypothesis in
                guard hypothesis.dhikrId != interval.dhikrId,
                      hypothesis.form.count > interval.form.count else { return false }
                let hypothesisRange = (windowBase + hypothesis.start)..<(windowBase + hypothesis.end)
                let overlap = min(globalRange.upperBound, hypothesisRange.upperBound) - max(globalRange.lowerBound, hypothesisRange.lowerBound)
                return overlap > 0 && Double(overlap) / Double(intervalLength) >= 0.5
            }
            guard !deferred else { continue }
            result.ingestPath.append(interval)
            if index < decode.fullyWithinSegment.count {
                result.fullyWithinSegment.append(decode.fullyWithinSegment[index])
            }
            if index < decode.globalRanges.count {
                result.globalRanges.append(decode.globalRanges[index])
            }
        }
        return result
    }

    private func decodeFinal(scalars: [UInt16]) -> FinalDecode {
        guard !stitchTail.isEmpty else {
            let path = decodePath(scalars: scalars)
            let globalRanges = path.map { (cumulativeCompactChars + $0.start)..<(cumulativeCompactChars + $0.end) }
            return FinalDecode(
                ingestPath: path,
                coverageRanges: path.map { $0.start..<$0.end },
                fullyWithinSegment: path.map { _ in true },
                globalRanges: globalRanges
            )
        }

        let currentStart = cumulativeCompactChars
        let currentEnd = currentStart + scalars.count
        let windowBase = currentStart - stitchTail.count
        let combinedPath = decodePath(scalars: stitchTail + scalars)

        var coverageRanges: [Range<Int>] = []
        var ingestPath: [DecodedInterval] = []
        var fullyWithinSegment: [Bool] = []
        var globalRanges: [Range<Int>] = []
        var clearsSubsumedPending = false
        for interval in combinedPath {
            let globalStart = windowBase + interval.start
            let globalEnd = windowBase + interval.end

            let clippedStart = max(globalStart, currentStart)
            let clippedEnd = min(globalEnd, currentEnd)
            if clippedEnd > clippedStart {
                coverageRanges.append((clippedStart - currentStart)..<(clippedEnd - currentStart))
            }

            guard globalEnd > currentStart, clippedEnd > clippedStart else { continue }
            let globalRange = globalStart..<globalEnd
            if isAlreadyIngested(globalRange, dhikrId: interval.dhikrId) {
                if overlapsUncommittedPrior(globalRange) {
                    clearsSubsumedPending = true
                }
                continue
            }
            ingestPath.append(DecodedInterval(
                start: clippedStart - currentStart,
                end: clippedEnd - currentStart,
                dhikrId: interval.dhikrId,
                form: interval.form,
                dist: interval.dist,
                sim: interval.sim
            ))
            fullyWithinSegment.append(globalStart >= currentStart && globalEnd <= currentEnd)
            globalRanges.append(globalRange)
        }

        return FinalDecode(
            ingestPath: ingestPath,
            coverageRanges: coverageRanges,
            fullyWithinSegment: fullyWithinSegment,
            globalRanges: globalRanges,
            clearsSubsumedPending: clearsSubsumedPending
        )
    }

    private func recordIngestedIntervals(finalDecode: FinalDecode, committedPath: [DecodedInterval], committedFlags: [Bool]) {
        var globalRangeByKey: [String: Range<Int>] = [:]
        for (index, interval) in finalDecode.ingestPath.enumerated() where index < finalDecode.globalRanges.count {
            globalRangeByKey["\(interval.start):\(interval.end):\(interval.dhikrId)"] = finalDecode.globalRanges[index]
        }
        for (index, interval) in committedPath.enumerated() {
            let key = "\(interval.start):\(interval.end):\(interval.dhikrId)"
            guard let globalRange = globalRangeByKey[key] else { continue }
            let isCommitted = index < committedFlags.count ? committedFlags[index] : false
            ingestedIntervals.append((interval.dhikrId, globalRange, isCommitted))
        }
    }

    private func recordDiscoveredIngestedOccurrences(
        pattern: DiscoveredPattern,
        segmentStartInBuffer: Int,
        segmentGlobalStart: Int,
        segmentLength: Int
    ) {
        for range in pattern.occurrences {
            let localStart = max(0, range.lowerBound - segmentStartInBuffer)
            let localEnd = min(segmentLength, range.upperBound - segmentStartInBuffer)
            guard localEnd > localStart else { continue }
            ingestedIntervals.append((
                pattern.id,
                (segmentGlobalStart + localStart)..<(segmentGlobalStart + localEnd),
                true
            ))
        }
    }

    private func isAlreadyIngested(_ range: Range<Int>, dhikrId: String) -> Bool {
        for prior in ingestedIntervals {
            let overlap = min(range.upperBound, prior.range.upperBound) - max(range.lowerBound, prior.range.lowerBound)
            guard overlap > 0 else { continue }
            let shorterLength = min(range.upperBound - range.lowerBound, prior.range.upperBound - prior.range.lowerBound)
            guard shorterLength > 0, Double(overlap) / Double(shorterLength) >= 0.5 else { continue }
            // An uncommitted trailing prefix (e.g., tahlil at a forced-cap cut)
            // must not block the longer extension (tahlil-wahdahu) once the
            // continuation completes it; same-dhikr or committed spans still dedupe.
            if prior.committed || prior.dhikrId == dhikrId {
                return true
            }
        }
        return false
    }

    private func overlapsUncommittedPrior(_ range: Range<Int>) -> Bool {
        for prior in ingestedIntervals where !prior.committed {
            let overlap = min(range.upperBound, prior.range.upperBound) - max(range.lowerBound, prior.range.lowerBound)
            guard overlap > 0 else { continue }
            let shorterLength = min(range.upperBound - range.lowerBound, prior.range.upperBound - prior.range.lowerBound)
            if shorterLength > 0, Double(overlap) / Double(shorterLength) >= 0.5 {
                return true
            }
        }
        return false
    }

    private func resetStitchingState() {
        stitchTail.removeAll()
        cumulativeCompactChars = 0
        ingestedIntervals.removeAll()
    }

    private func advanceStitchingState(appending scalars: [UInt16]) {
        cumulativeCompactChars += scalars.count
        let combined = stitchTail + scalars
        stitchTail = combined.count > stitchCarryoverCompactChars
            ? Array(combined.suffix(stitchCarryoverCompactChars))
            : combined
        let futureWindowBase = cumulativeCompactChars - stitchTail.count
        ingestedIntervals.removeAll { $0.range.upperBound <= futureWindowBase }
    }

    private func decodePath(scalars: [UInt16]) -> [DecodedInterval] {
        var candidates = extractor.extract(compactTranscript: scalars)
        candidates = SuffixVerifier.filter(
            candidates: candidates,
            transcript: scalars,
            relations: prefixRelations
        )
        return FreeformDecoder.decode(candidates: candidates)
    }

    /// A legitimate super-phrase may contain a library prefix only at the
    /// start of each occurrence (optionally after a one-character conjunction).
    /// Substantial overlap anywhere else means repetition mining has wrapped or
    /// shifted through a repeated library unit and stolen text across a boundary.
    private func patternRespectsDecodedIntervals(
        _ pattern: DiscoveredPattern,
        path: [DecodedInterval],
        segmentStartInBuffer: Int,
        segmentLength: Int
    ) -> Bool {
        for occurrence in pattern.occurrences {
            let occurrenceStart = occurrence.lowerBound - segmentStartInBuffer
            let occurrenceEnd = occurrence.upperBound - segmentStartInBuffer
            // Partial occurrences clipped by this segment cannot establish
            // boundary alignment; earlier/later complete occurrences can.
            guard occurrenceStart >= 0, occurrenceEnd <= segmentLength else { continue }
            let occurrenceRange = occurrenceStart..<occurrenceEnd
            for interval in path {
                let intervalRange = interval.start..<interval.end
                let overlap = min(occurrenceRange.upperBound, intervalRange.upperBound)
                    - max(occurrenceRange.lowerBound, intervalRange.lowerBound)
                guard overlap > 0 else { continue }
                guard pattern.compact != interval.form,
                      pattern.compact.hasPrefix(interval.form) else { return false }
                let relativeStart = interval.start - occurrenceRange.lowerBound
                guard relativeStart >= 0, relativeStart <= 1 else { return false }
            }
        }
        return true
    }

    private func filterSubsumedIntervals(
        _ path: [DecodedInterval],
        pattern: DiscoveredPattern,
        segmentStartInBuffer: Int,
        segmentLength: Int
    ) -> [DecodedInterval] {
        let localOccurrences = pattern.occurrences.compactMap { range -> Range<Int>? in
            let start = range.lowerBound - segmentStartInBuffer
            let end = range.upperBound - segmentStartInBuffer
            let lower = max(0, start)
            let upper = min(segmentLength, end)
            guard upper > lower else { return nil }
            return lower..<upper
        }
        return path.filter { interval in
            let intervalRange = interval.start..<interval.end
            let overlaps = localOccurrences.contains { occurrence in
                min(occurrence.upperBound, intervalRange.upperBound) > max(occurrence.lowerBound, intervalRange.lowerBound)
            }
            let properPrefix = pattern.compact != interval.form && pattern.compact.hasPrefix(interval.form)
            return !overlaps && !properPrefix
        }
    }

    private func recordConsensusEvidence(
        finalDecode: FinalDecode,
        committedPath: [DecodedInterval],
        normalizedText norm: String,
        compactLength: Int
    ) -> [String: String] {
        var refined: [String: String] = [:]
        var touched = Set<String>()
        let words = wordSpans(normalizedText: norm)
        var fullyWithinByKey: [String: Bool] = [:]
        for (index, interval) in finalDecode.ingestPath.enumerated() where index < finalDecode.fullyWithinSegment.count {
            fullyWithinByKey["\(interval.start):\(interval.end):\(interval.dhikrId)"] = finalDecode.fullyWithinSegment[index]
        }

        for (index, interval) in committedPath.enumerated() {
            guard discoveredAdhkar[interval.dhikrId] != nil,
                  fullyWithinByKey["\(interval.start):\(interval.end):\(interval.dhikrId)"] == true else { continue }
            let matched = spacedText(compactRange: interval.start..<interval.end, wordSpans: words)
            guard !matched.isEmpty else { continue }
            let nextStart = committedPath.dropFirst(index + 1).first?.start ?? compactLength
            let gapEnd = max(interval.end, min(compactLength, nextStart))
            let gap = gapEnd > interval.end ? strictlyContainedText(compactRange: interval.end..<gapEnd, wordSpans: words) : ""
            consensus.recordOccurrence(
                id: interval.dhikrId,
                matchedText: matched,
                trailingGap: gap.isEmpty ? nil : gap
            )
            touched.insert(interval.dhikrId)
        }

        var needlesDirty = false
        for id in touched {
            guard let proposal = consensus.proposedRefinement(
                for: id,
                knownLibraryCompactForms: baseAdhkar.flatMap(\.compactForms),
                config: minerConfig
            ) else { continue }
            replaceDiscoveredArabic(id: id, arabic: proposal)
            refined[id] = proposal
            needlesDirty = true
        }
        if needlesDirty { rebuildNeedles() }
        return refined
    }

    private func replaceDiscoveredArabic(id: String, arabic: String) {
        guard let existing = discoveredAdhkar[id] else { return }
        discoveredAdhkar[id] = Dhikr(
            id: existing.id,
            arabic: arabic,
            transliteration: existing.transliteration,
            defaultTarget: existing.defaultTarget,
            variants: existing.variants,
            origin: existing.origin
        )
    }

    private func wordSpans(normalizedText norm: String) -> [(word: String, range: Range<Int>)] {
        let words = norm.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var result: [(word: String, range: Range<Int>)] = []
        result.reserveCapacity(words.count)
        var offset = 0
        for word in words {
            let length = Array(word.utf16).count
            guard length > 0 else { continue }
            result.append((word, offset..<(offset + length)))
            offset += length
        }
        return result
    }

    private func spacedText(compactRange: Range<Int>, wordSpans: [(word: String, range: Range<Int>)]) -> String {
        wordSpans.filter { $0.range.lowerBound < compactRange.upperBound && $0.range.upperBound > compactRange.lowerBound }
            .map(\.word)
            .joined(separator: " ")
    }

    /// Gap evidence must be strictly between matches. Outward snapping is right
    /// for display labels but ambiguous for consensus: one uncovered character
    /// inside glued واستغفر would otherwise turn the next repetition's opening
    /// into a supposed dropped tail.
    private func strictlyContainedText(compactRange: Range<Int>, wordSpans: [(word: String, range: Range<Int>)]) -> String {
        wordSpans.filter { $0.range.lowerBound >= compactRange.lowerBound && $0.range.upperBound <= compactRange.upperBound }
            .map(\.word)
            .joined(separator: " ")
    }

    private func updateRollingBuffer(
        normalizedText norm: String,
        compactLength: Int,
        coverageRanges: [Range<Int>],
        at time: TimeInterval
    ) {
        let coveredChars = coverageRanges.reduce(0) { $0 + max(0, $1.upperBound - $1.lowerBound) }
        let coverage = compactLength > 0 ? Double(coveredChars) / Double(compactLength) : 0
        if coverage < 0.60 || engine.activeBlockId == nil {
            buffer.append(normalizedText: norm, at: time)
            return
        }

        let uncovered = uncoveredNormalizedSpans(
            normalizedText: norm,
            compactLength: compactLength,
            coverageRanges: coverageRanges,
            minimumLength: 7
        )
        if uncovered.isEmpty {
            buffer.reset()
        } else {
            for span in uncovered {
                buffer.append(normalizedText: span, at: time)
            }
        }
    }

    private func uncoveredNormalizedSpans(
        normalizedText norm: String,
        compactLength: Int,
        coverageRanges: [Range<Int>],
        minimumLength: Int
    ) -> [String] {
        guard compactLength > 0, !norm.isEmpty else { return [] }
        var covered = [Bool](repeating: false, count: compactLength)
        for range in coverageRanges {
            let lower = max(0, min(compactLength, range.lowerBound))
            let upper = max(0, min(compactLength, range.upperBound))
            guard upper > lower else { continue }
            for index in lower..<upper { covered[index] = true }
        }

        var compactGaps: [Range<Int>] = []
        var gapStart: Int?
        for index in 0...compactLength {
            if index < compactLength, !covered[index] {
                if gapStart == nil { gapStart = index }
            } else if let start = gapStart {
                if index - start >= minimumLength { compactGaps.append(start..<index) }
                gapStart = nil
            }
        }
        guard !compactGaps.isEmpty else { return [] }

        let words = norm.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var wordSpans: [(word: String, range: Range<Int>)] = []
        wordSpans.reserveCapacity(words.count)
        var offset = 0
        for word in words {
            let length = Array(word.utf16).count
            guard length > 0 else { continue }
            let range = offset..<(offset + length)
            wordSpans.append((word, range))
            offset += length
        }

        return compactGaps.map { gap in
            wordSpans.filter { $0.range.lowerBound < gap.upperBound && $0.range.upperBound > gap.lowerBound }
                .map(\.word)
                .joined(separator: " ")
        }.filter { !$0.isEmpty }
    }

    private func knownMiningCompactForms() -> [String] {
        allAdhkar().flatMap(\.compactForms) + discoveryBirthCompacts.values.flatMap { $0 }
    }

    private func mergeBirthAliases(from sourceId: String, into targetId: String, extraCompact: String?) {
        var aliases = discoveryBirthCompacts[targetId] ?? []
        for compact in (discoveryBirthCompacts[sourceId] ?? []) + (extraCompact.map { [$0] } ?? []) where !compact.isEmpty && !aliases.contains(compact) {
            aliases.append(compact)
        }
        if !aliases.isEmpty { discoveryBirthCompacts[targetId] = aliases }
        discoveryBirthCompacts.removeValue(forKey: sourceId)
    }

    private func recordCommittedMatches(_ path: [DecodedInterval], normalizedText norm: String, compactLength: Int, at time: TimeInterval) {
        guard !path.isEmpty else { return }
        let words = wordSpans(normalizedText: norm)
        for interval in path {
            // Cold-start pending evidence is not yet a committed count. Once a
            // block exists, all same-segment matches for that needle are
            // represented either directly, retroactively, or through prefix
            // absorption, so they must not be counted again by a later birth.
            guard engine.blocks.contains(where: { $0.dhikrId == interval.dhikrId }) else { continue }
            let text = spacedText(compactRange: interval.start..<interval.end, wordSpans: words)
            let compact = ArabicNormalize.compact(text)
            guard !compact.isEmpty else { continue }
            committedMatches.append(CommittedMatch(time: time, compact: compact))
        }
        committedMatches = committedMatches.filter { time - $0.time <= 60 }
        if committedMatches.count > 300 {
            committedMatches.removeFirst(committedMatches.count - 300)
        }
    }

    /// Count only mined occurrences that are not already represented by decoded
    /// committed matches inside the rolling evidence window. A super-phrase may
    /// contain an existing shorter needle; without this provenance subtraction
    /// the same audio is counted once as the short needle and again at birth or
    /// auto-merge of the longer unit.
    private func uncommittedOccurrenceCount(_ pattern: DiscoveredPattern) -> Int {
        var occurrenceEvidence: [(time: TimeInterval, compact: String)] = []
        occurrenceEvidence.reserveCapacity(pattern.occurrences.count)
        for range in pattern.occurrences {
            guard let time = buffer.time(at: range.lowerBound) else { continue }
            occurrenceEvidence.append((time, ArabicNormalize.compact(buffer.displayText(compactRange: range))))
        }
        let represented = committedMatches.filter { match in
            occurrenceEvidence.contains { occurrence in
                guard abs(occurrence.time - match.time) < 0.01 else { return false }
                if occurrence.compact.contains(match.compact) { return true }
                let matchScalars = Array(match.compact.utf16)
                let occurrenceScalars = Array(occurrence.compact.utf16)
                let budget = DhikrMatcher.maxDistance(
                    forTargetLength: matchScalars.count,
                    baseSimilarity: minerConfig.discoveryBaseSimilarity
                )
                return RepetitionMiner.substringEditDistance(matchScalars, in: occurrenceScalars) <= budget
            }
        }.count
        return max(0, pattern.occurrences.count - represented)
    }

    private func allAdhkar() -> [Dhikr] {
        baseAdhkar + discoveredAdhkar.values.sorted { $0.id < $1.id }
    }

    private func rebuildNeedles() {
        let adhkar = allAdhkar()
        extractor = CandidateExtractor(adhkar: adhkar)
        prefixRelations = SuffixVerifier.relations(adhkar: adhkar)
        engine.updatePrefixRelations(adhkar: adhkar)
    }
}
