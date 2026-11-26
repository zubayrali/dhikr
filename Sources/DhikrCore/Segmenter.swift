import Foundation

/// Speech segmentation state machine over VAD probabilities.
/// Constants proven in production (see docs/research/REPORT-sabbih.md §2.6):
/// start after 3 consecutive voiced frames, 500ms hangover, 300ms pre-roll,
/// 250ms min segment, 15s max segment. Frame = 512 samples = 32ms at 16kHz.
public struct SpeechSegmenter: Sendable {

    public struct Config: Sendable {
        public var threshold: Float = 0.5
        public var startFrames: Int = 3
        public var hangoverMs: Int = 500
        public var preRollMs: Int = 300
        public var maxSegmentMs: Int = 15000
        public var minSegmentMs: Int = 250

        public init() {}

        public static let `default` = Config()
    }

    public enum Output {
        case segment(samples: [Float], segmentID: Int)  // complete speech segment, PCM samples
        case speechStarted(segmentID: Int)
        case speechEnded(segmentID: Int)
        /// forced cap split: prior segment emitted, speech continues under a new id
        case segmentRebased(segmentID: Int)
    }

    private let config: Config
    private var inSpeech = false
    private var voicedRun = 0
    private var silentRun = 0
    private var segment: [[Float]] = []
    private var segmentEnergies: [Float] = []
    private var segmentVoiced: [Bool] = []
    private var preRoll: [[Float]] = []
    private var preRollVoiced: [Bool] = []
    private var totalFrames = 0
    private var speechLenAtLastVoiced = 0
    private var nextSegmentID = 1

    /// identity of the currently open segment; nil outside speech
    public private(set) var openSegmentID: Int?
    /// voiced frames inside the currently open segment (not wall-clock frames)
    public private(set) var openSegmentVoicedFrames = 0

    private static let frameMs = 32  // 512 samples at 16kHz

    public init(config: Config = .default) {
        self.config = config
    }

    private func msToFrames(_ ms: Int) -> Int {
        max(1, Int((Double(ms) / Double(Self.frameMs)).rounded()))
    }

    /// Current in-progress audio, optionally with the newest tail removed.
    /// The tail trim is the live-count safety margin: matching never sees the
    /// final few hundred milliseconds where a repetition may be incomplete.
    public func openSegmentSnapshot(trimmingTailMs: Int = 0) -> [Float]? {
        guard inSpeech, openSegmentID != nil else { return nil }
        let trimFrames = trimmingTailMs <= 0 ? 0 : msToFrames(trimmingTailMs)
        let keep = max(0, segment.count - trimFrames)
        return segment.prefix(keep).flatMap { $0 }
    }

