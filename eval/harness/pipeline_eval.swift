// End-to-end pipeline validation: WAV → chunker → VAD → segmenter → CoreML transcriber → matcher → count.
// Validates everything except the microphone itself. The harness now replays the
// live-count design too: droppable partial inference is scheduled on the same
// virtual audio clock, serialized behind final inference using measured inference time.
import Foundation
import CoreML

// compiled together with: Sources/DhikrCore/*.swift Sources/DhikrApp/NawahCoreMLTranscriber.swift eval/nawah-coreml/swift-cli/loadwav (inlined below)

func loadWav16k(_ path: String) throws -> [Float] {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    var offset = 12
    var sampleRate: UInt32 = 0
    var dataRange: Range<Int>?
    var bits: UInt16 = 0
    var fmt: UInt16 = 0
    while offset + 8 <= data.count {
        let chunkSize = Int(UInt32(data[offset+4]) | UInt32(data[offset+5])<<8 | UInt32(data[offset+6])<<16 | UInt32(data[offset+7])<<24)
        let id4 = data[offset..<offset+4]
        if id4.elementsEqual([0x66,0x6D,0x74,0x20]) {
            fmt = UInt16(data[offset+8]) | UInt16(data[offset+9])<<8
            sampleRate = UInt32(data[offset+12]) | UInt32(data[offset+13])<<8 | UInt32(data[offset+14])<<16 | UInt32(data[offset+15])<<24
            bits = UInt16(data[offset+22]) | UInt16(data[offset+23])<<8
        } else if id4.elementsEqual([0x64,0x61,0x74,0x61]) {
            dataRange = (offset+8)..<min(offset+8+chunkSize, data.count)
        }
        offset += 8 + chunkSize + (chunkSize & 1)
    }
    guard sampleRate == 16000, let range = dataRange else { throw NSError(domain: "wav", code: 1) }
    var frames: [Float]
    if fmt == 1 && bits == 16 {
        let n = (range.upperBound - range.lowerBound) / 2
        frames = [Float](repeating: 0, count: n)
        data.withUnsafeBytes { raw in
            let p = raw.baseAddress!.advanced(by: range.lowerBound).bindMemory(to: Int16.self, capacity: n)
            for i in 0..<n { frames[i] = Float(p[i]) / 32768.0 }
        }
    } else { throw NSError(domain: "wav fmt", code: 2) }
    return frames
}

struct SimEvent {
    enum Kind {
        case speechStarted
        case speechEnded
        case segmentRebased
        case finalTranscript
        case partialTranscript
    }
    let time: Double
    let sequence: Int
    let kind: Kind
    let segmentID: Int
    let text: String
}

func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    if sorted.count % 2 == 1 { return sorted[sorted.count / 2] }
    return (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
}

func percentile(_ values: [Double], _ p: Double) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let index = Int((Double(sorted.count - 1) * p).rounded(.up))
    return sorted[max(0, min(sorted.count - 1, index))]
}

func loadRepetitionEndTimes(_ path: String) throws -> [Double] {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    return (obj?["repetitionEndTimes"] as? [NSNumber])?.map(\.doubleValue) ?? []
}

func printFreeformSummary(
    blocks: [FreeformSessionEngine.Block],
    totals: [String: Int],
    discoveries: [DiscoveredPattern],
    finalLabels: [String: String]
) {
    for block in blocks {
        print("BLOCK: \(block.dhikrId) count=\(block.count)")
    }
    for discovery in discoveries where finalLabels[discovery.id] != nil {
        let count = totals[discovery.id] ?? discovery.occurrences.count
        let arabic = finalLabels[discovery.id] ?? discovery.arabic
        print("DISCOVERED: \(discovery.id) count=\(count) arabic=\(arabic)")
    }
    print("BLOCKS_TOTAL: \(blocks.count)")
    let totalsLine = totals.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
    print("TOTALS: \(totalsLine)")
}

@main struct PipelineEval {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count >= 3 else {
            print("usage: pipeline_eval <wav> <dhikrId> [expected] [repetition-times.json]")
            return
        }
        let samples = try loadWav16k(args[1])
        let dhikrId = args[2]
        let expected = args.count > 3 ? Int(args[3]) : nil
        let repetitionTimesPath = args.count > 4 ? args[4] : nil

