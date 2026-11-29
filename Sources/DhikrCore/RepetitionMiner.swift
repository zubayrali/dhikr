import Foundation

public struct DiscoveredPattern: Equatable, Sendable {
    public let id: String
    public let arabic: String
    public let compact: String
    public let occurrences: [Range<Int>]
    public let consumedUpTo: Int
    public let averageSimilarity: Double
    public let occurrenceTexts: [String]

    public init(id: String, arabic: String, compact: String, occurrences: [Range<Int>], consumedUpTo: Int, averageSimilarity: Double, occurrenceTexts: [String] = []) {
        self.id = id
        self.arabic = arabic
        self.compact = compact
        self.occurrences = occurrences
        self.consumedUpTo = consumedUpTo
        self.averageSimilarity = averageSimilarity
        self.occurrenceTexts = occurrenceTexts
    }
}

/// Pure open-set repetition miner. It discovers structure in the rolling residual
/// transcript without consulting ASR, audio, persistence, or UI state.
public enum RepetitionMiner {

    public struct Config: Equatable, Sendable {
        public var minCompactLength: Int
        public var maxCompactLength: Int
        public var maxWordsPerTemplate: Int
        public var shortPhraseThreshold: Int
        public var minRepsShort: Int
        public var minRepsLong: Int
        public var discoveryBaseSimilarity: Double
        public var maxInterRepGapRatio: Double
        public var maxInterRepTimeGap: TimeInterval
        public var minDistinctCharacters: Int
        public var minSpanCoverage: Double

        public init(
            minCompactLength: Int = 8,
            maxCompactLength: Int = 80,
            maxWordsPerTemplate: Int = 22,
            shortPhraseThreshold: Int = 24,
            minRepsShort: Int = 3,
            minRepsLong: Int = 2,
            discoveryBaseSimilarity: Double = 0.80,
            maxInterRepGapRatio: Double = 0.50,
            maxInterRepTimeGap: TimeInterval = 6.0,
            minDistinctCharacters: Int = 4,
            minSpanCoverage: Double = 0.65
        ) {
            self.minCompactLength = minCompactLength
            self.maxCompactLength = maxCompactLength
            self.maxWordsPerTemplate = maxWordsPerTemplate
            self.shortPhraseThreshold = shortPhraseThreshold
            self.minRepsShort = minRepsShort
            self.minRepsLong = minRepsLong
            self.discoveryBaseSimilarity = discoveryBaseSimilarity
            self.maxInterRepGapRatio = maxInterRepGapRatio
            self.maxInterRepTimeGap = maxInterRepTimeGap
            self.minDistinctCharacters = minDistinctCharacters
            self.minSpanCoverage = minSpanCoverage
        }

        public static let `default` = Config()
    }

    private struct Occurrence: Equatable, Sendable {
        var range: Range<Int>
        var dist: Int
        var sim: Double
    }

    private struct CandidatePattern {
        var template: [UInt16]
        var occurrences: [Occurrence]
        var averageSimilarity: Double
        var totalMatchedChars: Int
        var spanCoverage: Double
        var runStart: Int
        var runEnd: Int

        var length: Int { template.count }
    }

