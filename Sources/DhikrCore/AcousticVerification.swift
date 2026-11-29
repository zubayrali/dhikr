import Foundation

/// Detailed acoustic evidence produced for one speech segment.
///
/// `encoderFrames` is row-major `[encoderFrameCount x encoderDimension]`. The
/// greedy token ids and their emission frame indices are retained so text-proposal
/// intervals can be mapped back onto audio without rerunning the encoder.
public struct SegmentTranscription: Equatable, Sendable {
    public let text: String
    public let tokenIDs: [Int]
    public let emissionFrames: [Int]
    public let encoderFrames: [Float]
    public let encoderFrameCount: Int
    public let encoderDimension: Int
    /// Raw BPE pieces corresponding to tokenIDs, retaining word-boundary markers.
    /// They let eval-only verification map greedy transcript intervals back to
    /// acoustic emission frames without re-running or re-guessing tokenization.
    public let tokenPieces: [String]

    public init(
        text: String,
        tokenIDs: [Int],
        emissionFrames: [Int],
        encoderFrames: [Float],
        encoderFrameCount: Int,
        encoderDimension: Int,
        tokenPieces: [String] = []
    ) {
        self.text = text
        self.tokenIDs = tokenIDs
        self.emissionFrames = emissionFrames
        self.encoderFrames = encoderFrames
        self.encoderFrameCount = encoderFrameCount
        self.encoderDimension = encoderDimension
        self.tokenPieces = tokenPieces
    }
}

/// A transcriber capable of retaining acoustic evidence in addition to the
/// greedy 1-best transcript. The plain `SegmentTranscriber` interface remains
/// the lightweight production contract; acoustic verification is eval-only until
/// it passes the Phase 1 gate.
public protocol DetailedSegmentTranscriber: SegmentTranscriber {
    func transcribeDetailed(samples: [Float]) async throws -> SegmentTranscription
}

public struct TDTTokenAlignment: Equatable, Sendable {
    public let tokenID: Int
    public let startFrame: Int
    public let duration: Int

    public init(tokenID: Int, startFrame: Int, duration: Int) {
        self.tokenID = tokenID
        self.startFrame = startFrame
        self.duration = duration
    }
}

/// Viterbi alignment for an exact hypothesis. Forward log-likelihood remains the
/// oracle score; alignment is measurement metadata used to inspect coverage and
/// map a proposed text interval back onto encoder frames.
public struct TDTExactAlignment: Equatable, Sendable {
    public let logLikelihood: Double
    public let tokens: [TDTTokenAlignment]

    public init(logLikelihood: Double, tokens: [TDTTokenAlignment]) {
        self.logLikelihood = logLikelihood
        self.tokens = tokens
    }

    public var frameSpan: Range<Int>? {
        guard let first = tokens.first else { return nil }
        var end = first.startFrame + max(1, first.duration)
        for token in tokens {
            end = max(end, token.startFrame + max(1, token.duration))
        }
        return first.startFrame..<end
    }

    public var positiveDurationCoverage: Int {
        tokens.reduce(0) { $0 + max(0, $1.duration) }
    }
}

public struct TDTLoopScore: Equatable, Sendable {
    public let repetitionCount: Int
    public let logLikelihood: Double

    public init(repetitionCount: Int, logLikelihood: Double) {
        self.repetitionCount = repetitionCount
        self.logLikelihood = logLikelihood
    }
}

/// Measurement-only acoustic scoring seam. Implementations live in platform ML
/// layers; DhikrCore uses this only to propose/verify, never to own model details.
public protocol AcousticVerifier: Sendable {
    func logLikelihood(text: String, in transcription: SegmentTranscription) async throws -> Double
    func bestLoopScore(
        phrase: String,
        in transcription: SegmentTranscription,
        minRepetitions: Int,
        maxRepetitions: Int
    ) async throws -> TDTLoopScore?

    /// Exact loop evidence selected with both acoustic plausibility and token
    /// coverage in mind. This is the Phase 1 comparison primitive later used to
    /// verify text-proposed candidates before commit.
    func coverageMatchedLoopScore(
        phrase: String,
        in transcription: SegmentTranscription,
        targetTokenCount: Int,
        minRepetitions: Int,
        maxRepetitions: Int
    ) async throws -> CoverageMatchedLoopSelection?
}