        let dhikr = DhikrLibrary.dhikr(dhikrId) ?? DhikrLibrary.adhkar[0]
        if dhikrId != "freeform", DhikrLibrary.dhikr(dhikrId) == nil {
            print("unknown dhikr \(dhikrId)"); return
        }
        let freeformMode = dhikrId == "freeform"

        let transcriber = try NawahCoreMLTranscriber(modelsDir: URL(fileURLWithPath: "eval/nawah-coreml/build/compiled"))

        var chunker = FrameChunker()
        var cfg = SpeechSegmenter.Config()
        cfg.maxSegmentMs = 14000
        cfg.hangoverMs = 800
        cfg.threshold = 0.3
        var segmenter = SpeechSegmenter(config: cfg)

        // Default is the live pipeline: AGC → Silero VAD. Environment switches
        // exist only for controlled before/after ablations:
        //   PIPELINE_AGC=0       bypass gain normalization
        //   PIPELINE_VAD=energy  use the old energy VAD
        //   PIPELINE_PARTIALS=0  disable live partial transcription
        //   PIPELINE_OPENSET=0   closed-set freeform baseline for ablation
        let environment = ProcessInfo.processInfo.environment
        let useAGC = environment["PIPELINE_AGC"] != "0"
        let useEnergyVAD = environment["PIPELINE_VAD"] == "energy"
        let usePartials = environment["PIPELINE_PARTIALS"] != "0"
        let openSetEnabled = environment["PIPELINE_OPENSET"] != "0"
        let vad: VADScoring
        if useEnergyVAD {
            vad = EnergyVAD()
        } else {
            vad = try SileroVAD(modelsDir: URL(fileURLWithPath: "eval/silero-coreml/build/compiled"))
        }
        var agc = AutomaticGainControl()
        let openSetStatus = freeformMode ? (openSetEnabled ? "on" : "off") : "n/a"
        let includeUserLibrary = environment["PIPELINE_USER_LIBRARY"] == "1"
        print("pipeline: vad=\(useEnergyVAD ? "energy" : "silero") agc=\(useAGC ? "on" : "off") partials=\(usePartials ? "on" : "off") openset=\(openSetStatus) userLibrary=\(includeUserLibrary ? "on" : "off")")

        var events: [SimEvent] = []
        var sequence = 0
        var inferenceQueueEnd = 0.0  // virtual audio-clock seconds when serialized inference drains
        var partialPasses = 0
        var finalPasses = 0
        var inferenceSeconds = 0.0

        func appendEvent(_ time: Double, _ kind: SimEvent.Kind, segmentID: Int, text: String = "") {
            sequence += 1
            events.append(SimEvent(time: time, sequence: sequence, kind: kind, segmentID: segmentID, text: text))
        }

        func submitInference(samples: [Float], segmentID: Int, partial: Bool, createdAt: Double) async throws {
            let wallStart = Date()
            let text = try await transcriber.transcribe(samples: samples)
            let duration = Date().timeIntervalSince(wallStart)
            inferenceSeconds += duration
            let start = max(createdAt, inferenceQueueEnd)
            let end = start + duration
            inferenceQueueEnd = end
            if partial {
                partialPasses += 1
                appendEvent(end, .partialTranscript, segmentID: segmentID, text: text)
            } else {
                finalPasses += 1
                appendEvent(end, .finalTranscript, segmentID: segmentID, text: text)
                print("seg\(finalPasses - 1) final@\(String(format: "%.2f", end))s (infer \(String(format: "%.2f", duration))s): \(text)")
            }
        }

        var scheduler = PartialTranscriptionScheduler(intervalFrames: 31, minimumVoicedFrames: 31)
        let partialSafetyTailMs = 400
        let partialMinimumSnapshotSamples = 16000
        var lastEmittedSegmentID: Int?
        var continuationSegmentIDs = Set<Int>()
        var forcedCapPrefixSegmentIDs = Set<Int>()

