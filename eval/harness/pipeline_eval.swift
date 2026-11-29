// End-to-end pipeline validation: WAV → chunker → VAD → segmenter → CoreML transcriber → matcher → count.
// Validates everything except the microphone itself. The harness now replays the
// live-count design too: droppable partial inference is scheduled on the same
// virtual audio clock, serialized behind final inference using measured inference time.
import Foundation
import CoreML

// compiled together with: Sources/DhikrCore/*.swift Sources/DhikrAppleML/*.swift eval/nawah-coreml/swift-cli/loadwav (inlined below)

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
    } else if fmt == 3 && bits == 32 {  // float32: what SessionRecorder writes since 2026-11-28
        let n = (range.upperBound - range.lowerBound) / 4
        frames = [Float](repeating: 0, count: n)
        // the 58-byte float header leaves samples unaligned for Float: copy bytes
        data.withUnsafeBytes { raw in
            frames.withUnsafeMutableBytes { dst in
                dst.copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[range.lowerBound..<range.lowerBound + n * 4]))
            }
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

struct AcousticPipelineCasesFile: Decodable {
    struct ExactSpec: Decodable {
        let name: String
        let text: String
    }
    struct LoopSpec: Decodable {
        let name: String
        let phrase: String
        let minRepetitions: Int
        let maxRepetitions: Int
    }
    struct LocalSpec: Decodable {
        let segment: Int
        let probe: String
        let transcriptSubstring: String?
        let occurrence: Int?
        let alternatives: [ExactSpec]
        let marginFrames: Int?
    }
    struct SegmentSpec: Decodable {
        let segment: Int
        let exact: [ExactSpec]?
        let loops: [LoopSpec]?
        let local: [LocalSpec]?
    }
    let recordings: [String: [SegmentSpec]]
}

func findOccurrences(of substring: String, in text: String) -> [Range<String.Index>] {
    var ranges: [Range<String.Index>] = []
    var searchStart = text.startIndex
    while let found = text.range(of: substring, range: searchStart..<text.endIndex) {
        ranges.append(found)
        searchStart = found.upperBound
    }
    return ranges
}