    public static func mine(
        buffer: RollingTranscriptBuffer,
        knownCompactForms: [String],
        config: Config = .default
    ) -> DiscoveredPattern? {
        guard !buffer.isEmpty, buffer.words.count > 0 else { return nil }
        let scalars = buffer.scalars
        guard scalars.count >= config.minCompactLength else { return nil }

        let bigramFrequency = makeBigramFrequency(scalars)
        var seenTemplates = Set<[UInt16]>()
        var survivors: [CandidatePattern] = []
        let wordStarts = Set(buffer.words.map(\.compactStart))

        for wordIndex in buffer.words.indices {
            let maxSpan = min(config.maxWordsPerTemplate, buffer.words.count - wordIndex)
            guard maxSpan > 0 else { continue }
            for spanWords in 1...maxSpan {
                let start = buffer.words[wordIndex].compactStart
                let end = buffer.words[wordIndex + spanWords - 1].compactEnd
                let length = end - start
                guard length >= config.minCompactLength, length <= config.maxCompactLength else { continue }
                guard end <= scalars.count else { continue }
                let template = Array(scalars[start..<end])
                guard seenTemplates.insert(template).inserted else { continue }
                guard Set(template).count >= config.minDistinctCharacters else { continue }
                guard !isSelfHarmonic(template, config: config) else { continue }

                let requiredK = length < config.shortPhraseThreshold ? config.minRepsShort : config.minRepsLong
                guard openingBigramCount(template: template, frequency: bigramFrequency) >= requiredK else { continue }
                guard !isKnownTemplate(template, knownCompactForms: knownCompactForms, config: config) else { continue }

                let budget = DhikrMatcher.maxDistance(
                    forTargetLength: template.count,
                    baseSimilarity: config.discoveryBaseSimilarity
                )
                // Occurrence starts are word-anchored just like templates. Compact
                // text has no spaces, so allowing a cyclic long phrase to restart in
                // the middle of a word creates phantom adjacency across forced caps
                // and distant refrains. Forced-cap partial words are already tokens
                // in the buffer, so legitimate split repetitions remain eligible.
                let matches = fuzzyOccurrences(template: template, in: scalars, budget: budget, validStarts: wordStarts)
                if let run = bestRhythmicRun(
                    matches: matches,
                    templateLength: template.count,
                    buffer: buffer,
                    requiredK: requiredK,
                    config: config
                ) {
                    let totalMatchedChars = run.reduce(0) { $0 + ($1.range.upperBound - $1.range.lowerBound) }
                    let span = run.last!.range.upperBound - run.first!.range.lowerBound
                    let spanCoverage = span > 0 ? Double(totalMatchedChars) / Double(span) : 0
                    if spanCoverage >= config.minSpanCoverage {
                        let averageSimilarity = run.reduce(0.0) { $0 + $1.sim } / Double(run.count)
                        survivors.append(CandidatePattern(
                            template: template,
                            occurrences: run,
                            averageSimilarity: averageSimilarity,
                            totalMatchedChars: totalMatchedChars,
                            spanCoverage: spanCoverage,
                            runStart: run.first!.range.lowerBound,
                            runEnd: run.last!.range.upperBound
                        ))
                    }
                }
            }
        }

        guard !survivors.isEmpty else { return nil }
        let nonHarmonic = removeTruncatedPrefixes(removeHarmonics(survivors, config: config), config: config)
        for winner in rankedCandidates(nonHarmonic) {
            if let pattern = makeDiscoveredPattern(from: winner, buffer: buffer, knownCompactForms: knownCompactForms, config: config) {
                return pattern
            }
        }
        return nil
    }


    private static func firstIndex(of needle: [UInt16], in haystack: [UInt16]) -> Int? {
        guard !needle.isEmpty, needle.count <= haystack.count else { return nil }
        for offset in 0...(haystack.count - needle.count) {
            if Array(haystack[offset..<(offset + needle.count)]) == needle { return offset }
        }
        return nil
    }

    private static func makeBigramFrequency(_ scalars: [UInt16]) -> [UInt32: Int] {
        guard scalars.count > 1 else { return [:] }
        var frequency: [UInt32: Int] = [:]
        for index in 0..<(scalars.count - 1) {
            let key = UInt32(scalars[index]) << 16 | UInt32(scalars[index + 1])
            frequency[key, default: 0] += 1
        }
        return frequency
    }

    private static func openingBigramCount(template: [UInt16], frequency: [UInt32: Int]) -> Int {
        guard template.count >= 2 else { return 0 }
        let c0 = template[0]
        let c1 = template[1]
        var count = 0
        for (key, frequencyCount) in frequency {
            let k0 = UInt16(truncatingIfNeeded: key >> 16)
            let k1 = UInt16(truncatingIfNeeded: key & 0xFFFF)
            let mismatches = (k0 == c0 ? 0 : 1) + (k1 == c1 ? 0 : 1)
            if mismatches <= 1 { count += frequencyCount }
        }
        return count
    }

