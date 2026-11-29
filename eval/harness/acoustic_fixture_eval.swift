// Numerical parity check for the Swift TDT acoustic scorer against the Python oracle.
import Foundation

struct Fixture: Decodable {
    struct Hypothesis: Decodable {
        let name: String
        let text: String
        let token_ids: [Int]
        let python_loglik: Double
        let python_delta_vs_greedy: Double
    }
    let greedy_text: String
    let encoder_bin: String
    let encoder_frame_count: Int
    let encoder_dimension: Int
    let hypotheses: [Hypothesis]
}

@main struct AcousticFixtureEval {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count >= 3 else {
            print("usage: acoustic_fixture_eval <fixture.json> <modelsDir> [tolerance]")
            return
        }
        let fixtureURL = URL(fileURLWithPath: args[1])
        let modelsDir = URL(fileURLWithPath: args[2])
        let tolerance = args.count > 3 ? Double(args[3]) ?? 0.25 : 0.25
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: fixtureURL))
        let binURL = fixtureURL.deletingLastPathComponent().appendingPathComponent(fixture.encoder_bin)
        let bytes = try Data(contentsOf: binURL)
        let count = fixture.encoder_frame_count * fixture.encoder_dimension
        guard bytes.count == count * 4 else { throw NSError(domain: "fixture", code: 1) }
        var frames = [Float](repeating: 0, count: count)
        frames.withUnsafeMutableBytes { dst in
            bytes.withUnsafeBytes { src in dst.copyMemory(from: src) }
        }
        let transcription = SegmentTranscription(
            text: fixture.greedy_text,
            tokenIDs: [],
            emissionFrames: [],
            encoderFrames: frames,
            encoderFrameCount: fixture.encoder_frame_count,
            encoderDimension: fixture.encoder_dimension
        )
        let scorer = try NawahAcousticScorer(modelsDir: modelsDir, preferFP32Decoder: true)
        var failures = 0
        print("fixture greedy: \(fixture.greedy_text)")
        for hypothesis in fixture.hypotheses {
            let ids = scorer.tokenIDs(for: hypothesis.text)
            let tokenizerOK = ids == hypothesis.token_ids
            let start = Date()
            let actual = try await scorer.logLikelihood(text: hypothesis.text, in: transcription)
            let elapsed = Date().timeIntervalSince(start)
            let error = actual - hypothesis.python_loglik
            let pass = tokenizerOK && abs(error) <= tolerance
            if !pass { failures += 1 }
            print("\(hypothesis.name): swift=\(String(format: "%.6f", actual)) python=\(String(format: "%.6f", hypothesis.python_loglik)) err=\(String(format: "%+.6f", error)) tokens=\(tokenizerOK ? "ok" : "MISMATCH") time=\(String(format: "%.1f", elapsed * 1000))ms \(pass ? "PASS" : "FAIL")")
            if !tokenizerOK { print("  swift ids=\(ids)\n  python ids=\(hypothesis.token_ids)") }
        }
        for (name, phrase) in [
            ("full-custom", "استغفر الله العظيم ان الله غفور رحيم"),
            ("false-rotation", "غفور استغفر الله العظيم الا الله"),
            ("subhanallah", "سبحان الله"),
        ] {
            let start = Date()
            let loop = try scorer.loopViterbiScore(phrase: phrase, in: transcription, maxWraps: 4)
            let elapsed = Date().timeIntervalSince(start)
            let breakdown = loop.scoresByWrap.keys.sorted().map { "\($0):\(String(format: "%.1f", loop.scoresByWrap[$0] ?? 0))" }.joined(separator: " ")
            print("loop \(name): bestWrap=\(loop.bestWrap) best=\(String(format: "%.2f", loop.bestScore)) [\(breakdown)] time=\(String(format: "%.1f", elapsed * 1000))ms")
        }
        let alignment = try scorer.exactViterbiAlignment(tokenIDs: scorer.tokenIDs(for: "استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم"), in: transcription)
        print("alignment full-custom-x2: tokens=\(alignment.tokens.count) span=\(alignment.frameSpan?.lowerBound ?? -1)-\(alignment.frameSpan?.upperBound ?? -1) coverage=\(alignment.positiveDurationCoverage) viterbi=\(String(format: "%.2f", alignment.logLikelihood)) frames=\(alignment.tokens.map(\.startFrame))")

        let surfaceCases: [(input: String, expected: String)] = [
            ("استغفرالله العظيم ان الله غفور رحيم", "استغفر الله العظيم ان الله غفور رحيم"),
            ("اللهم صلِّ على سيدنا محمد", "اللهم صل على سيدنا محمد"),
            ("أستغفر الله", "أستغفر الله"),
            ("لا إله إلا الله", "لا إله إلا الله"),
        ]
        for test in surfaceCases {
            let actual = scorer.acousticSurface(for: test.input)
            let pass = actual == test.expected
            if !pass { failures += 1 }
            print("surface \(test.input) => \(actual) \(pass ? "PASS" : "FAIL expected=\(test.expected)")")
        }
        print(failures == 0 ? "ACOUSTIC_FIXTURE PASS tolerance=\(tolerance)" : "ACOUSTIC_FIXTURE FAIL failures=\(failures)")
        if failures > 0 { throw NSError(domain: "acoustic-fixture", code: 1) }
    }
}