// MARK: - transcript interval mapping

extension SegmentTranscription {

    /// Per-token ranges in `text`, reconstructed from `tokenPieces` using the
    /// same detokenization contract as the transcriber (concatenate pieces,
    /// `▁` → space, collapse whitespace, trim). Returns nil when reconstruction
    /// does not exactly reproduce `text` — the caller must not guess in that case.
    public func reconstructedTokenRanges() -> [Range<String.Index>?]? {
        guard !tokenPieces.isEmpty else { return nil }
        var output = ""
        var ranges: [Range<String.Index>?] = []
        ranges.reserveCapacity(tokenPieces.count)
        for piece in tokenPieces {
            let surface = piece.replacingOccurrences(of: "▁", with: " ")
            var start: String.Index?
            var end: String.Index?
            for character in surface {
                if character.isWhitespace {
                    if output.isEmpty || output.last?.isWhitespace == true { continue }
                }
                output.append(character)
                let index = output.index(before: output.endIndex)
                if start == nil { start = index }
                end = output.endIndex
            }
            if let start, let end, start < end {
                ranges.append(start..<end)
            } else {
                ranges.append(nil)
            }
        }
        while output.last?.isWhitespace == true { output.removeLast() }
        guard output == text else { return nil }
        return ranges
    }

    /// Maps a compact-UTF16 range (positions in `ArabicNormalize.compact(text)`,
    /// which is the coordinate system of decoded match intervals) to the span of
    /// greedy token indexes whose surface text overlaps it. Token granularity is
    /// atomic by design: a fuzzy interval rarely aligns exactly with word edges,
    /// so overlap — not containment — decides membership.
    public func tokenSpan(forCompactRange range: Range<Int>) -> Range<Int>? {
        guard !range.isEmpty, range.lowerBound >= 0 else { return nil }
        guard let tokenRanges = reconstructedTokenRanges() else { return nil }
        // compactIndexMap positions refer to the NFC form; transcripts are NFC in
        // practice. Refuse rather than misalign if that ever breaks.
        let nfc = text.precomposedStringWithCanonicalMapping
        guard nfc == text else { return nil }
        let map = ArabicNormalize.compactIndexMap(text)
        guard range.upperBound <= map.count else { return nil }
        let rawStart = map[range.lowerBound]
        let rawEnd = map[range.upperBound - 1] + 1
        let utf16 = text.utf16
        guard rawStart <= utf16.count, rawEnd <= utf16.count else { return nil }
        let startIndex = String.Index(utf16.index(utf16.startIndex, offsetBy: rawStart), within: text)
        let endIndex = String.Index(utf16.index(utf16.startIndex, offsetBy: rawEnd), within: text)
        guard let startIndex, let endIndex, startIndex < endIndex else { return nil }
        let rawRange = startIndex..<endIndex
        var first: Int?
        var last: Int?
        for (index, tokenRange) in tokenRanges.enumerated() {
            guard let tokenRange, tokenRange.overlaps(rawRange) else { continue }
            if first == nil { first = index }
            last = index
        }
        guard let first, let last else { return nil }
        return first..<(last + 1)
    }

    /// Maps a compact-UTF16 range to the encoder-frame span covering its tokens,
    /// padded by `marginFrames` on each side and clamped to the encoder bounds.
    public func frameSpan(forCompactRange range: Range<Int>, marginFrames: Int = 2) -> Range<Int>? {
        guard let tokens = tokenSpan(forCompactRange: range) else { return nil }
        guard tokens.lowerBound < emissionFrames.count,
              tokens.upperBound - 1 < emissionFrames.count else { return nil }
        let first = emissionFrames[tokens.lowerBound]
        let last = emissionFrames[tokens.upperBound - 1]
        let lower = max(0, min(first, last) - marginFrames)
        let upper = min(encoderFrameCount, max(first, last) + 1 + marginFrames)
        guard upper > lower else { return nil }
        return lower..<upper
    }
}

/// Result of selecting a repetition count with both acoustic fit and token
/// coverage in mind. `targetTokenCount` is an independent estimate of how much
/// token mass the audio segment contains (usually the greedy token count for
/// the segment or proposed span); `candidateTokenCount` is repetitions × phrase
/// tokens for the selected hypothesis.
public struct CoverageMatchedLoopSelection: Equatable, Sendable {
    public let repetitionCount: Int
    public let logLikelihood: Double
    public let targetTokenCount: Int
    public let candidateTokenCount: Int
    public let tokenDelta: Int
    public let acousticBestCount: Int
    public let acousticBestLogLikelihood: Double