    private static func fuzzyOccurrences(template: [UInt16], in text: [UInt16], budget: Int, validStarts: Set<Int>? = nil) -> [Occurrence] {
        let n = text.count
        let m = template.count
        guard m > 0, n >= max(1, m - budget) else { return [] }

        let cols = m + 1
        var scratch = [Int](repeating: 0, count: 2 * cols)
        var results: [Occurrence] = []
        var position = 0
        while position < n {
            if let validStarts, !validStarts.contains(position) {
                position += 1
                continue
            }
            let remaining = n - position
            if remaining < m - budget { break }
            let windowLen = min(remaining, m + budget + 1)
            if let (dist, consumed) = CandidateExtractor.alignAtStart(
                text: text,
                textStart: position,
                windowLen: windowLen,
                needle: template,
                budget: budget,
                scratch: &scratch,
                cols: cols
            ), dist <= budget, abs(consumed - m) <= 1 {
                if validStarts?.contains(position) ?? true {
                    let end = position + consumed
                    results.append(Occurrence(
                        range: position..<end,
                        dist: dist,
                        sim: 1.0 - Double(dist) / Double(m)
                    ))
                    position += max(consumed, 1)
                } else {
                    // A non-boundary fuzzy hit must not consume and hide a real
                    // occurrence that starts one scalar later on a word boundary.
                    position += 1
                }
            } else {
                position += 1
            }
        }
        return results
    }

    private static func bestRhythmicRun(
        matches: [Occurrence],
        templateLength: Int,
        buffer: RollingTranscriptBuffer,
        requiredK: Int,
        config: Config
    ) -> [Occurrence]? {
        // A fuzzy match that ends exactly at the rolling buffer's frontier and
        // consumed less than the needle is ambiguous: it may be ASR deletion
        // blur, but in forced-cap audio it is often simply the truncated prefix
        // of the next repetition. Do not count it until continuation evidence
        // arrives; interior deletion blur remains countable.
        let matches = matches.filter {
            (($0.range.upperBound - $0.range.lowerBound) >= templateLength || $0.range.upperBound < buffer.compactCount)
                && buffer.containsOnlyForcedCapContinuations(in: $0.range)
        }
        guard !matches.isEmpty else { return nil }
        let maxCharGap = max(4, Int(Double(templateLength) * config.maxInterRepGapRatio))
        var best: [Occurrence]?
        var current: [Occurrence] = []

        func consider(_ run: [Occurrence]) {
            guard run.count >= requiredK else { return }
            let matched = run.reduce(0) { $0 + ($1.range.upperBound - $1.range.lowerBound) }
            let span = run.last!.range.upperBound - run.first!.range.lowerBound
            guard span > 0, Double(matched) / Double(span) >= config.minSpanCoverage else { return }
            guard let existing = best else {
                best = run
                return
            }
            let existingMatched = existing.reduce(0) { $0 + ($1.range.upperBound - $1.range.lowerBound) }
            if run.count != existing.count {
                if run.count > existing.count { best = run }
            } else if matched != existingMatched {
                if matched > existingMatched { best = run }
            } else if run.first!.range.lowerBound < existing.first!.range.lowerBound {
                best = run
            }
        }

        for match in matches {
            if let previous = current.last {
                let charGap = match.range.lowerBound - previous.range.upperBound
                let timeGap: TimeInterval
                let previousEndOffset = max(previous.range.lowerBound, previous.range.upperBound - 1)
                if let nextTime = buffer.time(at: match.range.lowerBound),
                   let previousEndTime = buffer.time(at: previousEndOffset) {
                    timeGap = nextTime - previousEndTime
                } else {
                    timeGap = .infinity
                }
                let forcedCapContinuous = buffer.crossesOnlyForcedCapContinuations(
                    from: previousEndOffset,
                    to: match.range.lowerBound
                )
                if charGap <= maxCharGap && (timeGap <= config.maxInterRepTimeGap || forcedCapContinuous) {
                    current.append(match)
                } else {
                    consider(current)
                    current = [match]
                }
            } else {
                current = [match]
            }
        }
        consider(current)
        return best
    }

