import Accelerate
import CoreML
import Foundation
import DhikrCore

public struct TDTLoopViterbiScore: Equatable, Sendable {
    public let scoresByWrap: [Int: Double]
    public let bestWrap: Int
    public let bestScore: Double
    /// Forward-only diagnostic: total cyclic-grammar evidence grouped by the
    /// exact number of emitted loop tokens before exit. This makes short
    /// hypotheses inspectable at the same acoustic/token coverage as longer ones.
    public let scoresByEmission: [Int: Double]

    public init(
        scoresByWrap: [Int: Double],
        bestWrap: Int,
        bestScore: Double,
        scoresByEmission: [Int: Double] = [:]
    ) {
        self.scoresByWrap = scoresByWrap
        self.bestWrap = bestWrap
        self.bestScore = bestScore
        self.scoresByEmission = scoresByEmission
    }
}

/// Exact TDT acoustic scorer for arbitrary hypothesis text.
///
/// The predictor stays CoreML (the same manually unrolled LSTM contract as the
/// transcriber). The additive joiner is evaluated in batches with Accelerate:
/// logits = Linear(tanh(encoder + prediction)), followed by separate token and
/// duration log-softmaxes. This mirrors `eval/nawah-coreml/scripts/tdt_score.py`.
public final class NawahAcousticScorer: AcousticVerifier, @unchecked Sendable {
    public enum ScorerError: Error, CustomStringConvertible {
        case modelMissing(String)
        case invalidJoinerWeights
        case encoderShapeMismatch(expected: Int, actual: Int)
        case emptyTokenSequence

        public var description: String {
            switch self {
            case .modelMissing(let path): return "acoustic scorer model artifact missing in \(path)"
            case .invalidJoinerWeights: return "invalid nawah_joiner.bin"
            case .encoderShapeMismatch(let expected, let actual): return "encoder dimension \(actual), expected \(expected)"
            case .emptyTokenSequence: return "hypothesis text tokenized to an empty sequence"
            }
        }
    }

    private static let durations: [Int] = [0, 1, 2, 3, 4]
    private static let tokenVocabSize = 1024
    private static let jointOutputSize = 1029
    private static let jointDimension = 384
    private static let stateSize = 640

    private let tokenizer: NawahBPETokenizer
    private let decoder: MLModel
    private let joinerWeights: [Float]  // row-major [1029 x 384]
    private let joinerBias: [Float]     // [1029]

    private let targetsArr: MLMultiArray
    private let targetLenArr: MLMultiArray
    private let hInArr: MLMultiArray
    private let cInArr: MLMultiArray
    private let decoderIn: MLDictionaryFeatureProvider

    public init(modelsDir: URL, preferFP32Decoder: Bool = true) throws {
        func loadDecoder(_ name: String) throws -> MLModel? {
            let url = modelsDir.appendingPathComponent("\(name).mlmodelc")
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let config = MLModelConfiguration()
            config.computeUnits = .cpuOnly
            return try MLModel(contentsOf: url, configuration: config)
        }

        let preferred = preferFP32Decoder ? "Decoder_fp32" : "Decoder"
        let fallback = preferFP32Decoder ? "Decoder" : "Decoder_fp32"
        guard let loaded = try loadDecoder(preferred) ?? (try loadDecoder(fallback)) else {
            throw ScorerError.modelMissing(modelsDir.path)
        }
        decoder = loaded

        let tokenizerURL = modelsDir.appendingPathComponent("tokenizer_bpe1024.json")
        guard FileManager.default.fileExists(atPath: tokenizerURL.path) else {
            throw ScorerError.modelMissing(modelsDir.path)
        }
        tokenizer = try NawahBPETokenizer(fileURL: tokenizerURL)

        let weightsURL = modelsDir.appendingPathComponent("nawah_joiner.bin")
        guard let parsed = try Self.loadJoinerWeights(url: weightsURL) else {
            throw ScorerError.invalidJoinerWeights
        }
        joinerWeights = parsed.weights
        joinerBias = parsed.bias

        targetsArr = try MLMultiArray(shape: [1, 1], dataType: .int32)
        targetLenArr = try MLMultiArray(shape: [1], dataType: .int32)
        hInArr = try MLMultiArray(shape: [2, 1, 320], dataType: .float32)
        cInArr = try MLMultiArray(shape: [2, 1, 320], dataType: .float32)
        scorerIntPtr(targetLenArr)[0] = 1
        decoderIn = try MLDictionaryFeatureProvider(dictionary: [
            "targets": MLFeatureValue(multiArray: targetsArr),
            "target_length": MLFeatureValue(multiArray: targetLenArr),
            "h_in": MLFeatureValue(multiArray: hInArr),
            "c_in": MLFeatureValue(multiArray: cInArr),
        ])
    }

    /// Default location: models inside the app bundle Resources/Models.
    public static func bundled(preferFP32Decoder: Bool = true) throws -> NawahAcousticScorer {
        let dir = Bundle.main.resourceURL!.appendingPathComponent("Models")
        return try NawahAcousticScorer(modelsDir: dir, preferFP32Decoder: preferFP32Decoder)
    }

    public func tokenIDs(for text: String) -> [Int] {
        tokenizer.encode(acousticSurface(for: text))
    }

