// Eval-only end-to-end acoustic scoring: WAV sample range → live-style AGC →
// detailed CoreML transcription → exact/loop TDT scores. Prints one JSON object
// per case so Python can compare decisions without changing pipeline behavior.
import Foundation

struct CasesFile: Decodable {
    struct LoopSpec: Decodable {
        let name: String
        let phrase: String
        let maxWraps: Int
    }
    struct TextSpec: Decodable {
        let name: String
        let text: String
    }
    struct Case: Decodable {
        let name: String
        let wav: String
        let start: Int
        let end: Int
        let loops: [LoopSpec]?
        let texts: [TextSpec]?
    }
    let modelsDir: String
    let cases: [Case]
}

struct JSONObject {
    static func string(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}

func loadWav16k(_ path: String) throws -> [Float] {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    var offset = 12
    var sampleRate: UInt32 = 0
    var dataRange: Range<Int>?
    var bits: UInt16 = 0
    var format: UInt16 = 0
    while offset + 8 <= data.count {
        let chunkSize = Int(UInt32(data[offset + 4]) | UInt32(data[offset + 5]) << 8 | UInt32(data[offset + 6]) << 16 | UInt32(data[offset + 7]) << 24)
        let id4 = data[offset..<(offset + 4)]
        if id4.elementsEqual([0x66, 0x6D, 0x74, 0x20]) {
            format = UInt16(data[offset + 8]) | UInt16(data[offset + 9]) << 8
            sampleRate = UInt32(data[offset + 12]) | UInt32(data[offset + 13]) << 8 | UInt32(data[offset + 14]) << 16 | UInt32(data[offset + 15]) << 24
            bits = UInt16(data[offset + 22]) | UInt16(data[offset + 23]) << 8
        } else if id4.elementsEqual([0x64, 0x61, 0x74, 0x61]) {
            dataRange = (offset + 8)..<min(offset + 8 + chunkSize, data.count)
        }
        offset += 8 + chunkSize + (chunkSize & 1)
    }
    guard sampleRate == 16000, let range = dataRange else { throw NSError(domain: "wav", code: 1) }
    if format == 1 && bits == 16 {
        let count = (range.upperBound - range.lowerBound) / 2
        var output = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            let pointer = raw.baseAddress!.advanced(by: range.lowerBound).bindMemory(to: Int16.self, capacity: count)
            for index in 0..<count { output[index] = Float(pointer[index]) / 32768 }
        }
        return output
    }
    if format == 3 && bits == 32 {
        let count = (range.upperBound - range.lowerBound) / 4
        var output = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            output.withUnsafeMutableBytes { destination in
                destination.copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[range.lowerBound..<(range.lowerBound + count * 4)]))
            }
        }
        return output
    }
    throw NSError(domain: "wav-format", code: 2)
}

func agcProcessed(_ samples: [Float]) -> [Float] {
    var agc = AutomaticGainControl()
    var output: [Float] = []
    output.reserveCapacity(samples.count)
    var index = 0
    while index < samples.count {
        let end = min(samples.count, index + 512)
        output.append(contentsOf: agc.process(frame: Array(samples[index..<end])))
        index = end
    }
    return output
}

@main struct AcousticSegmentEval {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            print("usage: acoustic_segment_eval <cases.json>")
            return
        }
        let file = try JSONDecoder().decode(CasesFile.self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
        let transcriber = try NawahCoreMLTranscriber(modelsDir: URL(fileURLWithPath: file.modelsDir))
        let scorer = try NawahAcousticScorer(modelsDir: URL(fileURLWithPath: file.modelsDir), preferFP32Decoder: true)
        var wavCache: [String: [Float]] = [:]

        for testCase in file.cases {
            let wavPath = (testCase.wav as NSString).expandingTildeInPath
            let raw: [Float]
            if let cached = wavCache[wavPath] {
                raw = cached
            } else {
                raw = agcProcessed(try loadWav16k(wavPath))
                wavCache[wavPath] = raw
            }
            guard testCase.start >= 0, testCase.end <= raw.count, testCase.start < testCase.end else {
                print(JSONObject.string(["name": testCase.name, "error": "invalid range"]))
                continue
            }
            let segment = Array(raw[testCase.start..<testCase.end])
            let detail = try await transcriber.transcribeDetailed(samples: segment)
            var object: [String: Any] = [
                "name": testCase.name,
                "transcript": detail.text,
                "token_count": detail.tokenIDs.count,
                "encoder_frames": detail.encoderFrameCount,
                "emission_frames": detail.emissionFrames,
            ]
            var textScores: [String: Any] = [:]
            for hypothesis in testCase.texts ?? [] {
                let started = Date()
                let score = try await scorer.logLikelihood(text: hypothesis.text, in: detail)
                textScores[hypothesis.name] = [
                    "score": score,
                    "milliseconds": Date().timeIntervalSince(started) * 1000,
                ]
            }
            var loopScores: [String: Any] = [:]
            for hypothesis in testCase.loops ?? [] {
                let started = Date()
                let score = try scorer.loopViterbiScore(phrase: hypothesis.phrase, in: detail, maxWraps: hypothesis.maxWraps)
                loopScores[hypothesis.name] = [
                    "best_wrap": score.bestWrap,
                    "best_score": score.bestScore,
                    "scores_by_wrap": score.scoresByWrap.reduce(into: [String: Double]()) { $0[String($1.key)] = $1.value },
                    "milliseconds": Date().timeIntervalSince(started) * 1000,
                ]
            }
            object["texts"] = textScores
            object["loops"] = loopScores
            print(JSONObject.string(object))
        }
    }
}