    static func isKnownTemplate(_ template: [UInt16], knownCompactForms: [String], config: Config) -> Bool {
        let templateCount = template.count
        for rawForm in knownCompactForms {
            let form = ArabicNormalize.compact(rawForm)
            let formScalars = Array(form.utf16)
            guard !formScalars.isEmpty else { continue }
            let ratio = Double(templateCount) / Double(formScalars.count)
            let budget = DhikrMatcher.maxDistance(forTargetLength: max(templateCount, formScalars.count))

            // Forced caps can restart discovery in the middle of a repeated long
            // unit. The resulting candidates are substantial cyclic fragments of
            // the original needle, not independent dhikrs. Containment is only
            // directional here: a longer super-phrase containing a library prefix
            // must remain discoverable.
            let containmentBudget = DhikrMatcher.maxDistance(
                forTargetLength: templateCount,
                baseSimilarity: config.discoveryBaseSimilarity
            )
            if templateCount < formScalars.count {
                let doubledDist = substringEditDistance(template, in: formScalars + formScalars)
                if doubledDist <= containmentBudget {
                    if ratio >= 0.55 { return true }
                    // A fragment that only matches across the wrap-around seam of
                    // `form + form` (not inside a single `form`) can only arise
                    // from forced-cap cyclic repetition of that known dhikr.
                    if substringEditDistance(template, in: formScalars) > containmentBudget {
                        return true
                    }
                }
            }
            guard (0.75...1.33).contains(ratio) else { continue }
            if editDistance(template, formScalars) <= budget { return true }
            if templateCount == formScalars.count,
               firstIndex(of: template, in: formScalars + formScalars) != nil {
                return true
            }
            // Doubled-form containment is meaningful for equal-length cyclic
            // rotations and for tiny cyclic/conjunction overhangs. A materially
            // longer super-phrase must remain discoverable: wrapped pieces of a
            // shorter needle are not evidence that its tail is a duplicate.
            if ratio <= 1.15,
               substringEditDistance(template, in: formScalars + formScalars) <= containmentBudget {
                return true
            }
        }
        return false
    }

    static func isSelfHarmonic(_ template: [UInt16], config: Config) -> Bool {
        let maxUnitLength = template.count / 2
        guard maxUnitLength >= 2 else { return false }
        for unitLength in 2...maxUnitLength {
            let unit = Array(template.prefix(unitLength))
            let budget = DhikrMatcher.maxDistance(
                forTargetLength: unitLength,
                baseSimilarity: config.discoveryBaseSimilarity
            )
            let inner = fuzzyOccurrences(template: unit, in: template, budget: budget)
            guard inner.count >= 2 else { continue }

            let maxGap = max(4, Int(Double(unitLength) * config.maxInterRepGapRatio))
            var hasAdjacentPair = false
            for index in 1..<inner.count {
                if inner[index].range.lowerBound - inner[index - 1].range.upperBound <= maxGap {
                    hasAdjacentPair = true
                    break
                }
            }
            guard hasAdjacentPair else { continue }

            let matched = inner.reduce(0) { $0 + ($1.range.upperBound - $1.range.lowerBound) }
            if Double(matched) / Double(template.count) >= 0.80 { return true }
        }
        return false
    }

    private static func removeHarmonics(_ survivors: [CandidatePattern], config: Config) -> [CandidatePattern] {
        let ordered = survivors.sorted {
            if $0.length != $1.length { return $0.length < $1.length }
            if $0.runStart != $1.runStart { return $0.runStart < $1.runStart }
            return String(decoding: $0.template, as: UTF16.self) < String(decoding: $1.template, as: UTF16.self)
        }
        var accepted: [CandidatePattern] = []
        for candidate in ordered {
            var harmonic = false
            for shorter in accepted where shorter.length < candidate.length {
                if isHarmonic(candidate, of: shorter, config: config) {
                    harmonic = true
                    break
                }
            }
            if !harmonic { accepted.append(candidate) }
        }
        return accepted
    }

    private static func isHarmonic(_ candidate: CandidatePattern, of shorter: CandidatePattern, config: Config) -> Bool {
        let budget = DhikrMatcher.maxDistance(
            forTargetLength: shorter.length,
            baseSimilarity: config.discoveryBaseSimilarity
        )
        let inner = fuzzyOccurrences(template: shorter.template, in: candidate.template, budget: budget)
        var hasAdjacentPair = false
        if inner.count >= 2 {
            let maxGap = max(4, Int(Double(shorter.length) * config.maxInterRepGapRatio))
            for index in 1..<inner.count {
                if inner[index].range.lowerBound - inner[index - 1].range.upperBound <= maxGap {
                    hasAdjacentPair = true
                    break
                }
            }
        }
        if hasAdjacentPair {
            let innerMatched = inner.reduce(0) { $0 + ($1.range.upperBound - $1.range.lowerBound) }
            if Double(innerMatched) / Double(candidate.length) >= 0.80,
               occurrencesCoverCandidateSpan(shorter: shorter, candidate: candidate, trailingPartialLength: 0) {
                return true
            }
        }

        return isPeriodicRunOn(candidate, of: shorter, config: config)
    }