    /// Valid spoken surface for acoustic scoring: strip tashkeel/orthographic
    /// noise with the same Arabic normalization table as the text pipeline, but
    /// preserve word boundaries and conservatively repair false concatenations.
    /// Never score the compact matching key: BPE tokenization is whitespace-sensitive.
    public func acousticSurface(for text: String) -> String {
        // Unlike text matching, acoustic tokenization must not collapse hamza/letter
        // orthographies: they are distinct BPE inputs and the acoustic model itself
        // is the arbiter. Tashkeel is different — Nawah's BPE has no vocalized
        // Arabic pieces, so vocalized input otherwise degrades into <unk> tokens.
        let withoutTashkeel = text.replacingOccurrences(
            of: "[\u{0610}-\u{061A}\u{064B}-\u{065F}\u{0670}\u{06D6}-\u{06ED}\u{0640}]",
            with: "",
            options: .regularExpression
        )
        return tokenizer.respaceForAcousticScoring(withoutTashkeel)
    }

    public func logLikelihood(text: String, in transcription: SegmentTranscription) async throws -> Double {
        let ids = tokenIDs(for: text)
        return try exactLogLikelihood(tokenIDs: ids, in: transcription)
    }

    /// Score independent hypotheses concurrently. Predictor rollout is small and
    /// stateful, so it stays serial; the dominant batched joiner + forward lattice
    /// work is pure after that point and runs in parallel. This keeps the eval
    /// verifier within the Phase 1 latency budget without relaxing the exact math.
    public func logLikelihoods(texts: [String], in transcription: SegmentTranscription) async throws -> [Double] {
        struct Prepared {
            var index: Int
            var ids: [Int]
            var predictions: [[Float]]
        }
        var prepared: [Prepared] = []
        prepared.reserveCapacity(texts.count)
        for (index, text) in texts.enumerated() {
            let ids = tokenIDs(for: text)
            prepared.append(Prepared(index: index, ids: ids, predictions: try predictorOutputs(tokenIDs: ids)))
        }
        return try await withThrowingTaskGroup(of: (Int, Double).self) { group in
            for item in prepared {
                group.addTask {
                    let value = try self.exactPrefixLogLikelihoods(
                        tokenIDs: item.ids,
                        predictions: item.predictions,
                        in: transcription,
                        boundaryStride: max(1, item.ids.count),
                        maximumBoundary: 1
                    )[item.ids.isEmpty ? 0 : 1] ?? -.infinity
                    return (item.index, value)
                }
            }
            var scores = [Double](repeating: -.infinity, count: texts.count)
            for try await (index, value) in group {
                scores[index] = value
            }
            return scores
        }
    }

    public func bestLoopScore(
        phrase: String,
        in transcription: SegmentTranscription,
        minRepetitions: Int,
        maxRepetitions: Int
    ) async throws -> TDTLoopScore? {
        guard minRepetitions <= maxRepetitions, minRepetitions > 0 else { return nil }
        let scores = try exactLoopScores(phrase: phrase, in: transcription, maxRepetitions: maxRepetitions)
        guard let best = scores
            .filter({ $0.key >= minRepetitions && $0.key <= maxRepetitions })
            .max(by: { $0.value < $1.value }) else { return nil }
        return TDTLoopScore(repetitionCount: best.key, logLikelihood: best.value)
    }

    public func coverageMatchedLoopScore(
        phrase: String,
        in transcription: SegmentTranscription,
        targetTokenCount: Int,
        minRepetitions: Int,
        maxRepetitions: Int
    ) async throws -> CoverageMatchedLoopSelection? {
        let ids = tokenIDs(for: phrase)
        guard !ids.isEmpty else { return nil }
        let scores = try exactLoopScores(
            tokenIDs: ids,
            in: transcription,
            maxRepetitions: maxRepetitions
        )
        return AcousticCoverageSelector.select(
            scoresByCount: scores,
            phraseTokenCount: ids.count,
            targetTokenCount: targetTokenCount,
            minRepetitions: minRepetitions
        )
    }

    /// Batch coverage-matched log-likelihoods for competing spaced Arabic surfaces.
    /// Repetition ceilings scale dynamically from the segment's greedy token mass
    /// so short rapid adhkar (7–14 reps) and long phrases (1–3 reps) are both scored
    /// at matched coverage without a hardcoded cap.
    public func coverageMatchedLoopScoresBatch(
        phrases: [String],
        in transcription: SegmentTranscription
    ) async throws -> [Double] {
        let targetTokens = transcription.tokenIDs.count
        guard !phrases.isEmpty, targetTokens > 0 else { return [] }
        var validIndices: [Int] = []
        var validPhrases: [String] = []
        var validTokenCounts: [Int] = []
        var maxReps: [Int] = []
        for (index, phrase) in phrases.enumerated() {
            let count = tokenIDs(for: phrase).count
            guard count > 0 else { continue }
            let expected = max(1, Int((Double(targetTokens) / Double(count)).rounded(.up)))
            validIndices.append(index)
            validPhrases.append(phrase)
            validTokenCounts.append(count)
            maxReps.append(min(16, max(3, expected + 2)))
        }
        var results = [Double](repeating: -.infinity, count: phrases.count)
        guard !validPhrases.isEmpty else { return results }
        let batch = try await exactLoopScoresBatch(
            phrases: validPhrases,
            maxRepetitions: maxReps,
            in: transcription
        )
        for i in validIndices.indices {
            if let selection = AcousticCoverageSelector.select(
                scoresByCount: batch[i],
                phraseTokenCount: validTokenCounts[i],
                targetTokenCount: targetTokens
            ) {
                results[validIndices[i]] = selection.logLikelihood
            }
        }
        return results
    }