    public init(
        repetitionCount: Int,
        logLikelihood: Double,
        targetTokenCount: Int,
        candidateTokenCount: Int,
        acousticBestCount: Int,
        acousticBestLogLikelihood: Double
    ) {
        self.repetitionCount = repetitionCount
        self.logLikelihood = logLikelihood
        self.targetTokenCount = targetTokenCount
        self.candidateTokenCount = candidateTokenCount
        self.tokenDelta = candidateTokenCount - targetTokenCount
        self.acousticBestCount = acousticBestCount
        self.acousticBestLogLikelihood = acousticBestLogLikelihood
    }
}

/// Pure selection policy for coverage-aware acoustic comparisons. Exact
/// acoustic fit remains primary: counts outside `plausibilityWindow` of the
/// best exact score are rejected so token coverage cannot force an absurdly
/// overlong reading. Among the plausible counts, choose the one whose token
/// mass is closest to the independent target; ties use the better acoustic
/// score. This prevents short hypotheses from competing at a convenient
/// partial coverage while avoiding catastrophic overcounting when the greedy
/// token estimate is noisy.
public enum AcousticCoverageSelector {
    public static func select(
        scoresByCount: [Int: Double],
        phraseTokenCount: Int,
        targetTokenCount: Int,
        minRepetitions: Int = 1,
        plausibilityWindow: Double = 15
    ) -> CoverageMatchedLoopSelection? {
        guard phraseTokenCount > 0, plausibilityWindow >= 0 else { return nil }
        let eligible = scoresByCount.filter { count, score in
            count >= minRepetitions && score.isFinite
        }
        guard let acousticBest = eligible.max(by: { $0.value < $1.value }) else { return nil }
        let floor = acousticBest.value - plausibilityWindow
        let plausible = eligible.filter { $0.value >= floor }
        guard let selected = plausible.max(by: { lhs, rhs in
            let lhsMismatch = abs(lhs.key * phraseTokenCount - targetTokenCount)
            let rhsMismatch = abs(rhs.key * phraseTokenCount - targetTokenCount)
            if lhsMismatch != rhsMismatch { return lhsMismatch > rhsMismatch }
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key > rhs.key
        }) else { return nil }
        let candidateTokens = selected.key * phraseTokenCount
        return CoverageMatchedLoopSelection(
            repetitionCount: selected.key,
            logLikelihood: selected.value,
            targetTokenCount: targetTokenCount,
            candidateTokenCount: candidateTokens,
            acousticBestCount: acousticBest.key,
            acousticBestLogLikelihood: acousticBest.value
        )
    }
}

/// Surgical A-vs-B acoustic tie-breaker seam for FreeformDetectionPipeline.
///
/// Every call compares 2–5 concrete competing spaced-Arabic hypotheses over the
/// current segment audio — never against a blank-only silence null. Returning
/// nil (or an array with mismatched count) leaves text behavior unchanged.
public struct AcousticTieBreaker: Sendable {
    public typealias ScoreBatch = @Sendable (_ phrases: [String]) async -> [Double]?

    public enum DecisionKind: String, Equatable, Sendable {
        case absorptionBypass = "absorption-bypass"
        case prefixRecovery = "prefix-recovery"
        case superPhraseWin = "superphrase-win"
        case discoveryAttributed = "discovery-attributed"
    }

    public struct Decision: Equatable, Sendable {
        public let kind: DecisionKind
        public let winner: String
        public let loser: String
        public let margin: Double

        public init(kind: DecisionKind, winner: String, loser: String, margin: Double) {
            self.kind = kind
            self.winner = winner
            self.loser = loser
            self.margin = margin
        }
    }

    public let scoreCoverageMatched: ScoreBatch
    public let onDecision: (@Sendable (Decision) -> Void)?

    public init(
        scoreCoverageMatched: @escaping ScoreBatch,
        onDecision: (@Sendable (Decision) -> Void)? = nil
    ) {
        self.scoreCoverageMatched = scoreCoverageMatched
        self.onDecision = onDecision
    }
}
