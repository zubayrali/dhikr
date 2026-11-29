import Foundation

/// Coordinates closed-set free-form detection, open-set repetition mining, and
/// committed session state behind one pure-Swift seam. Final transcripts are the
/// only committed input; partials are read-only volatile estimates.
/// Verification verdict for one text-proposed dhikr interpretation within a segment.
///
/// - accept: the interpretation may commit normally.
/// - reject: the interpretation explains the audio worse than nothing; its intervals
///   return to unexplained residual so the miner can assemble the true longer unit.
/// - substitute: the proposed interpretation is wrong, but acoustic evidence shows the
///   same audio spans ARE repetitions of another library dhikr (theft correction:
///   the blurred propose stage offered the wrong form, not the wrong positions).
public enum AcousticVerdict: Equatable, Sendable {
    case accept
    case reject
    case substitute(dhikrId: String)
}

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
    private let repetitionRequiredDhikrIds: Set<String>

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
        self.repetitionRequiredDhikrIds = Set(libraryAdhkar.filter(\.requiresRepetition).map(\.id))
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
        ingestFinalImpl(
            text: text,
            at: time,
            continuesPreviousSegment: continuesPreviousSegment,
            continuesIntoNextSegment: continuesIntoNextSegment,
            precomputed: nil
        )
    }

    /// Verify-before-commit variant: the text decode is computed first and handed
    /// to the verifier as a pure proposal. The verifier returns the ids of dhikr
    /// interpretations acoustic evidence rejects; those intervals are removed
    /// before anything commits, so their text becomes unexplained residual the
    /// miner can assemble into longer true units instead of theft-consumed tails.
    /// Verdicts are per-dhikr per-segment — one rejection never affects unrelated
    /// dhikr in the same segment.
    public func ingestFinalVerified(
        text: String,
        at time: TimeInterval,
        continuesPreviousSegment: Bool = false,
        continuesIntoNextSegment: Bool = false,
        verifier: ([DecodedInterval]) async -> Set<String>
    ) async -> IngestResult {
        return await ingestFinalVerifiedFull(
            text: text,
            at: time,
            continuesPreviousSegment: continuesPreviousSegment,
            continuesIntoNextSegment: continuesIntoNextSegment,
            verdicts: { intervals in
                let rejected = await verifier(intervals)
                return Dictionary(uniqueKeysWithValues: rejected.map { ($0, AcousticVerdict.reject) })
            }
        )
    }

    /// Full-verdict variant: the verifier returns per-dhikr verdicts — accept,
    /// reject, or substitute with another library dhikr. Substituted intervals keep
    /// their positions (the propose stage located the repetitions correctly even
    /// when it misnamed them) but commit as the substitute dhikr.
    public func ingestFinalVerifiedFull(
        text: String,
        at time: TimeInterval,
        continuesPreviousSegment: Bool = false,
        continuesIntoNextSegment: Bool = false,
        verdicts: ([DecodedInterval]) async -> [String: AcousticVerdict]
    ) async -> IngestResult {
        if !continuesPreviousSegment { resetStitchingState() }
        let scalars = Array(ArabicNormalize.compact(text).utf16)
        let proposed = applyingFrontierDeferral(
            decodeFinal(scalars: scalars),
            scalars: scalars,
            continuesIntoNextSegment: continuesIntoNextSegment
        )
        let verdictMap = await verdicts(proposed.ingestPath)
        return ingestFinalImpl(
            text: text,
            at: time,
            continuesPreviousSegment: continuesPreviousSegment,
            continuesIntoNextSegment: continuesIntoNextSegment,
            precomputed: (proposed, verdictMap),
            alreadyReset: true
        )
    }

    /// Surgical A-vs-B acoustic-assisted ingestion (Option 2).
    ///
    /// Keeps text decoding and open-set mining as primary; invokes the acoustic
    /// tie-breaker only at three narrow conflict points (bare-vs-extension
    /// absorption, low-coverage prefix-to-extension recovery, and pre-birth
    /// discovery/super-phrase competition). Never rejects against a blank-only
    /// silence null, so clean known adhkar cannot be falsely dropped.
    public func ingestFinalAssisted(
        isolation: isolated (any Actor)? = #isolation,
        text: String,
        at time: TimeInterval,
        continuesPreviousSegment: Bool = false,
        continuesIntoNextSegment: Bool = false,
        tieBreaker: AcousticTieBreaker
    ) async -> IngestResult {
        if !continuesPreviousSegment { resetStitchingState() }
        let norm = ArabicNormalize.normalize(text)
        let compact = ArabicNormalize.compact(text)
        let scalars = Array(compact.utf16)
        var finalDecode = applyingFrontierDeferral(
            decodeFinal(scalars: scalars),
            scalars: scalars,
            continuesIntoNextSegment: continuesIntoNextSegment
        )

        let initialCoveredChars = finalDecode.coverageRanges.reduce(0) { $0 + max(0, $1.upperBound - $1.lowerBound) }
        let initialCoverage = scalars.count > 0 ? Double(initialCoveredChars) / Double(scalars.count) : 0

        if initialCoverage < 0.75, !finalDecode.ingestPath.isEmpty {
            let recoveryVerdicts = await resolvePrefixRecovery(
                isolation: isolation,
                path: finalDecode.ingestPath,
                tieBreaker: tieBreaker
            )
            if !recoveryVerdicts.isEmpty {
                finalDecode = applyingVerdicts(finalDecode, verdicts: recoveryVerdicts)
            }
        }

        let bypassAbsorption = await resolveAbsorptionBypass(
            isolation: isolation,
            path: finalDecode.ingestPath,
            tieBreaker: tieBreaker
        )

        let path = finalDecode.ingestPath
        let coveredChars = finalDecode.coverageRanges.reduce(0) { $0 + max(0, $1.upperBound - $1.lowerBound) }
        let coverage = scalars.count > 0 ? Double(coveredChars) / Double(scalars.count) : 0

        var refinedDiscoveries: [String: String] = [:]
        var pattern: DiscoveredPattern?
        var committedPath = path
        var appendedForPrecommitMining = false
        var segmentStartInBuffer = 0

        if openSetEnabled && (coverage < 0.60 || (engine.activeBlockId == nil && coverage < 0.95)) {
            var speculativeBuffer = buffer
            speculativeBuffer.append(normalizedText: norm, at: time, speechOnset: !continuesPreviousSegment, continuesPreviousSegment: continuesPreviousSegment)
            segmentStartInBuffer = max(0, speculativeBuffer.compactCount - scalars.count)
            pattern = RepetitionMiner.mine(
                buffer: speculativeBuffer,
                knownCompactForms: knownMiningCompactForms(),
                config: minerConfig
            )
            var rejectedCrossBoundaryTheft = false
            var subsumedIds: Set<String> = []
            if let mined = pattern {
                switch classifyPatternOverlap(
                    mined,
                    path: path,
                    segmentStartInBuffer: segmentStartInBuffer,
                    segmentLength: scalars.count
                ) {
                case .clean:
                    break
                case .fuzzySuperPhrase(let overlappedIds):
                    let won = await competeSuperPhraseAgainstOverlapped(
                        isolation: isolation,
                        pattern: mined,
                        overlappedDhikrIds: overlappedIds,
                        tieBreaker: tieBreaker
                    )
                    if won {
                        subsumedIds = overlappedIds
                    } else {
                        pattern = nil
                        rejectedCrossBoundaryTheft = true
                    }
                case .crossBoundary:
                    pattern = nil
                    rejectedCrossBoundaryTheft = true
                }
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
                    segmentLength: scalars.count,
                    subsumedDhikrIds: subsumedIds
                )
            }
        }

        let segmentGlobalStart = cumulativeCompactChars
        if finalDecode.clearsSubsumedPending {
            FreeformTrace.log("pipeline.assisted clearsSubsumedPending → engine.clearPending()")
            engine.clearPending()
        }
        FreeformTrace.log("pipeline.assisted t=\(String(format: "%.2f", time)) cont=\(continuesPreviousSegment) committedPath=\(committedPath.map { "\($0.dhikrId)[\($0.start)-\($0.end)]" })")
        let committedFlags = engine.ingestFinal(
            intervals: committedPath,
            at: time,
            continuesPreviousSegment: continuesPreviousSegment,
            segmentCompactLength: scalars.count,
            bypassAbsorption: bypassAbsorption
        )
        FreeformTrace.log("pipeline.assisted committedFlags=\(committedFlags)")
        recordIngestedIntervals(finalDecode: finalDecode, committedPath: committedPath, committedFlags: committedFlags)
        recordCommittedMatches(committedPath, normalizedText: norm, compactLength: scalars.count, at: time)
        advanceStitchingState(appending: scalars)
        guard openSetEnabled else {
            return IngestResult(decodedPath: committedPath, newlyDiscovered: nil, hadActivity: !committedPath.isEmpty)
        }

        if !appendedForPrecommitMining {
            updateRollingBuffer(normalizedText: norm, compactLength: scalars.count, coverageRanges: finalDecode.coverageRanges, at: time, speechOnset: !continuesPreviousSegment, continuesPreviousSegment: continuesPreviousSegment)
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

        if let existingResult = handleRecurringOrMergedDiscovery(
            pattern: pattern,
            committedPath: committedPath,
            refinedDiscoveries: &refinedDiscoveries
        ) {
            return existingResult
        }

        if let attributedId = await resolvePreBirthAttribution(
            isolation: isolation,
            pattern: pattern,
            tieBreaker: tieBreaker
        ) {
            engine.clearPending()
            let additionalCount = uncommittedOccurrenceCount(pattern)
            if additionalCount > 0 {
                engine.addDiscoveredReps(dhikrId: attributedId, count: additionalCount)
            }
            buffer.drainPrefix(upToCompactOffset: pattern.consumedUpTo)
            return IngestResult(
                decodedPath: committedPath,
                newlyDiscovered: nil,
                hadActivity: true,
                refinedDiscoveries: refinedDiscoveries,
                mergedInto: attributedId
            )
        }

        return birthEphemeralDiscovery(
            pattern: pattern,
            committedPath: committedPath,
            refinedDiscoveries: refinedDiscoveries,
            appendedForPrecommitMining: appendedForPrecommitMining,
            segmentStartInBuffer: segmentStartInBuffer,
            segmentGlobalStart: segmentGlobalStart,
            segmentLength: scalars.count
        )
    }

    private func ingestFinalImpl(
        text: String,
        at time: TimeInterval,
        continuesPreviousSegment: Bool,
        continuesIntoNextSegment: Bool,
        precomputed: (decode: FinalDecode, rejected: [String: AcousticVerdict])?,
        alreadyReset: Bool = false
    ) -> IngestResult {
        if !continuesPreviousSegment && !alreadyReset { resetStitchingState() }
        let norm = ArabicNormalize.normalize(text)
        let compact = ArabicNormalize.compact(text)
        let scalars = Array(compact.utf16)
        var finalDecode = precomputed?.decode ?? applyingFrontierDeferral(
            decodeFinal(scalars: scalars),
            scalars: scalars,
            continuesIntoNextSegment: continuesIntoNextSegment
        )
        if let verdicts = precomputed?.rejected, !verdicts.isEmpty {
            finalDecode = applyingVerdicts(finalDecode, verdicts: verdicts)
        }
        let path = finalDecode.ingestPath
        let coveredChars = finalDecode.coverageRanges.reduce(0) { $0 + max(0, $1.upperBound - $1.lowerBound) }
        let coverage = scalars.count > 0 ? Double(coveredChars) / Double(scalars.count) : 0

        var refinedDiscoveries: [String: String] = [:]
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
            speculativeBuffer.append(normalizedText: norm, at: time, speechOnset: !continuesPreviousSegment, continuesPreviousSegment: continuesPreviousSegment)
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
            updateRollingBuffer(normalizedText: norm, compactLength: scalars.count, coverageRanges: finalDecode.coverageRanges, at: time, speechOnset: !continuesPreviousSegment, continuesPreviousSegment: continuesPreviousSegment)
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

        if let existingResult = handleRecurringOrMergedDiscovery(
            pattern: pattern,
            committedPath: committedPath,
            refinedDiscoveries: &refinedDiscoveries
        ) {
            return existingResult
        }

        return birthEphemeralDiscovery(
            pattern: pattern,
            committedPath: committedPath,
            refinedDiscoveries: refinedDiscoveries,
            appendedForPrecommitMining: appendedForPrecommitMining,
            segmentStartInBuffer: segmentStartInBuffer,
            segmentGlobalStart: segmentGlobalStart,
            segmentLength: scalars.count
        )
    }

    private func handleRecurringOrMergedDiscovery(
        pattern: DiscoveredPattern,
        committedPath: [DecodedInterval],
        refinedDiscoveries: inout [String: String]
    ) -> IngestResult? {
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
            return IngestResult(
                decodedPath: committedPath,
                newlyDiscovered: nil,
                hadActivity: true,
                refinedDiscoveries: refinedDiscoveries,
                mergedInto: target.id
            )
        }
        return nil
    }

    private func birthEphemeralDiscovery(
        pattern: DiscoveredPattern,
        committedPath: [DecodedInterval],
        refinedDiscoveries: [String: String],
        appendedForPrecommitMining: Bool,
        segmentStartInBuffer: Int,
        segmentGlobalStart: Int,
        segmentLength: Int
    ) -> IngestResult {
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
            segmentStartInBuffer: appendedForPrecommitMining ? segmentStartInBuffer : max(0, buffer.compactCount - segmentLength),
            segmentGlobalStart: segmentGlobalStart,
            segmentLength: segmentLength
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
            origin: existing.origin,
            requiresRepetition: existing.requiresRepetition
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

    /// Removes intervals of acoustically rejected dhikr interpretations from a
    /// final decode. Coverage ranges overlapping rejected intervals drop out too,
    /// so the coverage fraction treats the text as unexplained — that is what
    /// routes it into the miner's residual rather than consuming it as library
    /// evidence. Index-parallel arrays stay aligned with the surviving path.
    private func applyingVerdicts(_ decode: FinalDecode, verdicts: [String: AcousticVerdict]) -> FinalDecode {
        var result = decode
        var rejectedLocalRanges: [Range<Int>] = []
        var newPath: [DecodedInterval] = []
        var keptWithin: [Bool] = []
        var keptGlobal: [Range<Int>] = []
        for (index, interval) in decode.ingestPath.enumerated() {
            let verdict = verdicts[interval.dhikrId] ?? .accept
            switch verdict {
            case .accept:
                newPath.append(interval)
                if index < decode.fullyWithinSegment.count { keptWithin.append(decode.fullyWithinSegment[index]) }
                if index < decode.globalRanges.count { keptGlobal.append(decode.globalRanges[index]) }
            case .reject:
                rejectedLocalRanges.append(interval.start..<interval.end)
            case .substitute(let substituteId):
                // Positions are the propose stage's genuine evidence: the repetitions
                // are there even though the blurred text misnamed them. The substitute
                // commits at the same span; residual coverage still treats the text as
                // explained so it cannot double-count into the miner.
                newPath.append(DecodedInterval(
                    start: interval.start,
                    end: interval.end,
                    dhikrId: substituteId,
                    form: interval.form,
                    dist: interval.dist,
                    sim: interval.sim
                ))
                if index < decode.fullyWithinSegment.count { keptWithin.append(decode.fullyWithinSegment[index]) }
                if index < decode.globalRanges.count { keptGlobal.append(decode.globalRanges[index]) }
            }
        }
        result.ingestPath = newPath
        result.fullyWithinSegment = keptWithin
        result.globalRanges = keptGlobal
        result.coverageRanges = decode.coverageRanges.filter { range in
            !rejectedLocalRanges.contains { rejected in
                min(range.upperBound, rejected.upperBound) - max(range.lowerBound, rejected.lowerBound) > 0
            }
        }
        return result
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
            guard !deferred else {
                FreeformTrace.log("pipeline.frontierDeferral DROPPED \(interval.dhikrId)[\(interval.start)-\(interval.end)] global\(globalRange)")
                continue
            }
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
            let alreadyIngested = isAlreadyIngested(globalRange, dhikrId: interval.dhikrId)
            if alreadyIngested {
                // Dedupe means this occurrence adds no new evidence. What happens
                // to pending state depends on WHY it deduped:
                // - overlap with still-uncommitted evidence: the re-decode IS the
                //   pending occurrence itself. Pending must survive untouched or
                //   the repetition evaporates before it can chain.
                // - overlap with COMMITTED evidence: that audio region already
                //   counted. Uncommitted pieces positionally inside it (e.g. the
                //   atomic fragments of one straddling compound rep) are accounted
                //   residue — if they are left pending, the engine's prefix-fold
                //   later counts the same occurrence a second time.
                if overlapsCommittedPrior(globalRange) && overlapsUncommittedPrior(globalRange) {
                    clearsSubsumedPending = true
                }
                FreeformTrace.log("pipeline.decodeFinal deduped \(interval.dhikrId) global[\(globalStart)-\(globalEnd)] committedOverlap=\(overlapsCommittedPrior(globalRange)) uncommittedOverlap=\(overlapsUncommittedPrior(globalRange))")
                continue
            }
            let subsumes = subsumesUncommittedPrior(globalRange, dhikrId: interval.dhikrId)
            if subsumes {
                clearsSubsumedPending = true
            }
            FreeformTrace.log("pipeline.decodeFinal combined \(interval.dhikrId) global[\(globalStart)-\(globalEnd)] clip[\(clippedStart - currentStart)-\(clippedEnd - currentStart)] sim=\(String(format: "%.2f", interval.sim)) alreadyIngested=false subsumes=\(subsumes) ingested=\(ingestedIntervals.map { "\($0.dhikrId)[\($0.range.lowerBound)-\($0.range.upperBound)]\($0.committed ? "C" : "u")" })")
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
            // Committed spans dedupe across all dhikr: occurrence identity is
            // positional, so the atomic pieces of one straddling compound rep
            // also block its completing span from counting a second time.
            if prior.committed {
                return true
            }
            // Repetition-gated forms count occurrences, not decode events: a
            // span overlapping the same dhikr's earlier span IS the same
            // occurrence re-decoded across a forced cap, however much it
            // extends. Emitting it again would count one recitation twice.
            if prior.dhikrId == dhikrId && repetitionRequiredDhikrIds.contains(dhikrId) {
                return true
            }
        }
        return false
    }

    /// Positional overlap with any already-counted span, regardless of dhikr:
    /// occurrence identity is positional — the atomic pieces of one straddling
    /// compound repetition carry different dhikr ids than the completing span
    /// yet describe the same audio.
    private func overlapsCommittedPrior(_ range: Range<Int>) -> Bool {
        for prior in ingestedIntervals where prior.committed {
            let overlap = min(range.upperBound, prior.range.upperBound) - max(range.lowerBound, prior.range.lowerBound)
            guard overlap > 0 else { continue }
            let shorterLength = min(range.count, prior.range.count)
            if shorterLength > 0, Double(overlap) / Double(shorterLength) >= 0.5 {
                return true
            }
        }
        return false
    }

    private func overlapsUncommittedPrior(_ range: Range<Int>) -> Bool {
        for prior in ingestedIntervals where !prior.committed {
            let overlap = min(range.upperBound, prior.range.upperBound) - max(range.lowerBound, prior.range.lowerBound)
            guard overlap > 0 else { continue }
            let shorterLength = min(range.count, prior.range.count)
            if shorterLength > 0, Double(overlap) / Double(shorterLength) >= 0.5 {
                return true
            }
        }
        return false
    }

    private func subsumesUncommittedPrior(_ range: Range<Int>, dhikrId: String) -> Bool {
        guard repetitionRequiredDhikrIds.contains(dhikrId) else { return false }
        for prior in ingestedIntervals where !prior.committed {
            let overlap = min(range.upperBound, prior.range.upperBound) - max(range.lowerBound, prior.range.lowerBound)
            guard overlap > 0 else { continue }
            let shorterLength = min(range.count, prior.range.count)
            guard shorterLength > 0, Double(overlap) / Double(shorterLength) >= 0.5 else { continue }
            if range.upperBound >= prior.range.upperBound + 3 {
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

    private enum PatternOverlap {
        case clean
        case fuzzySuperPhrase(Set<String>)
        case crossBoundary
    }

    private func classifyPatternOverlap(
        _ pattern: DiscoveredPattern,
        path: [DecodedInterval],
        segmentStartInBuffer: Int,
        segmentLength: Int
    ) -> PatternOverlap {
        var fuzzyOverlappedIds: Set<String> = []
        var exactClean = true
        for occurrence in pattern.occurrences {
            let occurrenceStart = occurrence.lowerBound - segmentStartInBuffer
            let occurrenceEnd = occurrence.upperBound - segmentStartInBuffer
            guard occurrenceStart >= 0, occurrenceEnd <= segmentLength else { continue }
            let occurrenceRange = occurrenceStart..<occurrenceEnd
            var countByDhikrInOccurrence: [String: Int] = [:]
            for interval in path {
                let intervalRange = interval.start..<interval.end
                let overlap = min(occurrenceRange.upperBound, intervalRange.upperBound)
                    - max(occurrenceRange.lowerBound, intervalRange.lowerBound)
                guard overlap > 0 else { continue }
                let relativeStart = interval.start - occurrenceRange.lowerBound
                let isExactInitialPrefix = pattern.compact != interval.form
                    && pattern.compact.hasPrefix(interval.form)
                    && relativeStart >= 0 && relativeStart <= 1
                if isExactInitialPrefix { continue }
                exactClean = false
                // A super-phrase competing acoustically against an overlapped
                // library phrase must be materially longer and not repeat the
                // same library phrase twice inside one occurrence (harmonic).
                // Grazing seam overlap from a cyclic rotation does not count as
                // a second copy of the library phrase.
                let substantial = overlap * 2 >= max(1, intervalRange.count)
                if substantial {
                    countByDhikrInOccurrence[interval.dhikrId, default: 0] += 1
                }
                guard pattern.compact.count >= interval.form.count + 5,
                      countByDhikrInOccurrence[interval.dhikrId, default: 0] <= 1 else {
                    return .crossBoundary
                }
                fuzzyOverlappedIds.insert(interval.dhikrId)
            }
        }
        if exactClean { return .clean }
        return fuzzyOverlappedIds.isEmpty ? .crossBoundary : .fuzzySuperPhrase(fuzzyOverlappedIds)
    }

    private func resolvePrefixRecovery(
        isolation: isolated (any Actor)? = #isolation,
        path: [DecodedInterval],
        tieBreaker: AcousticTieBreaker
    ) async -> [String: AcousticVerdict] {
        let presentIds = Set(path.map(\.dhikrId))
        let distinctLibraryIds = Array(presentIds.filter { discoveredAdhkar[$0] == nil }).sorted()
        var verdicts: [String: AcousticVerdict] = [:]
        for prefixId in distinctLibraryIds {
            guard let prefixSurface = displayArabic(for: prefixId), !prefixSurface.isEmpty else { continue }
            let extensions = baseAdhkar.filter { candidate in
                candidate.id != prefixId
                    && !presentIds.contains(candidate.id)
                    && engine.atomicPrefixIds(for: candidate.id).contains(prefixId)
            }
            guard !extensions.isEmpty else { continue }
            let shortlist = Array(extensions.sorted { $0.arabic.count > $1.arabic.count }.prefix(4))
            let phrases = [prefixSurface] + shortlist.map(\.arabic)
            guard let scores = await tieBreaker.scoreCoverageMatched(phrases),
                  scores.count == phrases.count,
                  scores[0].isFinite else { continue }
            let prefixScore = scores[0]
            var ranked: [(id: String, score: Double)] = []
            for (index, candidate) in shortlist.enumerated() {
                let score = scores[index + 1]
                if score.isFinite { ranked.append((candidate.id, score)) }
            }
            ranked.sort { $0.score > $1.score }
            guard let best = ranked.first else { continue }
            let runnerUp = ranked.dropFirst().first?.score ?? -.infinity
            let margin = best.score - prefixScore
            if margin >= 6.0 && best.score - runnerUp >= 3.0 {
                verdicts[prefixId] = .substitute(dhikrId: best.id)
                tieBreaker.onDecision?(AcousticTieBreaker.Decision(
                    kind: .prefixRecovery,
                    winner: best.id,
                    loser: prefixId,
                    margin: margin
                ))
            }
        }
        return verdicts
    }

    private func resolveAbsorptionBypass(
        isolation: isolated (any Actor)? = #isolation,
        path: [DecodedInterval],
        tieBreaker: AcousticTieBreaker
    ) async -> Set<String> {
        guard let active = engine.activeBlock else { return [] }
        let barePrefixes = engine.atomicPrefixIds(for: active.dhikrId)
        guard !barePrefixes.isEmpty,
              !path.contains(where: { $0.dhikrId == active.dhikrId }),
              let extSurface = displayArabic(for: active.dhikrId),
              !extSurface.isEmpty else { return [] }

        let matchingBareIds = Array(Set(path.map(\.dhikrId).filter { barePrefixes.contains($0) })).sorted()
        var bypassed: Set<String> = []
        for bareId in matchingBareIds {
            guard let bareSurface = displayArabic(for: bareId), !bareSurface.isEmpty else { continue }
            guard let scores = await tieBreaker.scoreCoverageMatched([bareSurface, extSurface]),
                  scores.count == 2,
                  scores[0].isFinite, scores[1].isFinite else { continue }
            let margin = scores[0] - scores[1]
            if margin >= 4.0 {
                bypassed.insert(bareId)
                tieBreaker.onDecision?(AcousticTieBreaker.Decision(
                    kind: .absorptionBypass,
                    winner: bareId,
                    loser: active.dhikrId,
                    margin: margin
                ))
            }
        }
        return bypassed
    }

    private func competeSuperPhraseAgainstOverlapped(
        isolation: isolated (any Actor)? = #isolation,
        pattern: DiscoveredPattern,
        overlappedDhikrIds: Set<String>,
        tieBreaker: AcousticTieBreaker
    ) async -> Bool {
        let sortedIds = overlappedDhikrIds.sorted()
        let surfaces = sortedIds.compactMap { id -> (id: String, surface: String)? in
            guard let surface = displayArabic(for: id), !surface.isEmpty else { return nil }
            return (id, surface)
        }
        guard !surfaces.isEmpty else { return false }
        let phrases = [pattern.arabic] + surfaces.map(\.surface)
        guard let scores = await tieBreaker.scoreCoverageMatched(phrases),
              scores.count == phrases.count,
              scores[0].isFinite else { return false }
        let patternScore = scores[0]
        var bestLoserId = surfaces[0].id
        var bestOverlappedScore = -Double.infinity
        for (index, item) in surfaces.enumerated() {
            let score = scores[index + 1]
            if score > bestOverlappedScore {
                bestOverlappedScore = score
                bestLoserId = item.id
            }
        }
        guard bestOverlappedScore.isFinite else { return false }
        let margin = patternScore - bestOverlappedScore
        if margin >= 5.0 {
            tieBreaker.onDecision?(AcousticTieBreaker.Decision(
                kind: .superPhraseWin,
                winner: pattern.id,
                loser: bestLoserId,
                margin: margin
            ))
            return true
        }
        return false
    }

    private func confusableLibraryCandidates(for pattern: DiscoveredPattern) -> [(dhikr: Dhikr, compactLength: Int)] {
        let patternScalars = Array(pattern.compact.utf16)
        guard !patternScalars.isEmpty else { return [] }
        let activeLibraryId = engine.activeBlock.flatMap { block in
            baseAdhkar.contains(where: { $0.id == block.dhikrId }) ? block.dhikrId : nil
        }

        var scored: [(dhikr: Dhikr, compactLength: Int, sim: Double)] = []
        for dhikr in baseAdhkar {
            var bestSim = 0.0
            var bestLen = 0
            for form in dhikr.compactForms where !form.isEmpty {
                let formScalars = Array(form.utf16)
                let maxLen = max(patternScalars.count, formScalars.count)
                let minLen = min(patternScalars.count, formScalars.count)
                let fullSim = 1.0 - Double(RepetitionMiner.editDistance(patternScalars, formScalars)) / Double(maxLen)
                var candidateSim = fullSim
                let ratio = Double(minLen) / Double(maxLen)
                if ratio >= 0.65 {
                    let shorter = patternScalars.count <= formScalars.count ? patternScalars : formScalars
                    let longer = patternScalars.count <= formScalars.count ? formScalars : patternScalars
                    let rotDist = RepetitionMiner.substringEditDistance(shorter, in: longer + longer)
                    let rotSim = (1.0 - Double(rotDist) / Double(shorter.count)) * ratio
                    candidateSim = max(candidateSim, rotSim)
                }
                if candidateSim > bestSim {
                    bestSim = candidateSim
                    bestLen = formScalars.count
                }
            }
            if bestSim >= 0.40 || dhikr.id == activeLibraryId {
                scored.append((dhikr, bestLen, bestSim))
            }
        }
        scored.sort {
            if abs($0.sim - $1.sim) > 1e-9 { return $0.sim > $1.sim }
            return $0.dhikr.id < $1.dhikr.id
        }
        return scored.prefix(4).map { ($0.dhikr, $0.compactLength) }
    }

    private func resolvePreBirthAttribution(
        isolation: isolated (any Actor)? = #isolation,
        pattern: DiscoveredPattern,
        tieBreaker: AcousticTieBreaker
    ) async -> String? {
        let shortlist = confusableLibraryCandidates(for: pattern)
        guard !shortlist.isEmpty else { return nil }
        let phrases = [pattern.arabic] + shortlist.map(\.dhikr.arabic)
        guard let scores = await tieBreaker.scoreCoverageMatched(phrases),
              scores.count == phrases.count,
              scores[0].isFinite else { return nil }
        let patternScore = scores[0]
        var best: (dhikr: Dhikr, compactLength: Int, score: Double)?
        for (index, item) in shortlist.enumerated() {
            let score = scores[index + 1]
            guard score.isFinite else { continue }
            if best == nil || score > best!.score {
                best = (item.dhikr, item.compactLength, score)
            }
        }
        guard let winner = best else { return nil }
        let isShorterPrefix = winner.compactLength < Int(Double(pattern.compact.count) * 0.72)
        let requiredMargin = isShorterPrefix ? 6.0 : 3.0
        let margin = winner.score - patternScore
        guard margin >= requiredMargin else { return nil }
        tieBreaker.onDecision?(AcousticTieBreaker.Decision(
            kind: .discoveryAttributed,
            winner: winner.dhikr.id,
            loser: pattern.id,
            margin: margin
        ))
        return winner.dhikr.id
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
        if case .clean = classifyPatternOverlap(
            pattern,
            path: path,
            segmentStartInBuffer: segmentStartInBuffer,
            segmentLength: segmentLength
        ) {
            return true
        }
        return false
    }

    private func filterSubsumedIntervals(
        _ path: [DecodedInterval],
        pattern: DiscoveredPattern,
        segmentStartInBuffer: Int,
        segmentLength: Int,
        subsumedDhikrIds: Set<String> = []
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
            return !overlaps && !properPrefix && !subsumedDhikrIds.contains(interval.dhikrId)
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
            origin: existing.origin,
            requiresRepetition: existing.requiresRepetition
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
        at time: TimeInterval,
        speechOnset: Bool,
        continuesPreviousSegment: Bool
    ) {
        let coveredChars = coverageRanges.reduce(0) { $0 + max(0, $1.upperBound - $1.lowerBound) }
        let coverage = compactLength > 0 ? Double(coveredChars) / Double(compactLength) : 0
        if coverage < 0.60 || engine.activeBlockId == nil {
            buffer.append(normalizedText: norm, at: time, speechOnset: speechOnset, continuesPreviousSegment: continuesPreviousSegment)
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