        func handleSegmenterOutput(_ output: SpeechSegmenter.Output, at time: Double) async throws {
            switch output {
            case .speechStarted(segmentID: let segmentID):
                appendEvent(time, .speechStarted, segmentID: segmentID)
            case .speechEnded(segmentID: let segmentID):
                appendEvent(time, .speechEnded, segmentID: segmentID)
                lastEmittedSegmentID = nil
            case .segmentRebased(segmentID: let segmentID):
                if let closedSegmentID = lastEmittedSegmentID {
                    continuationSegmentIDs.insert(segmentID)
                    forcedCapPrefixSegmentIDs.insert(closedSegmentID)
                }
                appendEvent(time, .segmentRebased, segmentID: segmentID)
            case .segment(let segmentSamples, segmentID: let segmentID):
                lastEmittedSegmentID = segmentID
                try await submitInference(samples: segmentSamples, segmentID: segmentID, partial: false, createdAt: time)
            }
        }

        let frames = chunker.feed(samples)
        for (frameIndex, rawFrame) in frames.enumerated() {
            let frameTime = Double((frameIndex + 1) * FrameChunker.frameSize) / 16000.0
            let frame = useAGC ? agc.process(frame: rawFrame) : rawFrame
            for output in segmenter.feed(frame: frame, speechProbability: vad.score(frame: frame)) {
                try await handleSegmenterOutput(output, at: frameTime)
            }

            if usePartials {
                let snapshot = segmenter.openSegmentSnapshot(trimmingTailMs: partialSafetyTailMs)
                let eligible = (snapshot?.count ?? 0) >= partialMinimumSnapshotSamples
                if scheduler.observe(
                    segmentID: segmenter.openSegmentID,
                    voicedFrames: segmenter.openSegmentVoicedFrames,
                    snapshotIsEligible: eligible,
                    inferenceBusy: inferenceQueueEnd > frameTime
                ), let snapshot, let segmentID = segmenter.openSegmentID {
                    try await submitInference(samples: snapshot, segmentID: segmentID, partial: true, createdAt: frameTime)
                }
            }
        }

        let audioEnd = Double(samples.count) / 16000.0
        for output in segmenter.flush() {
            try await handleSegmenterOutput(output, at: audioEnd)
        }

        // Replay lifecycle and asynchronous inference completions in virtual-time order.
        events.sort { a, b in
            if abs(a.time - b.time) > 0.000001 { return a.time < b.time }
            return a.sequence < b.sequence
        }