    /// Reject super-period templates of the form A + prefix(A). Exact AA
    /// harmonics contain two full copies of A, but gapless recitation more often
    /// produces one full A plus the opening of the next repetition. The strict
    /// occurrence-count dominance requirement is what keeps genuine compounds
    /// and self-echoing phrases alive: in those forms the shorter prefix does
    /// not independently repeat more often than the full unit.
    private static func isPeriodicRunOn(_ candidate: CandidatePattern, of shorter: CandidatePattern, config: Config) -> Bool {
        guard shorter.occurrences.count > candidate.occurrences.count else { return false }

        let budget = DhikrMatcher.maxDistance(
            forTargetLength: shorter.length,
            baseSimilarity: config.discoveryBaseSimilarity
        )
        var scratch = [Int](repeating: 0, count: 2 * (shorter.length + 1))
        let windowLen = min(candidate.length, shorter.length + budget + 1)
        guard let (dist, consumed) = CandidateExtractor.alignAtStart(
            text: candidate.template,
            textStart: 0,
            windowLen: windowLen,
            needle: shorter.template,
            budget: budget,
            scratch: &scratch,
            cols: shorter.length + 1
        ), dist <= budget, consumed > 0, consumed < candidate.length else { return false }

        let rem = Array(candidate.template[consumed...])
        guard !rem.isEmpty else { return false }
        var periodic: [UInt16] = []
        periodic.reserveCapacity(shorter.length * ((rem.count / shorter.length) + 2))
        for _ in 0..<((rem.count / shorter.length) + 2) {
            periodic.append(contentsOf: shorter.template)
        }

        func matchesPeriodicPrefix(_ slice: [UInt16]) -> Bool {
            guard !slice.isEmpty else { return false }
            let remBudget = max(
                slice.count >= 6 ? 1 : 0,
                DhikrMatcher.maxDistance(forTargetLength: slice.count, baseSimilarity: config.discoveryBaseSimilarity)
            )
            var remScratch = [Int](repeating: 0, count: 2 * (slice.count + 1))
            let remWindowLen = min(periodic.count, slice.count + remBudget + 1)
            guard remWindowLen > 0,
                  let (remDist, remConsumed) = CandidateExtractor.alignAtStart(
                      text: periodic,
                      textStart: 0,
                      windowLen: remWindowLen,
                      needle: slice,
                      budget: remBudget,
                      scratch: &remScratch,
                      cols: slice.count + 1
                  ) else { return false }
            return remDist <= remBudget && abs(remConsumed - slice.count) <= max(1, remBudget)
        }

        let conjunctionStripped = rem.count >= 5 && (rem[0] == 0x0648 || rem[0] == 0x0641)
        let remMatch = matchesPeriodicPrefix(rem)
        let strippedMatch = conjunctionStripped && matchesPeriodicPrefix(Array(rem.dropFirst()))
        guard remMatch || strippedMatch else { return false }

        return occurrencesCoverCandidateSpan(shorter: shorter, candidate: candidate, trailingPartialLength: rem.count)
    }

    private static func occurrencesCoverCandidateSpan(shorter: CandidatePattern, candidate: CandidatePattern, trailingPartialLength: Int) -> Bool {
        let candidateSpan = candidate.runStart..<candidate.runEnd
        var overlapChars = 0
        for occurrence in shorter.occurrences {
            let lower = max(occurrence.range.lowerBound, candidateSpan.lowerBound)
            let upper = min(occurrence.range.upperBound, candidateSpan.upperBound)
            if upper > lower { overlapChars += upper - lower }
        }
        let spanLength = candidateSpan.upperBound - candidateSpan.lowerBound
        let adjustedSpan = spanLength - min(trailingPartialLength, shorter.length)
        return adjustedSpan > 0 && Double(overlapChars) / Double(adjustedSpan) >= 0.80
    }