    /// Exact forward scores for every whole repetition count up to `maxRepetitions`.
    /// A phrase repeated N times is a strict prefix of the same phrase repeated
    /// max times, so one unrolled forward lattice yields all counts at once.
    /// This preserves the Python oracle semantics while avoiding one joiner pass
    /// per candidate count.
    public func exactLoopScores(
        phrase: String,
        in transcription: SegmentTranscription,
        maxRepetitions: Int
    ) throws -> [Int: Double] {
        try exactLoopScores(tokenIDs: tokenIDs(for: phrase), in: transcription, maxRepetitions: maxRepetitions)
    }

    /// Concurrent form of `exactLoopScores` for independent candidate phrases.
    /// Each candidate still uses one unrolled exact forward lattice up to its
    /// maximum count; only the pure joiner/lattice phase is parallelized.
    public func exactLoopScoresBatch(
        phrases: [String],
        maxRepetitions: [Int],
        in transcription: SegmentTranscription
    ) async throws -> [[Int: Double]] {
        struct Prepared {
            var index: Int
            var phraseIDs: [Int]
            var unrolledIDs: [Int]
            var predictions: [[Float]]
            var maxRepetitions: Int
        }
        var prepared: [Prepared] = []
        for (index, phrase) in phrases.enumerated() {
            let phraseIDs = tokenIDs(for: phrase)
            guard !phraseIDs.isEmpty else { throw ScorerError.emptyTokenSequence }
            let repetitions = maxRepetitions[index]
            var unrolled: [Int] = []
            unrolled.reserveCapacity(phraseIDs.count * repetitions)
            for _ in 0..<repetitions { unrolled.append(contentsOf: phraseIDs) }
            prepared.append(Prepared(
                index: index,
                phraseIDs: phraseIDs,
                unrolledIDs: unrolled,
                predictions: try predictorOutputs(tokenIDs: unrolled),
                maxRepetitions: repetitions
            ))
        }
        return try await withThrowingTaskGroup(of: (Int, [Int: Double]).self) { group in
            for item in prepared {
                group.addTask {
                    let value = try self.exactPrefixLogLikelihoods(
                        tokenIDs: item.unrolledIDs,
                        predictions: item.predictions,
                        in: transcription,
                        boundaryStride: item.phraseIDs.count,
                        maximumBoundary: item.maxRepetitions
                    )
                    return (item.index, value)
                }
            }
            var output = [[Int: Double]](repeating: [:], count: phrases.count)
            for try await (index, value) in group { output[index] = value }
            return output
        }
    }

    public func exactLoopScores(
        tokenIDs phraseIDs: [Int],
        in transcription: SegmentTranscription,
        maxRepetitions: Int
    ) throws -> [Int: Double] {
        guard !phraseIDs.isEmpty else { throw ScorerError.emptyTokenSequence }
        guard maxRepetitions > 0 else { return [:] }
        var unrolled: [Int] = []
        unrolled.reserveCapacity(phraseIDs.count * maxRepetitions)
        for _ in 0..<maxRepetitions { unrolled.append(contentsOf: phraseIDs) }
        return try exactPrefixLogLikelihoods(
            tokenIDs: unrolled,
            in: transcription,
            boundaryStride: phraseIDs.count,
            maximumBoundary: maxRepetitions
        )
    }

    /// Exact log P(text | encoder frames), summed over all TDT alignments.
    /// Blank transitions must advance time; a valid path ends on a blank landing
    /// at or beyond the final frame, exactly as in the Python oracle.
    public func exactLogLikelihood(tokenIDs ids: [Int], in transcription: SegmentTranscription) throws -> Double {
        guard transcription.encoderDimension == Self.jointDimension else {
            throw ScorerError.encoderShapeMismatch(expected: Self.jointDimension, actual: transcription.encoderDimension)
        }
        guard !ids.isEmpty else { throw ScorerError.emptyTokenSequence }
        let T = transcription.encoderFrameCount
        let U = ids.count
        guard T > 0 else { return -.infinity }

        let scores = try exactPrefixLogLikelihoods(
            tokenIDs: ids,
            in: transcription,
            boundaryStride: U,
            maximumBoundary: 1
        )
        return scores[1] ?? -.infinity
    }

