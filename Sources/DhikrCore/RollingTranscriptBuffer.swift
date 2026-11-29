import Foundation

/// Rolling word-bounded transcript window used by open-set repetition mining.
///
/// The buffer is deliberately a pure value type: compaction removes spaces, while
/// `WordSpan` preserves enough structure to snap fuzzy matches back to readable
/// Arabic. All offsets are UTF-16 positions relative to the current rolling
/// window and are rebased whenever prefix words are evicted or drained.
public struct RollingTranscriptBuffer: Equatable, Sendable {

    public struct WordSpan: Equatable, Sendable {
        public let word: String
        public var compactStart: Int
        public var compactEnd: Int
        public let time: TimeInterval
        public let segmentIndex: Int
        public let startsAtSpeechOnset: Bool

        public init(word: String, compactStart: Int, compactEnd: Int, time: TimeInterval, segmentIndex: Int, startsAtSpeechOnset: Bool = false) {
            self.word = word
            self.compactStart = compactStart
            self.compactEnd = compactEnd
            self.time = time
            self.segmentIndex = segmentIndex
            self.startsAtSpeechOnset = startsAtSpeechOnset
        }
    }

    public let maxCompactChars: Int
    public let maxAgeSeconds: TimeInterval

    public private(set) var words: [WordSpan] = []
    public private(set) var scalars: [UInt16] = []

    private var scalarTimes: [TimeInterval] = []
    private var scalarSegmentIndices: [Int] = []
    private var nextSegmentIndex = 0

    public init(maxCompactChars: Int = 600, maxAgeSeconds: TimeInterval = 45.0) {
        self.maxCompactChars = maxCompactChars
        self.maxAgeSeconds = maxAgeSeconds
    }

    public var isEmpty: Bool { scalars.isEmpty }
    public var compactCount: Int { scalars.count }

    /// Append one normalized transcript segment. Empty tokens are skipped; every
    /// scalar in the segment receives the segment timestamp and monotonic segment index.
    public mutating func append(normalizedText: String, at time: TimeInterval, speechOnset: Bool = false) {
        let tokens = normalizedText.split(whereSeparator: { $0.isWhitespace })
        guard !tokens.isEmpty else { return }

        let segmentIndex = nextSegmentIndex
        nextSegmentIndex += 1

        var isFirstToken = true
        for token in tokens {
            let word = String(token)
            let wordScalars = Array(word.utf16)
            guard !wordScalars.isEmpty else { continue }
            let start = scalars.count
            scalars.append(contentsOf: wordScalars)
            scalarTimes.append(contentsOf: repeatElement(time, count: wordScalars.count))
            scalarSegmentIndices.append(contentsOf: repeatElement(segmentIndex, count: wordScalars.count))
            words.append(WordSpan(
                word: word,
                compactStart: start,
                compactEnd: scalars.count,
                time: time,
                segmentIndex: segmentIndex,
                startsAtSpeechOnset: speechOnset && isFirstToken
            ))
            isFirstToken = false
        }
        enforceWindowBounds(referenceTime: time)
    }

    /// Remove every word whose start lies before `offset`, then rebase all
    /// remaining compact offsets to zero. Consumed discovery prefixes use this
    /// so already-committed repetitions cannot be mined a second time.
    public mutating func drainPrefix(upToCompactOffset offset: Int) {
        guard offset > 0 else { return }
        let removalCount = words.prefix { $0.compactStart < offset }.count
        dropFirstWords(removalCount)
    }

    public mutating func reset() {
        words.removeAll()
        scalars.removeAll()
        scalarTimes.removeAll()
        scalarSegmentIndices.removeAll()
    }

    /// Human-readable spaced text for a compact range, snapped outward to whole
    /// words. Empty or non-overlapping ranges produce an empty string.
    public func displayText(compactRange: Range<Int>) -> String {
        words.filter { $0.compactStart < compactRange.upperBound && $0.compactEnd > compactRange.lowerBound }
            .map(\.word)
            .joined(separator: " ")
    }

    /// Timestamp of the scalar at a compact offset. Valid occurrence ranges are
    /// always in bounds; the optional keeps misuse visible instead of guessing.
    public func time(at compactOffset: Int) -> TimeInterval? {
        guard compactOffset >= 0, compactOffset < scalarTimes.count else { return nil }
        return scalarTimes[compactOffset]
    }

    /// Whether a compact offset is exactly the first word of a segment that began
    /// at a speech onset (not a forced-cap continuation).
    public func isSpeechOnset(at compactOffset: Int) -> Bool {
        words.contains { $0.compactStart == compactOffset && $0.startsAtSpeechOnset }
    }

    private mutating func enforceWindowBounds(referenceTime: TimeInterval) {
        var removalCount = 0
        var removedScalars = 0
        while removalCount < words.count {
            let word = words[removalCount]
            let wordLength = word.compactEnd - word.compactStart
            let exceedsChars = scalars.count - removedScalars > maxCompactChars
            let exceedsAge = referenceTime - word.time > maxAgeSeconds
            guard exceedsChars || exceedsAge else { break }
            removedScalars += wordLength
            removalCount += 1
        }
        dropFirstWords(removalCount)
    }

    private mutating func dropFirstWords(_ count: Int) {
        guard count > 0 else { return }
        let removedScalars = words.prefix(count).reduce(0) { $0 + ($1.compactEnd - $1.compactStart) }
        words.removeFirst(count)
        scalars.removeFirst(removedScalars)
        scalarTimes.removeFirst(removedScalars)
        scalarSegmentIndices.removeFirst(removedScalars)
        for index in words.indices {
            words[index].compactStart -= removedScalars
            words[index].compactEnd -= removedScalars
        }
    }
}