/// Whole-segment coverage-matched verification of text-proposed intervals.
/// Rejection-only gate: an interpretation is rejected when its loop hypothesis —
/// forced to the coverage the decode claimed — explains the audio WORSE than the
/// acoustic null (blank-through). Weak positive evidence never rejects; blurred
/// long phrases are therefore not casualties of scorer brittleness unless the
/// evidence is strongly negative. Noise measurements: theft margins are stable
/// at -6..-14 across ±1-LSB seeds; correct interpretations are positive.
/// Per-segment acoustic verification with substitution. Every library interpretation
/// in the proposed decode is scored coverage-matched against the acoustic null;
/// negative null-margins are rejected. A rejected interpretation then triggers a
/// substitution search across the remaining library forms: if exactly one alternative
/// is positive AND beats the rejected interpretation's score by a decisive gap, the
/// intervals commit as the substitute instead of becoming residual. The bar is
/// deliberately high — a wrong substitution consumes evidence the miner needs for
/// discovery, so substitution must be acoustic proof, not acoustic guessing.
func acousticVerdicts(
    intervals: [DecodedInterval],
    detail: SegmentTranscription,
    scorer: NawahAcousticScorer,
    surfaceFor: (String) -> String?,
    alternatives: [(id: String, surface: String)],
    segmentIndex: Int
) async -> [String: AcousticVerdict] {
    let threshold: Double = 0
    let substitutionGap: Double = 8
    let uniquenessGap: Double = 3
    let targetTokens = detail.tokenIDs.count
    var verdicts: [String: AcousticVerdict] = [:]
    // Discovery verification is a later slice: rejecting a discovered form does
    // not improve its label — the residual simply re-mines into overlapping
    // garbage discoveries. Closed-set library interpretations are the verified
    // surface in this slice; discoveries pass through unverified.
    let dhikrIds = Array(Set(intervals.map(\.dhikrId)).filter { !$0.hasPrefix("discovered-") }).sorted()
    var phrases: [String] = []
    var ids: [String] = []
    for dhikrId in dhikrIds {
        guard let surface = surfaceFor(dhikrId), !surface.isEmpty else { continue }
        ids.append(dhikrId)
        phrases.append(surface)
    }
    guard !phrases.isEmpty else { return [:] }
    do {
        let nullScore = (try? await scorer.logLikelihoods(texts: [""], in: detail))?.first ?? .nan
        let batch = try await scorer.exactLoopScoresBatch(
            phrases: phrases,
            maxRepetitions: phrases.map { _ in 5 },
            in: detail
        )
        var rejectedMargins: [String: Double] = [:]
        for (dhikrId, phrase, scores) in zip3(ids, phrases, batch) {
            let phraseTokens = scorer.tokenIDs(for: phrase).count
            guard let selection = AcousticCoverageSelector.select(
                scoresByCount: scores,
                phraseTokenCount: phraseTokens,
                targetTokenCount: targetTokens
            ) else { continue }
            let margin = selection.logLikelihood - nullScore
            if margin < threshold {
                verdicts[dhikrId] = .reject
                rejectedMargins[dhikrId] = margin
                print("ACOUSTIC_ENFORCE seg=\(segmentIndex) \(dhikrId)=\(String(format: "%.1f", margin)) count=\(selection.repetitionCount) REJECT")
            } else {
                print("ACOUSTIC_ENFORCE seg=\(segmentIndex) \(dhikrId)=\(String(format: "%.1f", margin)) count=\(selection.repetitionCount) accept")
            }
        }
        for (rejectedId, rejectedMargin) in rejectedMargins {
            let candidates = alternatives.filter { $0.id != rejectedId && !$0.surface.isEmpty }
            guard !candidates.isEmpty else { continue }
            let altBatch = try await scorer.exactLoopScoresBatch(
                phrases: candidates.map(\.surface),
                maxRepetitions: candidates.map { _ in 5 },
                in: detail
            )
            var scored: [(id: String, margin: Double)] = []
            for (candidate, scores) in zip(candidates, altBatch) {
                let phraseTokens = scorer.tokenIDs(for: candidate.surface).count
                guard let selection = AcousticCoverageSelector.select(
                    scoresByCount: scores,
                    phraseTokenCount: phraseTokens,
                    targetTokenCount: targetTokens
                ) else { continue }
                scored.append((candidate.id, selection.logLikelihood - nullScore))
            }
            scored.sort { $0.margin > $1.margin }
            if let best = scored.first, best.margin > threshold,
               best.margin - rejectedMargin >= substitutionGap {
                let runnerUp = scored.dropFirst().first?.margin ?? -.infinity
                if best.margin - runnerUp >= uniquenessGap {
                    verdicts[rejectedId] = .substitute(dhikrId: best.id)
                    print("ACOUSTIC_ENFORCE seg=\(segmentIndex) \(rejectedId) SUBSTITUTE→\(best.id) margin=\(String(format: "%.1f", best.margin))")
                } else {
                    print("ACOUSTIC_ENFORCE seg=\(segmentIndex) \(rejectedId) no-substitute best=\(best.id)(\(String(format: "%.1f", best.margin))) runner-up too close")
                }
            } else if let best = scored.first {
                print("ACOUSTIC_ENFORCE seg=\(segmentIndex) \(rejectedId) no-substitute best=\(best.id)(\(String(format: "%.1f", best.margin)))")
            }
        }
    } catch {
        print("ACOUSTIC_ENFORCE seg=\(segmentIndex) ERROR \(error)")
    }
    return verdicts
}