    /// Forward pass that records valid blank termination at every token-count
    /// boundary multiple of `boundaryStride`. Boundary `n` means exactly
    /// `n * boundaryStride` tokens were emitted. The lattice itself is causal in
    /// the token sequence, so a boundary score is identical to running the
    /// forward pass for that prefix on its own.
    private func exactPrefixLogLikelihoods(
        tokenIDs ids: [Int],
        in transcription: SegmentTranscription,
        boundaryStride: Int,
        maximumBoundary: Int
    ) throws -> [Int: Double] {
        guard transcription.encoderDimension == Self.jointDimension else {
            throw ScorerError.encoderShapeMismatch(expected: Self.jointDimension, actual: transcription.encoderDimension)
        }
        guard !ids.isEmpty else { throw ScorerError.emptyTokenSequence }
        guard boundaryStride > 0, maximumBoundary > 0 else { return [:] }
        let T = transcription.encoderFrameCount
        guard T > 0 else { return [:] }

        let preds = try predictorOutputs(tokenIDs: ids)
        return try exactPrefixLogLikelihoods(
            tokenIDs: ids,
            predictions: preds,
            in: transcription,
            boundaryStride: boundaryStride,
            maximumBoundary: maximumBoundary
        )
    }

    private func exactPrefixLogLikelihoods(
        tokenIDs ids: [Int],
        predictions preds: [[Float]],
        in transcription: SegmentTranscription,
        boundaryStride: Int,
        maximumBoundary: Int
    ) throws -> [Int: Double] {
        let T = transcription.encoderFrameCount
        let U = ids.count
        let compressed = try jointLogProbabilities(
            encoderFrames: transcription.encoderFrames,
            frameCount: T,
            predictions: preds,
            targetTokenIDs: ids
        )

        var lattice = [Double](repeating: -.infinity, count: (T + 1) * (U + 1))
        func index(_ t: Int, _ u: Int) -> Int { t * (U + 1) + u }
        lattice[index(0, 0)] = 0
        var finals: [Int: Double] = [:]

        for t in 0..<T {
            for u in 0...U {
                let alpha = lattice[index(t, u)]
                guard alpha.isFinite else { continue }
                let compressedIndex = t * (U + 1) + u
                for (durationIndex, duration) in Self.durations.enumerated() {
                    if duration > 0 {
                        let nextT = t + duration
                        let blank = alpha
                            + compressed.blankLogProbs[compressedIndex]
                            + compressed.blankDurationLogProbs[compressedIndex * 5 + durationIndex]
                        if nextT < T {
                            let destination = index(nextT, u)
                            lattice[destination] = logAddExp(lattice[destination], blank)
                        } else if u % boundaryStride == 0 {
                            let boundary = u / boundaryStride
                            // Empty hypotheses are the acoustic null model: every
                            // frame is explained by blanks. They are measurement-only
                            // coverage baselines, not valid user-visible repetitions.
                            if (boundary > 0 || ids.isEmpty) && boundary <= maximumBoundary {
                                finals[boundary] = logAddExp(finals[boundary] ?? -.infinity, blank)
                            }
                        }
                    }
                    if u < U && t + duration < T {
                        let emit = alpha
                            + compressed.tokenLogProbs[compressedIndex]
                            + compressed.tokenDurationLogProbs[compressedIndex * 5 + durationIndex]
                        let destination = index(t + duration, u + 1)
                        lattice[destination] = logAddExp(lattice[destination], emit)
                    }
                }
            }
        }
        return finals
    }

    /// Best-single-path alignment for an exact token sequence. This intentionally
    /// uses the same transition contract as the exact forward scorer but keeps max
    /// and backpointers instead of summing over alignments.
    public func exactViterbiAlignment(tokenIDs ids: [Int], in transcription: SegmentTranscription) throws -> TDTExactAlignment {
        guard transcription.encoderDimension == Self.jointDimension else {
            throw ScorerError.encoderShapeMismatch(expected: Self.jointDimension, actual: transcription.encoderDimension)
        }
        guard !ids.isEmpty else { throw ScorerError.emptyTokenSequence }
        let T = transcription.encoderFrameCount
        let U = ids.count
        guard T > 0 else { return TDTExactAlignment(logLikelihood: -.infinity, tokens: []) }

        let preds = try predictorOutputs(tokenIDs: ids)
        let compressed = try jointLogProbabilities(
            encoderFrames: transcription.encoderFrames,
            frameCount: T,
            predictions: preds,
            targetTokenIDs: ids
        )

        let stateCount = (T + 1) * (U + 1)
        var lattice = [Double](repeating: -.infinity, count: stateCount)
        var parentT = [Int](repeating: -1, count: stateCount)
        var parentU = [Int](repeating: -1, count: stateCount)
        var parentToken = [Int](repeating: -1, count: stateCount)
        var parentDuration = [Int](repeating: 0, count: stateCount)
        func index(_ t: Int, _ u: Int) -> Int { t * (U + 1) + u }
        lattice[index(0, 0)] = 0
        var finalScore = -Double.infinity
        var finalT = -1

        for t in 0..<T {
            for u in 0...U {
                let alpha = lattice[index(t, u)]
                guard alpha.isFinite else { continue }
                let compressedIndex = t * (U + 1) + u
                for (durationIndex, duration) in Self.durations.enumerated() {
                    if duration > 0 {
                        let nextT = t + duration
                        let blank = alpha
                            + compressed.blankLogProbs[compressedIndex]
                            + compressed.blankDurationLogProbs[compressedIndex * 5 + durationIndex]
                        if nextT < T {
                            let destination = index(nextT, u)
                            if blank > lattice[destination] {
                                lattice[destination] = blank
                                parentT[destination] = t
                                parentU[destination] = u
                                parentToken[destination] = -1
                                parentDuration[destination] = duration
                            }
                        } else if u == U, blank > finalScore {
                            finalScore = blank
                            finalT = t
                        }
                    }
                    if u < U && t + duration < T {
                        let emit = alpha
                            + compressed.tokenLogProbs[compressedIndex]
                            + compressed.tokenDurationLogProbs[compressedIndex * 5 + durationIndex]
                        let destination = index(t + duration, u + 1)
                        if emit > lattice[destination] {
                            lattice[destination] = emit
                            parentT[destination] = t
                            parentU[destination] = u
                            parentToken[destination] = ids[u]
                            parentDuration[destination] = duration
                        }
                    }
                }
            }
        }

        guard finalT >= 0 else { return TDTExactAlignment(logLikelihood: finalScore, tokens: []) }
        var reversedTokens: [TDTTokenAlignment] = []
        var t = finalT
        var u = U
        while t != 0 || u != 0 {
            let state = index(t, u)
            let previousT = parentT[state]
            let previousU = parentU[state]
            guard previousT >= 0, previousU >= 0 else { break }
            if parentToken[state] >= 0 {
                reversedTokens.append(TDTTokenAlignment(
                    tokenID: parentToken[state],
                    startFrame: previousT,
                    duration: parentDuration[state]
                ))
            }
            t = previousT
            u = previousU
        }
        return TDTExactAlignment(logLikelihood: finalScore, tokens: reversedTokens.reversed())
    }