    /// Forced caps often leave three full reps plus a long trailing prefix of
    /// the fourth. That prefix then gets one extra occurrence and can outscore
    /// the intact unit. Drop the truncated prefix when a longer candidate
    /// explains the same first k-1 occurrence span with better coverage.
    private static func removeTruncatedPrefixes(_ candidates: [CandidatePattern], config: Config) -> [CandidatePattern] {
        candidates.filter { short in
            for long in candidates where long.length > short.length {
                guard long.occurrences.count >= max(2, short.occurrences.count - 1),
                      short.occurrences.count >= 2 else { continue }

                let budget = DhikrMatcher.maxDistance(
                    forTargetLength: short.length,
                    baseSimilarity: config.discoveryBaseSimilarity
                )
                var scratch = [Int](repeating: 0, count: 2 * (short.length + 1))
                let windowLen = min(long.length, short.length + budget + 1)
                guard let (dist, consumed) = CandidateExtractor.alignAtStart(
                    text: long.template,
                    textStart: 0,
                    windowLen: windowLen,
                    needle: short.template,
                    budget: budget,
                    scratch: &scratch,
                    cols: short.length + 1
                ), dist <= budget, abs(consumed - short.length) <= 1 else { continue }

                let prefixRunEnd = short.occurrences[max(0, short.occurrences.count - 2)].range.upperBound
                let prefixSpan = short.occurrences[0].range.lowerBound..<prefixRunEnd
                guard prefixSpan.upperBound > prefixSpan.lowerBound else { continue }
                var overlapChars = 0
                for occurrence in long.occurrences {
                    let lower = max(occurrence.range.lowerBound, prefixSpan.lowerBound)
                    let upper = min(occurrence.range.upperBound, prefixSpan.upperBound)
                    if upper > lower { overlapChars += upper - lower }
                }
                guard Double(overlapChars) / Double(prefixSpan.upperBound - prefixSpan.lowerBound) >= 0.80 else { continue }

                // If the longer candidate also explains the short candidate's
                // final occurrence, the short form is not evidence of a forced
                // trailing truncation — it may simply be deletion blur inside a
                // complete final repetition. Only a final short occurrence left
                // unexplained by the intact unit is dominated as a prefix.
                let extraRange = short.occurrences.last!.range
                var extraOverlap = 0
                for occurrence in long.occurrences {
                    let lower = max(occurrence.range.lowerBound, extraRange.lowerBound)
                    let upper = min(occurrence.range.upperBound, extraRange.upperBound)
                    if upper > lower { extraOverlap += upper - lower }
                }
                if Double(extraOverlap) / Double(max(1, extraRange.upperBound - extraRange.lowerBound)) < 0.80 {
                    return false
                }
            }
            return true
        }
    }

    private static func rankedCandidates(_ candidates: [CandidatePattern]) -> [CandidatePattern] {
        candidates.sorted { lhs, rhs in
            let lhsScore = Double(lhs.totalMatchedChars) * lhs.averageSimilarity
            let rhsScore = Double(rhs.totalMatchedChars) * rhs.averageSimilarity
            if abs(lhsScore - rhsScore) > 1e-9 { return lhsScore > rhsScore }
            if lhs.occurrences.count != rhs.occurrences.count { return lhs.occurrences.count > rhs.occurrences.count }
            if lhs.length != rhs.length { return lhs.length < rhs.length }
            return lhs.runStart < rhs.runStart
        }
    }