func zip3<A, B, C>(_ a: [A], _ b: [B], _ c: [C]) -> [(A, B, C)] {
    let n = min(a.count, min(b.count, c.count))
    return (0..<n).map { (a[$0], b[$0], c[$0]) }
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
        var finalTranscriptions: [Int: SegmentTranscription] = [:]
        var finalDecodedPaths: [Int: [DecodedInterval]] = [:]
        var finalEventCounter = 0

        func appendEvent(_ time: Double, _ kind: SimEvent.Kind, segmentID: Int, text: String = "") {
            sequence += 1
            events.append(SimEvent(time: time, sequence: sequence, kind: kind, segmentID: segmentID, text: text))
        }

        func submitInference(samples: [Float], segmentID: Int, partial: Bool, createdAt: Double) async throws {
            let wallStart = Date()
            let detailed = try await transcriber.transcribeDetailed(samples: samples)
            let text = detailed.text
            let duration = Date().timeIntervalSince(wallStart)
            inferenceSeconds += duration
            let start = max(createdAt, inferenceQueueEnd)
            let end = start + duration
            inferenceQueueEnd = end
            if partial {
                partialPasses += 1
                appendEvent(end, .partialTranscript, segmentID: segmentID, text: text)
            } else {
                finalTranscriptions[finalPasses] = detailed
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
        let verifyScorer: NawahAcousticScorer? = {
            guard environment["PIPELINE_ACOUSTIC_ENFORCE"] == "1"
                || environment["PIPELINE_ACOUSTIC_ASSIST"] == "1" else { return nil }
            return try? NawahAcousticScorer(
                modelsDir: URL(fileURLWithPath: "eval/nawah-coreml/build/compiled"),
                preferFP32Decoder: true
            )
        }()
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
                let thisFinalIndex = finalEventCounter
                finalEventCounter += 1
                if freeformMode, let ffPipeline {
                    let continuesPrevious = continuationSegmentIDs.contains(event.segmentID)
                    let continuesIntoNext = forcedCapPrefixSegmentIDs.remove(event.segmentID) != nil
                    let result: FreeformDetectionPipeline.IngestResult
                    if environment["PIPELINE_ACOUSTIC_ASSIST"] == "1", let verifyScorer, let segmentDetail = finalTranscriptions[thisFinalIndex] {
                        let tieBreaker = AcousticTieBreaker(
                            scoreCoverageMatched: { phrases in
                                try? await verifyScorer.coverageMatchedLoopScoresBatch(phrases: phrases, in: segmentDetail)
                            },
                            onDecision: { decision in
                                print("ACOUSTIC_ASSIST seg=\(thisFinalIndex) \(decision.kind.rawValue) winner=\(decision.winner) loser=\(decision.loser) margin=\(String(format: "%.1f", decision.margin))")
                            }
                        )
                        result = await ffPipeline.ingestFinalAssisted(
                            text: event.text,
                            at: event.time,
                            continuesPreviousSegment: continuesPrevious,
                            continuesIntoNextSegment: continuesIntoNext,
                            tieBreaker: tieBreaker
                        )
                    } else if environment["PIPELINE_ACOUSTIC_ENFORCE"] == "1", let verifyScorer {
                        let segmentDetail = finalTranscriptions[thisFinalIndex]
                        result = await ffPipeline.ingestFinalVerifiedFull(
                            text: event.text,
                            at: event.time,
                            continuesPreviousSegment: continuesPrevious,
                            continuesIntoNextSegment: continuesIntoNext,
                            verdicts: { intervals in
                                guard let detail = segmentDetail else { return [:] }
                                return await acousticVerdicts(
                                    intervals: intervals,
                                    detail: detail,
                                    scorer: verifyScorer,
                                    surfaceFor: { dhikrId in
                                        detectionAdhkar.first(where: { $0.id == dhikrId })?.arabic
                                            ?? ffPipeline.displayArabic(for: dhikrId)
                                    },
                                    alternatives: detectionAdhkar.map { ($0.id, $0.arabic) },
                                    segmentIndex: thisFinalIndex
                                )
                            }
                        )
                    } else {
                        result = ffPipeline.ingestFinal(
                            text: event.text,
                            at: event.time,
                            continuesPreviousSegment: continuesPrevious,
                            continuesIntoNextSegment: continuesIntoNext
                        )
                    }
                    if !result.decodedPath.isEmpty {
                        finalDecodedPaths[thisFinalIndex] = result.decodedPath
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

        // Shadow verification (measurement-only): for every segment the text decode
        // produced closed-set intervals for, score the matched interpretation as a
        // coverage-matched loop over the whole segment, alongside the acoustic null
        // and any configured alternative candidates. Prints evidence for analysis;
        // no decision consumes it yet.
        if environment["PIPELINE_ACOUSTIC_VERIFY"] == "1", !finalDecodedPaths.isEmpty {
            var configLoops: [Int: [AcousticPipelineCasesFile.LoopSpec]] = [:]
            if let casesPath = environment["PIPELINE_ACOUSTIC_CASES"],
               let data = try? Data(contentsOf: URL(fileURLWithPath: casesPath)),
               let casesFile = try? JSONDecoder().decode(AcousticPipelineCasesFile.self, from: data) {
                let wavName = URL(fileURLWithPath: args[1]).lastPathComponent
                if let key = casesFile.recordings.keys.first(where: { wavName.contains($0) }),
                   let specs = casesFile.recordings[key] {
                    for spec in specs {
                        configLoops[spec.segment] = spec.loops ?? []
                    }
                }
            }
            do {
                let verifyScorer = try NawahAcousticScorer(
                    modelsDir: URL(fileURLWithPath: "eval/nawah-coreml/build/compiled"),
                    preferFP32Decoder: true
                )
                for (segIndex, path) in finalDecodedPaths.sorted(by: { $0.key < $1.key }) {
                    guard let detail = finalTranscriptions[segIndex] else { continue }
                    let targetTokens = detail.tokenIDs.count
                    var candidates: [(name: String, phrase: String, source: String, intervals: Int)] = []
                    var seen = Set<String>()
                    let grouped = Dictionary(grouping: path, by: \.dhikrId)
                    for (dhikrId, intervals) in grouped {
                        guard let surface = detectionAdhkar.first(where: { $0.id == dhikrId })?.arabic
                            ?? ffPipeline?.displayArabic(for: dhikrId) else { continue }
                        candidates.append((dhikrId, surface, "decoded", intervals.count))
                        seen.insert(surface)
                    }
                    for spec in configLoops[segIndex] ?? [] where !seen.contains(spec.phrase) {
                        candidates.append((spec.name, spec.phrase, "config", 0))
                    }
                    guard !candidates.isEmpty else { continue }
                    let nullScore = (try? await verifyScorer.logLikelihoods(texts: [""], in: detail))?.first ?? .nan
                    let maxReps = candidates.map { _ in 5 }
                    do {
                        let batch = try await verifyScorer.exactLoopScoresBatch(
                            phrases: candidates.map(\.phrase),
                            maxRepetitions: maxReps,
                            in: detail
                        )
                        for (candidate, scores) in zip(candidates, batch) {
                            let phraseTokens = verifyScorer.tokenIDs(for: candidate.phrase).count
                            if let selection = AcousticCoverageSelector.select(
                                scoresByCount: scores,
                                phraseTokenCount: phraseTokens,
                                targetTokenCount: targetTokens
                            ) {
                                print("ACOUSTIC_VERIFY seg=\(segIndex) candidate=\(candidate.name) source=\(candidate.source) intervals=\(candidate.intervals) score=\(String(format: "%.3f", selection.logLikelihood)) count=\(selection.repetitionCount) abest=\(selection.acousticBestCount) null=\(String(format: "%.3f", nullScore)) nullMargin=\(String(format: "%.3f", selection.logLikelihood - nullScore)) target=\(targetTokens) tokens=\(selection.candidateTokenCount) delta=\(selection.tokenDelta)")
                            } else {
                                print("ACOUSTIC_VERIFY seg=\(segIndex) candidate=\(candidate.name) source=\(candidate.source) intervals=\(candidate.intervals) ERROR no-selection")
                            }
                        }
                    } catch {
                        print("ACOUSTIC_VERIFY seg=\(segIndex) ERROR \(error)")
                    }
                }
            } catch {
                print("ACOUSTIC_VERIFY ERROR scorer-init \(error)")
            }
        }

        // Phase 1 measurement hook. This scores already-produced final segment
        // encoder outputs and prints evidence only; no pipeline decision consumes it.
        if let casesPath = environment["PIPELINE_ACOUSTIC_CASES"],
           let data = try? Data(contentsOf: URL(fileURLWithPath: casesPath)),
           let casesFile = try? JSONDecoder().decode(AcousticPipelineCasesFile.self, from: data) {
            let wavName = URL(fileURLWithPath: args[1]).lastPathComponent
            let matchedKey = casesFile.recordings.keys.first { wavName.contains($0) }
            if let key = matchedKey, let specs = casesFile.recordings[key] {
                let scorer = try NawahAcousticScorer(
                    modelsDir: URL(fileURLWithPath: "eval/nawah-coreml/build/compiled"),
                    preferFP32Decoder: true
                )
                for spec in specs {
                    guard let detail = finalTranscriptions[spec.segment] else {
                        print("ACOUSTIC segment=\(spec.segment) ERROR missing-final-transcription")
                        continue
                    }
                    print("ACOUSTIC segment=\(spec.segment) transcript=\(detail.text) frames=\(detail.encoderFrameCount)")
                    let exactSpecs = spec.exact ?? []
                    if !exactSpecs.isEmpty {
                        let batchStarted = Date()
                        do {
                            let texts = [""] + exactSpecs.map(\.text)
                            let scores = try await scorer.logLikelihoods(texts: texts, in: detail)
                            let batchMs = Date().timeIntervalSince(batchStarted) * 1000
                            print("ACOUSTIC_EXACT_BATCH segment=\(spec.segment) candidates=\(exactSpecs.count) ms=\(String(format: "%.1f", batchMs))")
                            if let nullScore = scores.first {
                                print("ACOUSTIC_EXACT segment=\(spec.segment) acoustic-null=\(String(format: "%.3f", nullScore))")
                            }
                            for (hypothesis, score) in zip(exactSpecs, scores.dropFirst()) {
                                print("ACOUSTIC_EXACT segment=\(spec.segment) \(hypothesis.name)=\(String(format: "%.3f", score))")
                            }
                        } catch {
                            print("ACOUSTIC_EXACT segment=\(spec.segment) ERROR \(error)")
                        }
                    }
                    for local in spec.local ?? [] {
                        do {
                            let probeText = local.transcriptSubstring ?? local.probe
                            let occurrences = findOccurrences(of: probeText, in: detail.text)
                            let selected: [Range<String.Index>]
                            if let occurrence = local.occurrence, occurrence >= 0 {
                                selected = occurrence < occurrences.count ? [occurrences[occurrence]] : []
                            } else {
                                selected = occurrences
                            }
                            guard !selected.isEmpty else {
                                print("ACOUSTIC_LOCAL segment=\(spec.segment) probe=\(local.probe) ERROR transcript-substring-not-found")
                                continue
                            }
                            guard let reconstructedRanges = detail.reconstructedTokenRanges() else {
                                print("ACOUSTIC_LOCAL segment=\(spec.segment) probe=\(local.probe) ERROR token-text-reconstruction-mismatch")
                                continue
                            }
                            for (occurrenceIndex, transcriptRange) in selected.enumerated() {
                                let tokenIndexes = reconstructedRanges.enumerated().compactMap { index, range -> Int? in
                                    guard let range, range.overlaps(transcriptRange) else { return nil }
                                    return index
                                }
                                guard let firstToken = tokenIndexes.first, let lastToken = tokenIndexes.last,
                                      firstToken < detail.emissionFrames.count, lastToken < detail.emissionFrames.count else {
                                    print("ACOUSTIC_LOCAL segment=\(spec.segment) probe=\(local.probe) occurrence=\(occurrenceIndex) ERROR no-token-span")
                                    continue
                                }
                                let margin = local.marginFrames ?? 2
                                let firstFrame = detail.emissionFrames[firstToken]
                                let lastFrame = detail.emissionFrames[lastToken]
                                let lower = max(0, min(firstFrame, lastFrame) - margin)
                                let upper = min(detail.encoderFrameCount, max(firstFrame, lastFrame) + 1 + margin)
                                guard upper > lower else {
                                    print("ACOUSTIC_LOCAL segment=\(spec.segment) probe=\(local.probe) occurrence=\(occurrenceIndex) ERROR empty-frame-span")
                                    continue
                                }
                                let frameOffset = lower * detail.encoderDimension
                                let frameEnd = upper * detail.encoderDimension
                                let sliced = SegmentTranscription(
                                    text: detail.text,
                                    tokenIDs: [],
                                    emissionFrames: [],
                                    encoderFrames: Array(detail.encoderFrames[frameOffset..<frameEnd]),
                                    encoderFrameCount: upper - lower,
                                    encoderDimension: detail.encoderDimension
                                )
                                print("ACOUSTIC_LOCAL segment=\(spec.segment) probe=\(local.probe) occurrence=\(occurrenceIndex) span=\(lower)-\(upper) tokens=\(firstToken)-\(lastToken)")
                                let texts = [local.probe] + local.alternatives.map(\.text)
                                let names = ["probe"] + local.alternatives.map(\.name)
                                let scores = try await scorer.logLikelihoods(texts: texts, in: sliced)
                                for (name, score) in zip(names, scores) {
                                    print("ACOUSTIC_LOCAL_SCORE segment=\(spec.segment) probe=\(local.probe) occurrence=\(occurrenceIndex) \(name)=\(String(format: "%.3f", score))")
                                }
                            }
                        } catch {
                            print("ACOUSTIC_LOCAL segment=\(spec.segment) probe=\(local.probe) ERROR \(error)")
                        }
                    }

                    let loopSpecs = spec.loops ?? []
                    if !loopSpecs.isEmpty {
                        let exactBatchStarted = Date()
                        do {
                            let exactBatch = try await scorer.exactLoopScoresBatch(
                                phrases: loopSpecs.map(\.phrase),
                                maxRepetitions: loopSpecs.map(\.maxRepetitions),
                                in: detail
                            )
                            let exactBatchMs = Date().timeIntervalSince(exactBatchStarted) * 1000
                            print("ACOUSTIC_LOOP_EXACT_BATCH segment=\(spec.segment) candidates=\(loopSpecs.count) ms=\(String(format: "%.1f", exactBatchMs))")
                            for (hypothesis, exactScores) in zip(loopSpecs, exactBatch) {
                                let eligible = exactScores.filter { $0.key >= hypothesis.minRepetitions }
                                if let best = eligible.max(by: { $0.value < $1.value }) {
                                    let byCount = exactScores.keys.sorted().map { "\($0):\(String(format: "%.1f", exactScores[$0] ?? 0))" }.joined(separator: ",")
                                    print("ACOUSTIC_LOOP_EXACT segment=\(spec.segment) \(hypothesis.name)=\(String(format: "%.3f", best.value)) count=\(best.key) counts=\(byCount)")
                                }

                                // Coverage-matched comparison: exact acoustic fit remains
                                // primary, while the greedy token mass anchors coverage.
                                // The pure selector is unit-tested in DhikrCore.
                                let phraseTokens = scorer.tokenIDs(for: hypothesis.phrase).count
                                let targetTokens = detail.tokenIDs.count
                                if let coverage = AcousticCoverageSelector.select(
                                    scoresByCount: exactScores,
                                    phraseTokenCount: phraseTokens,
                                    targetTokenCount: targetTokens,
                                    minRepetitions: hypothesis.minRepetitions
                                ) {
                                    print("ACOUSTIC_COVERAGE segment=\(spec.segment) \(hypothesis.name)=\(String(format: "%.3f", coverage.logLikelihood)) count=\(coverage.repetitionCount) acousticBestCount=\(coverage.acousticBestCount) targetTokens=\(coverage.targetTokenCount) candidateTokens=\(coverage.candidateTokenCount) tokenDelta=\(coverage.tokenDelta)")
                                }
                            }
                        } catch {
                            print("ACOUSTIC_LOOP_EXACT segment=\(spec.segment) ERROR \(error)")
                        }
                        if ProcessInfo.processInfo.environment["PIPELINE_ACOUSTIC_LOOP_GRAMMAR"] == "1" {
                            for hypothesis in loopSpecs {
                                do {
                                    let cyclicStarted = Date()
                                    let cyclic = try scorer.loopViterbiScore(
                                        phrase: hypothesis.phrase,
                                        in: detail,
                                        maxWraps: hypothesis.maxRepetitions
                                    )
                                    let cyclicMs = Date().timeIntervalSince(cyclicStarted) * 1000
                                    let byWrap = cyclic.scoresByWrap.keys.sorted().map { "\($0):\(String(format: "%.1f", cyclic.scoresByWrap[$0] ?? 0))" }.joined(separator: ",")
                                    print("ACOUSTIC_LOOP_CYCLIC segment=\(spec.segment) \(hypothesis.name)=\(String(format: "%.3f", cyclic.bestScore)) count=\(cyclic.bestWrap) wraps=\(byWrap) ms=\(String(format: "%.1f", cyclicMs))")
                                    let forward = try scorer.loopForwardScore(
                                        phrase: hypothesis.phrase,
                                        in: detail,
                                        maxWraps: hypothesis.maxRepetitions
                                    )
                                    let forwardByWrap = forward.scoresByWrap.keys.sorted().map { "\($0):\(String(format: "%.1f", forward.scoresByWrap[$0] ?? 0))" }.joined(separator: ",")
                                    let emissions = forward.scoresByEmission.keys.sorted().map { emission in
                                        "e\(emission):\(String(format: "%.1f", forward.scoresByEmission[emission] ?? -.infinity))"
                                    }.joined(separator: ",")
                                    print("ACOUSTIC_LOOP_FORWARD segment=\(spec.segment) \(hypothesis.name)=\(String(format: "%.3f", forward.bestScore)) count=\(forward.bestWrap) wraps=\(forwardByWrap) greedyTokens=\(detail.tokenIDs.count) emissions=\(emissions)")
                                } catch {
                                    print("ACOUSTIC_LOOP_CYCLIC segment=\(spec.segment) \(hypothesis.name)=ERROR \(error)")
                                }
                            }
                        }
                    }
                }
            }
        }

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