    /// Viterbi score of a cyclic token-loop grammar with free entry/exit at any
    /// token position. This is deliberately approximate in one way: predictor
    /// states are taken from the second canonical cycle and reused for later
    /// cycles, avoiding an explosion of decode/joiner work while preserving the
    /// periodic recurrence. Wrap counts are returned separately so cap-cut
    /// partial entries do not have to be forced into whole-text exact matches.
    public func loopViterbiScore(
        phrase: String,
        in transcription: SegmentTranscription,
        maxWraps: Int
    ) throws -> TDTLoopViterbiScore {
        let ids = tokenIDs(for: phrase)
        guard !ids.isEmpty else { throw ScorerError.emptyTokenSequence }
        guard transcription.encoderDimension == Self.jointDimension else {
            throw ScorerError.encoderShapeMismatch(expected: Self.jointDimension, actual: transcription.encoderDimension)
        }
        let T = transcription.encoderFrameCount
        let U = ids.count
        guard T > 0, U > 0, maxWraps > 0 else {
            return TDTLoopViterbiScore(scoresByWrap: [:], bestWrap: 0, bestScore: -.infinity)
        }

        // Warm the predictor through one cycle, then treat the second cycle as
        // the steady periodic predictor state. Index n in `predictions` is the
        // state before emitting sequence token n.
        let warmupIDs = ids + ids
        let warmupPredictions = try predictorOutputs(tokenIDs: warmupIDs)
        var periodicPredictions: [[Float]] = []
        periodicPredictions.reserveCapacity(U + 1)
        for position in 0..<U {
            periodicPredictions.append(warmupPredictions[U + position])
        }
        periodicPredictions.append(warmupPredictions[2 * U])

        let joint = try jointLogProbabilities(
            encoderFrames: transcription.encoderFrames,
            frameCount: T,
            predictions: periodicPredictions,
            targetTokenIDs: ids
        )

        let zeroCap = 10
        // `emitted` counts tokens since the freely chosen entry point. That is
        // what makes wrap counting well-defined for cap-cut partial entry: one
        // wrap means U emissions since entry, not merely crossing the canonical
        // token boundary once. The pair (position, emitted) implicitly retains
        // the entry position as (position - emitted) mod U without another loop
        // over hypotheses.
        let maximumEmitted = (maxWraps + 1) * U - 1
        let emittedStates = maximumEmitted + 1
        let stateCount = (T + 1) * (zeroCap + 1) * U * emittedStates
        var score = [Double](repeating: -.infinity, count: stateCount)
        func stateIndex(_ t: Int, _ zero: Int, _ position: Int, _ emitted: Int) -> Int {
            ((t * (zeroCap + 1) + zero) * U + position) * emittedStates + emitted
        }
        for entry in 0..<U {
            score[stateIndex(0, 0, entry, 0)] = 0
        }
        var finalByWrap = [Int: Double]()

        for t in 0..<T {
            for zero in 0...zeroCap {
                for position in 0..<U {
                    for emitted in 0...maximumEmitted {
                        let current = score[stateIndex(t, zero, position, emitted)]
                        guard current.isFinite else { continue }
                        let compressedIndex = t * (U + 1) + position

                        // Blank has to advance time. It may close the path by
                        // landing on or beyond the final frame.
                        for durationIndex in 1..<5 {
                            let duration = Self.durations[durationIndex]
                            let nextT = t + duration
                            let value = current
                                + joint.blankLogProbs[compressedIndex]
                                + joint.blankDurationLogProbs[compressedIndex * 5 + durationIndex]
                            if nextT < T {
                                let destination = stateIndex(nextT, 0, position, emitted)
                                score[destination] = max(score[destination], value)
                            } else {
                                let wraps = min(maxWraps, emitted / U)
                                finalByWrap[wraps] = max(finalByWrap[wraps] ?? -.infinity, value)
                            }
                        }

                        // Emit the current loop token. Duration zero cannot recurse
                        // indefinitely because the same-frame emission cap is part
                        // of the state; positive durations reset that cap.
                        guard emitted < maximumEmitted else { continue }
                        for durationIndex in 0..<5 {
                            let duration = Self.durations[durationIndex]
                            let nextT = t + duration
                            guard nextT < T else { continue }
                            let nextZero = duration == 0 ? zero + 1 : 0
                            guard nextZero <= zeroCap else { continue }
                            let nextPosition = (position + 1) % U
                            let value = current
                                + joint.tokenLogProbs[compressedIndex]
                                + joint.tokenDurationLogProbs[compressedIndex * 5 + durationIndex]
                            let destination = stateIndex(nextT, nextZero, nextPosition, emitted + 1)
                            score[destination] = max(score[destination], value)
                        }
                    }
                }
            }
        }

        let finite = finalByWrap.filter { $0.value.isFinite }
        guard let best = finite.max(by: { $0.value < $1.value }) else {
            return TDTLoopViterbiScore(scoresByWrap: finalByWrap, bestWrap: 0, bestScore: -.infinity)
        }
        return TDTLoopViterbiScore(scoresByWrap: finalByWrap, bestWrap: best.key, bestScore: best.value)
    }