    /// Independent self-structure guard for A + prefix(A). Pairwise harmonic
    /// suppression can miss this shape when the fundamental unit is itself
    /// excluded from candidacy (for example because it contains a library prefix
    /// or because the forced cap produced the super-period first). A genuine
    /// compound is protected by strict repetition dominance measured in the
    /// whole rolling buffer: its prefix does not independently recur more often
    /// than the compound unit.
    private static func isSelfPeriodicRunOn(_ candidate: CandidatePattern, in bufferScalars: [UInt16], config: Config) -> Bool {
        let maxUnitLength = (candidate.length * 2) / 3
        guard maxUnitLength >= config.minCompactLength else { return false }
        for unitLength in config.minCompactLength...maxUnitLength {
            let unit = Array(candidate.template.prefix(unitLength))
            var rem = Array(candidate.template.dropFirst(unitLength))
            guard !rem.isEmpty else { continue }
            if rem.count >= 5, let first = rem.first, first == 0x0648 || first == 0x0641 {
                rem.removeFirst()
            }
            guard !rem.isEmpty else { continue }

            var periodic: [UInt16] = []
            periodic.reserveCapacity(unitLength * ((rem.count / unitLength) + 2))
            for _ in 0..<((rem.count / unitLength) + 2) { periodic.append(contentsOf: unit) }
            let remBudget = max(
                rem.count >= 6 ? 1 : 0,
                DhikrMatcher.maxDistance(forTargetLength: rem.count, baseSimilarity: config.discoveryBaseSimilarity)
            )
            var remScratch = [Int](repeating: 0, count: 2 * (rem.count + 1))
            let remWindowLen = min(periodic.count, rem.count + remBudget + 1)
            guard remWindowLen > 0,
                  let (remDist, remConsumed) = CandidateExtractor.alignAtStart(
                      text: periodic,
                      textStart: 0,
                      windowLen: remWindowLen,
                      needle: rem,
                      budget: remBudget,
                      scratch: &remScratch,
                      cols: rem.count + 1
                  ),
                  remDist <= remBudget,
                  abs(remConsumed - rem.count) <= max(1, remBudget) else { continue }

            let unitBudget = DhikrMatcher.maxDistance(
                forTargetLength: unitLength,
                baseSimilarity: config.discoveryBaseSimilarity
            )
            let unitOccurrences = fuzzyOccurrences(template: unit, in: bufferScalars, budget: unitBudget)
            if unitOccurrences.count > candidate.occurrences.count { return true }
        }
        return false
    }

    private static func makeDiscoveredPattern(from winner: CandidatePattern, buffer: RollingTranscriptBuffer, knownCompactForms: [String], config: Config) -> DiscoveredPattern? {
        struct LabelCandidate {
            var range: Range<Int>
            var spaced: String
            var compact: String
            var compactScalars: [UInt16]
            var boundaryScore: Int
        }

        guard !isSelfPeriodicRunOn(winner, in: buffer.scalars, config: config) else { return nil }

        var labels: [LabelCandidate] = []
        labels.reserveCapacity(winner.occurrences.count)
        for occurrence in winner.occurrences {
            let range = occurrence.range
            let spaced = buffer.displayText(compactRange: range)
            guard !spaced.isEmpty else { continue }
            let compact = ArabicNormalize.compact(spaced)
            let compactScalars = Array(compact.utf16)
            guard !compactScalars.isEmpty else { continue }
            var boundaryScore = 0
            if buffer.words.contains(where: { $0.compactStart == range.lowerBound }) { boundaryScore += 1 }
            if buffer.words.contains(where: { $0.compactEnd == range.upperBound }) { boundaryScore += 1 }
            labels.append(LabelCandidate(
                range: range,
                spaced: spaced,
                compact: compact,
                compactScalars: compactScalars,
                boundaryScore: boundaryScore
            ))
        }
        guard !labels.isEmpty else { return nil }

        let sortedLengths = labels.map { $0.compactScalars.count }.sorted()
        let medianLength: Double = if sortedLengths.count % 2 == 1 {
            Double(sortedLengths[sortedLengths.count / 2])
        } else {
            Double(sortedLengths[sortedLengths.count / 2 - 1] + sortedLengths[sortedLengths.count / 2]) / 2.0
        }

        var medoidIndex = 0
        var medoidDistanceSum = Int.max
        for i in labels.indices {
            var sum = 0
            for j in labels.indices where j != i {
                sum += editDistance(labels[i].compactScalars, labels[j].compactScalars)
            }
            let replace: Bool
            if sum != medoidDistanceSum {
                replace = sum < medoidDistanceSum
            } else {
                let current = labels[i]
                let best = labels[medoidIndex]
                let currentLengthDelta = abs(Double(current.compactScalars.count) - medianLength)
                let bestLengthDelta = abs(Double(best.compactScalars.count) - medianLength)
                if abs(currentLengthDelta - bestLengthDelta) > 1e-9 {
                    replace = currentLengthDelta < bestLengthDelta
                } else if current.boundaryScore != best.boundaryScore {
                    replace = current.boundaryScore > best.boundaryScore
                } else {
                    replace = current.range.lowerBound > best.range.lowerBound
                }
            }
            if replace {
                medoidIndex = i
                medoidDistanceSum = sum
            }
        }

        let medoid = labels[medoidIndex]
        let canonicalSpaced = canonicalRotation(
            of: medoid.spaced,
            buffer: buffer,
            knownCompactForms: knownCompactForms
        )
        let canonicalCompact = ArabicNormalize.compact(canonicalSpaced)
        let canonicalScalars = Array(canonicalCompact.utf16)
        guard canonicalScalars.count >= config.minCompactLength,
              Set(canonicalScalars).count >= config.minDistinctCharacters,
              !isSelfHarmonic(canonicalScalars, config: config),
              !isKnownTemplate(canonicalScalars, knownCompactForms: knownCompactForms, config: config) else { return nil }
        let occurrences = winner.occurrences.map(\.range)
        guard let consumedUpTo = occurrences.last?.upperBound else { return nil }
        return DiscoveredPattern(
            id: "discovered-\(fnv1a32Hex(canonicalCompact))",
            arabic: canonicalSpaced,
            compact: canonicalCompact,
            occurrences: occurrences,
            consumedUpTo: consumedUpTo,
            averageSimilarity: winner.averageSimilarity,
            occurrenceTexts: labels.map(\.spaced)
        )
    }