        var engine = SessionEngine(single: dhikr, target: 999)
        // Corpus expectations must not depend on the operator's mutable custom
        // library. PIPELINE_USER_LIBRARY=1 is an explicit opt-in for replaying
        // real sessions exactly as production saw them; it stays off in corpus gates.
        var detectionAdhkar = includeUserLibrary
            ? DhikrLibrary.builtinAdhkar + DhikrStore().loadUserLibrary().customAdhkar
            : DhikrLibrary.builtinAdhkar
        if let extraArabic = environment["PIPELINE_EXTRA_DHIKR_ARABIC"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !extraArabic.isEmpty {
            detectionAdhkar.append(Dhikr(
                id: "eval-extra-custom",
                arabic: extraArabic,
                transliteration: "eval-extra-custom",
                defaultTarget: 100,
                origin: .custom
            ))
        }
        let ffPipeline: FreeformDetectionPipeline? = freeformMode
            ? FreeformDetectionPipeline(libraryAdhkar: detectionAdhkar, openSetEnabled: openSetEnabled)
            : nil
        var discoveredPatterns: [DiscoveredPattern] = []
        var overlay = LiveCountOverlay()
        var countUpdates: [(time: Double, count: Int, source: String)] = []
        var lastPublished = 0

        func noteCount(_ time: Double, _ source: String) {
            guard overlay.publishedCount != lastPublished else { return }
            lastPublished = overlay.publishedCount
            countUpdates.append((time, lastPublished, source))
            print("  → count now \(lastPublished) at \(String(format: "%.2f", time))s (\(source))")
        }

        print("events: \(events.count) finalPasses=\(finalPasses) partialPasses=\(partialPasses) inferenceWork=\(String(format: "%.2f", inferenceSeconds))s queueEnd=\(String(format: "%.2f", inferenceQueueEnd))s audio=\(String(format: "%.2f", audioEnd))s")
        for event in events {
            switch event.kind {
            case .speechStarted:
                overlay.beginSegment(event.segmentID)
            case .speechEnded:
                overlay.endSegment(event.segmentID)
            case .segmentRebased:
                overlay.rebaseSegment(event.segmentID)
            case .partialTranscript:
                let before = overlay.publishedCount
                overlay.updatePartial(
                    segmentID: event.segmentID,
                    matches: engine.volatileMatchCount(in: event.text)
                )
                noteCount(event.time, "partial")
                if overlay.publishedCount == before {
                    // still useful in diagnostics: the pass happened but did not advance the count
                }
            case .finalTranscript:
                let priorEstimated = overlay.estimatedCount
                if freeformMode, let ffPipeline {
                    let result = ffPipeline.ingestFinal(
                        text: event.text,
                        at: event.time,
                        continuesPreviousSegment: continuationSegmentIDs.contains(event.segmentID),
                        continuesIntoNextSegment: forcedCapPrefixSegmentIDs.remove(event.segmentID) != nil
                    )
                    if !result.decodedPath.isEmpty {
                        print("  → decode at \(String(format: "%.2f", event.time))s: \(result.decodedPath.map { "\($0.dhikrId)[\($0.start)-\($0.end)]" }.joined(separator: " "))")
                    }
                    if let discovery = result.newlyDiscovered {
                        discoveredPatterns.append(discovery)
                        print("  → discovered at \(String(format: "%.2f", event.time))s: \(discovery.id) initialCount=\(discovery.occurrences.count) arabic=\(discovery.arabic)")
                    }
                    for (id, arabic) in result.refinedDiscoveries {
                        print("  → refined at \(String(format: "%.2f", event.time))s: \(id) arabic=\(arabic)")
                    }
                    if let mergedInto = result.mergedInto {
                        print("  → merged at \(String(format: "%.2f", event.time))s into \(mergedInto)")
                    }
                }
                _ = engine.ingestTranscript(event.text + " ")
                overlay.commitTranscript(segmentID: event.segmentID, committedCount: engine.currentCount)
                if overlay.estimatedCount < priorEstimated {
                    print("  ⚠ live estimate regression at \(String(format: "%.2f", event.time))s: before=\(priorEstimated) after=\(overlay.estimatedCount) segment=\(event.segmentID)")
                }
                noteCount(event.time, "final")
            }
        }

        let count = engine.counts[0]
        if freeformMode, let ffPipeline {
            printFreeformSummary(
                blocks: ffPipeline.engine.blocks,
                totals: ffPipeline.engine.totalsByDhikr,
                discoveries: discoveredPatterns,
                finalLabels: ffPipeline.discoveredAdhkar.mapValues(\.arabic)
            )
        }
        print("COUNT: \(count)\(expected.map { " vs expected \($0) — \($0 == count ? "PASS" : "FAIL")" } ?? "")")

        if let repetitionTimesPath {
            let ends = try loadRepetitionEndTimes(repetitionTimesPath)
            var latencies: [Double] = []
            var missing = 0
            for (index, end) in ends.enumerated() {
                let repetitionNumber = index + 1
                if let first = countUpdates.first(where: { $0.count >= repetitionNumber }) {
                    latencies.append(first.time - end)
                } else {
                    missing += 1
                }
            }
            if !latencies.isEmpty {
                let values = latencies.map { String(format: "%.2f", $0) }.joined(separator: ",")
                print("LATENCY values=\(values)")
                let maxLatency = latencies.max() ?? .infinity
                let medianLatency = median(latencies)
                print("LATENCY median=\(String(format: "%.2f", medianLatency))s p90=\(String(format: "%.2f", percentile(latencies, 0.9)))s max=\(String(format: "%.2f", maxLatency))s measured=\(latencies.count)/\(ends.count) missing=\(missing)")
                // Regression gate: exact final counts alone cannot prove live feedback —
                // a no-partial pipeline still passes them after segment close. These
                // bounds are deliberately generous; the observed design point is
                // median ~0.8s, max ~1.2s on Apple silicon.
                let partialAdvanced = countUpdates.contains { $0.source == "partial" }
                let latencyPass = missing == 0 && partialAdvanced && medianLatency <= 2.0 && maxLatency <= 3.0
                print("LATENCY_CHECK: \(latencyPass ? "PASS" : "FAIL")")
            } else {
                print("LATENCY no-count-updates measured=0/\(ends.count) missing=\(missing)")
                print("LATENCY_CHECK: FAIL")
            }
        }
    }
}