    /// Forward (summed-over-alignments) score of the same cyclic loop grammar
    /// used by loopViterbiScore. Unlike the Viterbi score this is a proper
    /// whole-segment hypothesis score: every rotation/partial-entry alignment
    /// contributes evidence instead of only the single best path. Entry rotations
    /// are given a uniform prior so longer phrases do not win merely by having
    /// more possible rotations.
    public func loopForwardScore(
        phrase: String,
        in transcription: SegmentTranscription,
        maxWraps: Int
    ) throws -> TDTLoopViterbiScore {
        let ids = tokenIDs(for: phrase)
        guard !ids.isEmpty else { throw ScorerError.emptyTokenSequence }
        guard transcription.encoderDimension == Self.jointDimension else {
            throw ScorerError.encoderShapeMismatch(expected: Self.jointDimension, actual: transcription.encoderDimension)
        }
        let T = transcription.encoderFrameCount
        let U = ids.count
        guard T > 0, U > 0, maxWraps > 0 else {
            return TDTLoopViterbiScore(scoresByWrap: [:], bestWrap: 0, bestScore: -.infinity)
        }

        let warmupIDs = ids + ids
        let warmupPredictions = try predictorOutputs(tokenIDs: warmupIDs)
        var periodicPredictions: [[Float]] = []
        periodicPredictions.reserveCapacity(U + 1)
        for position in 0..<U {
            periodicPredictions.append(warmupPredictions[U + position])
        }
        periodicPredictions.append(warmupPredictions[2 * U])

        let joint = try jointLogProbabilities(
            encoderFrames: transcription.encoderFrames,
            frameCount: T,
            predictions: periodicPredictions,
            targetTokenIDs: ids
        )

        let zeroCap = 10
        let maximumEmitted = (maxWraps + 1) * U - 1
        let emittedStates = maximumEmitted + 1
        let stateCount = (T + 1) * (zeroCap + 1) * U * emittedStates
        var score = [Double](repeating: -.infinity, count: stateCount)
        func stateIndex(_ t: Int, _ zero: Int, _ position: Int, _ emitted: Int) -> Int {
            ((t * (zeroCap + 1) + zero) * U + position) * emittedStates + emitted
        }
        let entryLogPrior = -log(Double(U))
        for entry in 0..<U {
            score[stateIndex(0, 0, entry, 0)] = entryLogPrior
        }
        var finalByWrap = [Int: Double]()
        var finalByEmission = [Int: Double]()

        for t in 0..<T {
            for zero in 0...zeroCap {
                for position in 0..<U {
                    for emitted in 0...maximumEmitted {
                        let current = score[stateIndex(t, zero, position, emitted)]
                        guard current.isFinite else { continue }
                        let compressedIndex = t * (U + 1) + position

                        for durationIndex in 1..<5 {
                            let duration = Self.durations[durationIndex]
                            let nextT = t + duration
                            let value = current
                                + joint.blankLogProbs[compressedIndex]
                                + joint.blankDurationLogProbs[compressedIndex * 5 + durationIndex]
                            if nextT < T {
                                let destination = stateIndex(nextT, 0, position, emitted)
                                score[destination] = logAddExp(score[destination], value)
                            } else {
                                let wraps = min(maxWraps, emitted / U)
                                finalByWrap[wraps] = logAddExp(finalByWrap[wraps] ?? -.infinity, value)
                                finalByEmission[emitted] = logAddExp(finalByEmission[emitted] ?? -.infinity, value)
                            }
                        }

                        guard emitted < maximumEmitted else { continue }
                        for durationIndex in 0..<5 {
                            let duration = Self.durations[durationIndex]
                            let nextT = t + duration
                            guard nextT < T else { continue }
                            let nextZero = duration == 0 ? zero + 1 : 0
                            guard nextZero <= zeroCap else { continue }
                            let nextPosition = (position + 1) % U
                            let value = current
                                + joint.tokenLogProbs[compressedIndex]
                                + joint.tokenDurationLogProbs[compressedIndex * 5 + durationIndex]
                            let destination = stateIndex(nextT, nextZero, nextPosition, emitted + 1)
                            score[destination] = logAddExp(score[destination], value)
                        }
                    }
                }
            }
        }

        let finite = finalByWrap.filter { $0.value.isFinite }
        guard let best = finite.max(by: { $0.value < $1.value }) else {
            return TDTLoopViterbiScore(scoresByWrap: finalByWrap, bestWrap: 0, bestScore: -.infinity)
        }
        return TDTLoopViterbiScore(
            scoresByWrap: finalByWrap,
            bestWrap: best.key,
            bestScore: best.value,
            scoresByEmission: finalByEmission
        )
    }