    /// Feed one VAD frame. Returns outputs produced by this frame (possibly none).
    public mutating func feed(frame: [Float], speechProbability: Float) -> [Output] {
        var out: [Output] = []
        let voiced = speechProbability >= config.threshold

        if !inSpeech {
            preRoll.append(frame)
            preRollVoiced.append(voiced)
            let keep = msToFrames(config.preRollMs) + config.startFrames
            if preRoll.count > keep {
                preRoll.removeFirst(preRoll.count - keep)
                preRollVoiced.removeFirst(preRollVoiced.count - keep)
            }

            voicedRun = voiced ? voicedRun + 1 : 0
            if voicedRun >= config.startFrames {
                inSpeech = true
                silentRun = 0
                segment = preRoll
                segmentEnergies = preRoll.map { frame in
                    var sq: Float = 0
                    for x in frame { sq += x * x }
                    return (sq / Float(max(1, frame.count))).squareRoot()
                }
                segmentVoiced = preRollVoiced
                openSegmentVoicedFrames = segmentVoiced.reduce(0) { $0 + ($1 ? 1 : 0) }
                preRoll = []
                preRollVoiced = []
                totalFrames = voicedRun
                speechLenAtLastVoiced = voicedRun
                let id = nextSegmentID
                nextSegmentID += 1
                openSegmentID = id
                out.append(.speechStarted(segmentID: id))
            }
            return out
        }

        // in speech
        segment.append(frame)
        segmentVoiced.append(voiced)
        if voiced { openSegmentVoicedFrames += 1 }
        var sq: Float = 0
        for x in frame { sq += x * x }
        segmentEnergies.append((sq / Float(max(1, frame.count))).squareRoot())
        totalFrames += 1
        if voiced { speechLenAtLastVoiced = totalFrames }
        if !voiced {
            silentRun += 1
        } else {
            silentRun = 0
        }

        let overMax = totalFrames >= msToFrames(config.maxSegmentMs)
        let silenceEnd = silentRun >= msToFrames(config.hangoverMs)

        if overMax && !silenceEnd {
            // Forced cap cut during continuous speech: a blind cut here slices a
            // repetition in half, and both halves transcribe badly — a measurable
            // count loss on fast recitation. Instead split at the quietest frame
            // in the trailing window — continuous tasbih still has micro-gaps
            // between repetitions, so cuts land between words. The remainder
            // seeds the ongoing segment; no audio is lost or duplicated.
            let len = segment.count
            let searchStart = max(msToFrames(config.minSegmentMs), len - msToFrames(3000))
            let searchEnd = max(searchStart + 1, len - msToFrames(300))
            var cutIndex = len
            var bestEnergy = Float.greatestFiniteMagnitude
            for i in searchStart..<min(searchEnd, segmentEnergies.count) {
                if segmentEnergies[i] < bestEnergy {
                    bestEnergy = segmentEnergies[i]
                    cutIndex = i
                }
            }
            let closedID = openSegmentID ?? 0
            let emitted = segment[0..<cutIndex].flatMap { $0 }
            if cutIndex >= msToFrames(config.minSegmentMs) {
                out.append(.segment(samples: emitted, segmentID: closedID))
            }
            segment = Array(segment[cutIndex...])
            segmentEnergies = Array(segmentEnergies[cutIndex...])
            segmentVoiced = Array(segmentVoiced[cutIndex...])
            openSegmentVoicedFrames = segmentVoiced.reduce(0) { $0 + ($1 ? 1 : 0) }
            totalFrames = segment.count
            speechLenAtLastVoiced = totalFrames
            let id = nextSegmentID
            nextSegmentID += 1
            openSegmentID = id
            out.append(.segmentRebased(segmentID: id))
            // speech is ongoing: no speechEnded, stay inSpeech
            return out
        }

        if silenceEnd {
            // strip trailing silence-only frames when ending by hangover,
            // but keep it simple: emit as-is (hangover tail aids decoding context)
            let closedID = openSegmentID ?? 0
            if speechLenAtLastVoiced >= msToFrames(config.minSegmentMs) {
                out.append(.segment(samples: segment.flatMap { $0 }, segmentID: closedID))
            }
            segment = []
            segmentEnergies = []
            segmentVoiced = []
            totalFrames = 0
            speechLenAtLastVoiced = 0
            inSpeech = false
            voicedRun = 0
            silentRun = 0
            openSegmentID = nil
            openSegmentVoicedFrames = 0
            out.append(.speechEnded(segmentID: closedID))
        }
        return out
    }

    /// Flush any in-progress segment (e.g. session ended mid-speech).
    public mutating func flush() -> [Output] {
        guard inSpeech, speechLenAtLastVoiced >= msToFrames(config.minSegmentMs) else {
            segment = []
            segmentEnergies = []
            segmentVoiced = []
            inSpeech = false
            voicedRun = 0
            silentRun = 0
            totalFrames = 0
            speechLenAtLastVoiced = 0
            openSegmentID = nil
            openSegmentVoicedFrames = 0
            return []
        }
        let closedID = openSegmentID ?? 0
        let samples = segment.flatMap { $0 }
        segment = []
        segmentEnergies = []
        segmentVoiced = []
        totalFrames = 0
        speechLenAtLastVoiced = 0
        inSpeech = false
        voicedRun = 0
        silentRun = 0
        openSegmentID = nil
        openSegmentVoicedFrames = 0
        return [
            .segment(samples: samples, segmentID: closedID),
            .speechEnded(segmentID: closedID),
        ]
    }
}