    /// Cyclic repetitions have no acoustically or textually privileged rotation.
    /// Choose the display/matching rotation that starts like a speech onset, or
    /// like the opening of a known library phrase, before falling back to the
    /// text-consensus medoid.
    private static func canonicalRotation(
        of spaced: String,
        buffer: RollingTranscriptBuffer,
        knownCompactForms: [String]
    ) -> String {
        let words = spaced.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard words.count > 1 else { return spaced }
        let onsetWords = buffer.words.filter(\.startsAtSpeechOnset).map { ArabicNormalize.compact($0.word) }
        var best = spaced
        var bestScore = 0
        for offset in words.indices {
            let rotatedWords = Array(words[offset...]) + Array(words[..<offset])
            let rotated = rotatedWords.joined(separator: " ")
            let first = ArabicNormalize.compact(words[offset])
            var score = 0
            if onsetWords.contains(where: { onset in
                onset == first || (onset.count >= 3 && first.count >= 3 && editDistance(Array(onset.utf16), Array(first.utf16)) <= 1)
            }) { score += 2 }
            let openerWords = rotatedWords.prefix(2).map { ArabicNormalize.compact($0) }.joined()
            for form in knownCompactForms {
                if openerWords.count >= 4 && form.hasPrefix(openerWords) { score += 4 }
            }
            if score > bestScore {
                bestScore = score
                best = rotated
            }
        }
        return best
    }

    /// Edit distance from `needle` to the best matching substring of `haystack`.
    /// Used on a doubled known form so cyclic rotations created by forced-cap
    /// boundaries are recognized as the same repeated unit even when ASR blur
    /// changes the observed length by one or two characters.
    static func substringEditDistance(_ needle: [UInt16], in haystack: [UInt16]) -> Int {
        guard !needle.isEmpty else { return 0 }
        guard !haystack.isEmpty else { return needle.count }
        let width = needle.count + 1
        var previous = Array(0...needle.count)
        var current = [Int](repeating: 0, count: width)
        var best = needle.count
        for i in 1...haystack.count {
            current[0] = 0
            for j in 1...needle.count {
                let cost = haystack[i - 1] == needle[j - 1] ? 0 : 1
                current[j] = min(
                    previous[j] + 1,
                    current[j - 1] + 1,
                    previous[j - 1] + cost
                )
            }
            best = min(best, current[needle.count])
            swap(&previous, &current)
        }
        return best
    }

    static func editDistance(_ lhs: [UInt16], _ rhs: [UInt16]) -> Int {
        if lhs == rhs { return 0 }
        if lhs.isEmpty { return rhs.count }
        if rhs.isEmpty { return lhs.count }
        var previous = Array(0...rhs.count)
        var current = [Int](repeating: 0, count: rhs.count + 1)
        for i in 1...lhs.count {
            current[0] = i
            for j in 1...rhs.count {
                let cost = lhs[i - 1] == rhs[j - 1] ? 0 : 1
                current[j] = min(
                    previous[j] + 1,
                    current[j - 1] + 1,
                    previous[j - 1] + cost
                )
            }
            swap(&previous, &current)
        }
        return previous[rhs.count]
    }

    private static func fnv1a32Hex(_ string: String) -> String {
        var hash: UInt32 = 0x811c9dc5
        for byte in string.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x01000193
        }
        return String(format: "%08x", hash)
    }
}