    private struct DecoderStepOutput {
        var prediction: [Float]
        var h: [Float]
        var c: [Float]
    }

    private func predictorOutputs(tokenIDs ids: [Int]) throws -> [[Float]] {
        var h = [Float](repeating: 0, count: Self.stateSize)
        var c = [Float](repeating: 0, count: Self.stateSize)
        var outputs: [[Float]] = []
        outputs.reserveCapacity(ids.count + 1)

        var step = try decoderStep(token: 0, h: h, c: c)
        outputs.append(step.prediction)
        h = step.h
        c = step.c
        for id in ids {
            step = try decoderStep(token: Int32(id), h: h, c: c)
            outputs.append(step.prediction)
            h = step.h
            c = step.c
        }
        return outputs
    }

    private func decoderStep(token: Int32, h: [Float], c: [Float]) throws -> DecoderStepOutput {
        scorerIntPtr(targetsArr)[0] = token
        let hInput = scorerFloatPtr(hInArr)
        let cInput = scorerFloatPtr(cInArr)
        h.withUnsafeBufferPointer { hInput.update(from: $0.baseAddress!, count: Self.stateSize) }
        c.withUnsafeBufferPointer { cInput.update(from: $0.baseAddress!, count: Self.stateSize) }

        return try autoreleasepool {
            let out = try decoder.prediction(from: decoderIn)
            let predArr = out.featureValue(for: "decoder")!.multiArrayValue!
            let hArr = out.featureValue(for: "h_out")!.multiArrayValue!
            let cArr = out.featureValue(for: "c_out")!.multiArrayValue!
            return DecoderStepOutput(
                prediction: copyPrediction(predArr),
                h: copyState(hArr),
                c: copyState(cArr)
            )
        }
    }

    private struct CompressedJointLogProbs {
        var blankLogProbs: [Double]
        var blankDurationLogProbs: [Double]
        var tokenLogProbs: [Double]
        var tokenDurationLogProbs: [Double]
    }

    private func jointLogProbabilities(
        encoderFrames: [Float],
        frameCount T: Int,
        predictions: [[Float]],
        targetTokenIDs ids: [Int]
    ) throws -> CompressedJointLogProbs {
        let U = ids.count
        let states = T * (U + 1)
        var blankLogProbs = [Double](repeating: 0, count: states)
        var tokenLogProbs = [Double](repeating: 0, count: states)
        var blankDurationLogProbs = [Double](repeating: 0, count: states * 5)
        var tokenDurationLogProbs = [Double](repeating: 0, count: states * 5)

        var z = [Float](repeating: 0, count: T * Self.jointDimension)
        var logits = [Float](repeating: 0, count: T * Self.jointOutputSize)
        var expWorkspace = [Float](repeating: 0, count: Self.jointOutputSize)

        for (u, prediction) in predictions.enumerated() {
            z.withUnsafeMutableBufferPointer { zPtr in
                encoderFrames.withUnsafeBufferPointer { encoderPtr in
                    prediction.withUnsafeBufferPointer { predictionPtr in
                        for t in 0..<T {
                            let offset = t * Self.jointDimension
                            vDSP_vadd(
                                encoderPtr.baseAddress! + offset, 1,
                                predictionPtr.baseAddress!, 1,
                                zPtr.baseAddress! + offset, 1,
                                vDSP_Length(Self.jointDimension)
                            )
                        }
                    }
                }
                var zCount = Int32(T * Self.jointDimension)
                vvtanhf(zPtr.baseAddress!, zPtr.baseAddress!, &zCount)

                logits.withUnsafeMutableBufferPointer { logitsPtr in
                    joinerWeights.withUnsafeBufferPointer { wPtr in
                        cblas_sgemm(
                            CblasRowMajor,
                            CblasNoTrans,
                            CblasTrans,
                            Int32(T),
                            Int32(Self.jointOutputSize),
                            Int32(Self.jointDimension),
                            1.0,
                            zPtr.baseAddress,
                            Int32(Self.jointDimension),
                            wPtr.baseAddress,
                            Int32(Self.jointDimension),
                            0.0,
                            logitsPtr.baseAddress,
                            Int32(Self.jointOutputSize)
                        )
                    }

                    joinerBias.withUnsafeBufferPointer { biasPtr in
                        expWorkspace.withUnsafeMutableBufferPointer { workspacePtr in
                            let targetID = u < U ? ids[u] : 0
                            for t in 0..<T {
                                let row = t * Self.jointOutputSize
                                let rowPointer = logitsPtr.baseAddress! + row
                                vDSP_vadd(
                                    rowPointer, 1,
                                    biasPtr.baseAddress!, 1,
                                    rowPointer, 1,
                                    vDSP_Length(Self.jointOutputSize)
                                )

                                var tokenMax: Float = 0
                                vDSP_maxv(rowPointer, 1, &tokenMax, vDSP_Length(Self.tokenVocabSize))
                                var negativeTokenMax = -tokenMax
                                vDSP_vsadd(
                                    rowPointer, 1,
                                    &negativeTokenMax,
                                    workspacePtr.baseAddress!, 1,
                                    vDSP_Length(Self.tokenVocabSize)
                                )
                                var tokenCount = Int32(Self.tokenVocabSize)
                                vvexpf(workspacePtr.baseAddress!, workspacePtr.baseAddress!, &tokenCount)
                                var tokenSum: Float = 0
                                vDSP_sve(workspacePtr.baseAddress!, 1, &tokenSum, vDSP_Length(Self.tokenVocabSize))
                                let tokenLogZ = Double(tokenMax) + log(Double(tokenSum))

                                let durationPointer = rowPointer + Self.tokenVocabSize
                                var durationMax: Float = 0
                                vDSP_maxv(durationPointer, 1, &durationMax, vDSP_Length(5))
                                var negativeDurationMax = -durationMax
                                vDSP_vsadd(
                                    durationPointer, 1,
                                    &negativeDurationMax,
                                    workspacePtr.baseAddress!, 1,
                                    vDSP_Length(5)
                                )
                                var durationCount = Int32(5)
                                vvexpf(workspacePtr.baseAddress!, workspacePtr.baseAddress!, &durationCount)
                                var durationSum: Float = 0
                                vDSP_sve(workspacePtr.baseAddress!, 1, &durationSum, vDSP_Length(5))
                                let durationLogZ = Double(durationMax) + log(Double(durationSum))

                                let compressedIndex = t * (U + 1) + u
                                blankLogProbs[compressedIndex] = Double(rowPointer[0]) - tokenLogZ
                                tokenLogProbs[compressedIndex] = Double(rowPointer[targetID]) - tokenLogZ
                                for durationIndex in 0..<5 {
                                    let value = Double(durationPointer[durationIndex]) - durationLogZ
                                    blankDurationLogProbs[compressedIndex * 5 + durationIndex] = value
                                    tokenDurationLogProbs[compressedIndex * 5 + durationIndex] = value
                                }
                            }
                        }
                    }
                }
            }
        }

        return CompressedJointLogProbs(
            blankLogProbs: blankLogProbs,
            blankDurationLogProbs: blankDurationLogProbs,
            tokenLogProbs: tokenLogProbs,
            tokenDurationLogProbs: tokenDurationLogProbs
        )
    }

