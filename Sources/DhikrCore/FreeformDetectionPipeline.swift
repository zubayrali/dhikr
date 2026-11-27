import Foundation

/// Coordinates closed-set free-form detection, open-set repetition mining, and
/// committed session state behind one pure-Swift seam. Final transcripts are the
/// only committed input; partials are read-only volatile estimates.
public final class FreeformDetectionPipeline {

    public struct IngestResult: Equatable, Sendable {
        public let decodedPath: [DecodedInterval]
        public let newlyDiscovered: DiscoveredPattern?
        public let hadActivity: Bool

        public init(decodedPath: [DecodedInterval], newlyDiscovered: DiscoveredPattern?, hadActivity: Bool) {
            self.decodedPath = decodedPath
            self.newlyDiscovered = newlyDiscovered
            self.hadActivity = hadActivity
        }
    }

    public let engine: FreeformSessionEngine
    public private(set) var discoveredAdhkar: [String: Dhikr]
    public var openSetEnabled: Bool

    private var baseAdhkar: [Dhikr]
    private var extractor: CandidateExtractor
    private var prefixRelations: [SuffixVerifier.PrefixRelation]
    private var buffer = RollingTranscriptBuffer()
    private let minerConfig: RepetitionMiner.Config
    private var stitchTail: [UInt16] = []
    private var cumulativeCompactChars = 0
    private var ingestedIntervals: [(dhikrId: String, range: Range<Int>)] = []
    private let stitchCarryoverCompactChars = 120

    private struct FinalDecode {
        var ingestPath: [DecodedInterval]
        var coverageRanges: [Range<Int>]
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
        self.openSetEnabled = openSetEnabled
        self.minerConfig = minerConfig
        self.engine = FreeformSessionEngine(adhkar: libraryAdhkar, restoring: blocks)
        self.extractor = CandidateExtractor(adhkar: libraryAdhkar)
        self.prefixRelations = SuffixVerifier.relations(adhkar: libraryAdhkar)
        rebuildNeedles()
    }

    public func ingestFinal(text: String, at time: TimeInterval, continuesPreviousSegment: Bool = false) -> IngestResult {
        if !continuesPreviousSegment { resetStitchingState() }
        let norm = ArabicNormalize.normalize(text)
        let compact = ArabicNormalize.compact(text)
        let scalars = Array(compact.utf16)
        let finalDecode = decodeFinal(scalars: scalars)
        let path = finalDecode.ingestPath
        advanceStitchingState(appending: scalars)

        engine.ingestFinal(intervals: path, at: time)
        guard openSetEnabled else {
            return IngestResult(decodedPath: path, newlyDiscovered: nil, hadActivity: !path.isEmpty)
        }

        updateRollingBuffer(normalizedText: norm, compactLength: scalars.count, coverageRanges: finalDecode.coverageRanges, at: time)
        let knownForms = allAdhkar().flatMap(\.compactForms)
        guard let pattern = RepetitionMiner.mine(
            buffer: buffer,
            knownCompactForms: knownForms,
            config: minerConfig
        ) else {
            return IngestResult(decodedPath: path, newlyDiscovered: nil, hadActivity: !path.isEmpty)
        }

        let ephemeral = Dhikr(
            id: pattern.id,
            arabic: pattern.arabic,
            transliteration: "",
            defaultTarget: 100,
            origin: .discovered
        )
        discoveredAdhkar[pattern.id] = ephemeral
        rebuildNeedles()
        engine.clearPending()
        engine.openDiscoveredBlock(dhikrId: pattern.id, initialCount: pattern.occurrences.count)
        buffer.drainPrefix(upToCompactOffset: pattern.consumedUpTo)
        return IngestResult(decodedPath: path, newlyDiscovered: pattern, hadActivity: true)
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
        if let existingIndex = baseAdhkar.firstIndex(where: { $0.id == savedDhikr.id }) {
            baseAdhkar[existingIndex] = savedDhikr
        } else {
            baseAdhkar.append(savedDhikr)
        }
        engine.migrateBlock(from: discoveredId, to: savedDhikr.id)
        rebuildNeedles()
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

    private func decodeFinal(scalars: [UInt16]) -> FinalDecode {
        guard openSetEnabled, !discoveredAdhkar.isEmpty else {
            let path = decodePath(scalars: scalars)
            for interval in path {
                let globalStart = cumulativeCompactChars + interval.start
                let globalEnd = cumulativeCompactChars + interval.end
                ingestedIntervals.append((interval.dhikrId, globalStart..<globalEnd))
            }
            return FinalDecode(
                ingestPath: path,
                coverageRanges: path.map { $0.start..<$0.end }
            )
        }

        let currentStart = cumulativeCompactChars
        let currentEnd = currentStart + scalars.count
        let windowBase = currentStart - stitchTail.count
        let combinedPath = decodePath(scalars: stitchTail + scalars)

        var coverageRanges: [Range<Int>] = []
        var ingestPath: [DecodedInterval] = []
        for interval in combinedPath {
            let globalStart = windowBase + interval.start
            let globalEnd = windowBase + interval.end

            let clippedStart = max(globalStart, currentStart)
            let clippedEnd = min(globalEnd, currentEnd)
            if clippedEnd > clippedStart {
                coverageRanges.append((clippedStart - currentStart)..<(clippedEnd - currentStart))
            }

            guard globalEnd > currentStart else { continue }
            let globalRange = globalStart..<globalEnd
            guard !isAlreadyIngested(globalRange) else { continue }
            ingestPath.append(DecodedInterval(
                start: globalStart,
                end: globalEnd,
                dhikrId: interval.dhikrId,
                form: interval.form,
                dist: interval.dist,
                sim: interval.sim
            ))
            ingestedIntervals.append((interval.dhikrId, globalRange))
        }

        return FinalDecode(ingestPath: ingestPath, coverageRanges: coverageRanges)
    }

    private func isAlreadyIngested(_ range: Range<Int>) -> Bool {
        for prior in ingestedIntervals {
            let overlap = min(range.upperBound, prior.range.upperBound) - max(range.lowerBound, prior.range.lowerBound)
            guard overlap > 0 else { continue }
            let shorterLength = min(range.upperBound - range.lowerBound, prior.range.upperBound - prior.range.lowerBound)
            guard shorterLength > 0, Double(overlap) / Double(shorterLength) >= 0.5 else { continue }
            return true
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