    private static func loadJoinerWeights(url: URL) throws -> (weights: [Float], bias: [Float])? {
        let data = try Data(contentsOf: url)
        let expectedFloats = Self.jointOutputSize * Self.jointDimension + Self.jointOutputSize
        guard data.count == 8 + 8 + expectedFloats * 4,
              data.prefix(8).elementsEqual(Array("NWJOIN01".utf8)) else { return nil }
        let rows = data.withUnsafeBytes { $0.load(fromByteOffset: 8, as: UInt32.self) }
        let cols = data.withUnsafeBytes { $0.load(fromByteOffset: 12, as: UInt32.self) }
        guard rows == Self.jointOutputSize, cols == Self.jointDimension else { return nil }
        var values = [Float](repeating: 0, count: expectedFloats)
        values.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                destination.copyMemory(from: UnsafeRawBufferPointer(rebasing: source[16..<data.count]))
            }
        }
        return (
            weights: Array(values[0..<(Self.jointOutputSize * Self.jointDimension)]),
            bias: Array(values[(Self.jointOutputSize * Self.jointDimension)..<expectedFloats])
        )
    }
}

private func logAddExp(_ lhs: Double, _ rhs: Double) -> Double {
    if lhs == -.infinity { return rhs }
    if rhs == -.infinity { return lhs }
    let hi = max(lhs, rhs)
    let lo = min(lhs, rhs)
    return hi + log1p(exp(lo - hi))
}

private func scorerFloatPtr(_ arr: MLMultiArray) -> UnsafeMutablePointer<Float> {
    arr.dataPointer.bindMemory(to: Float.self, capacity: arr.count)
}

private func scorerIntPtr(_ arr: MLMultiArray) -> UnsafeMutablePointer<Int32> {
    arr.dataPointer.bindMemory(to: Int32.self, capacity: arr.count)
}

private func copyPrediction(_ arr: MLMultiArray) -> [Float] {
    let pointer = arr.dataPointer.bindMemory(to: Float.self, capacity: arr.count)
    let stride = arr.strides[1].intValue
    return (0..<384).map { pointer[$0 * stride] }
}

private func copyState(_ arr: MLMultiArray) -> [Float] {
    let pointer = arr.dataPointer.bindMemory(to: Float.self, capacity: arr.count)
    let layerStride = arr.strides[0].intValue
    let channelStride = arr.strides[2].intValue
    var out = [Float](repeating: 0, count: 640)
    for layer in 0..<2 {
        for channel in 0..<320 {
            out[layer * 320 + channel] = pointer[layer * layerStride + channel * channelStride]
        }
    }
    return out
}
