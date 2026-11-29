import Foundation
import AVFoundation
import DhikrCore
import DhikrAudioMac

/// The recognition backend: mic capture → frames → VAD → segmentation →
/// transcription → transcript events. Inference runs serialized off the audio thread.
final class NawahRecognizer: @unchecked Sendable, DhikrRecognizer {

    private enum InferenceKind {
        case final
        case partial
    }

    private let vad: VADScoring
    private let transcriber: SegmentTranscriber
    private let agcEnabled: Bool
    private var capture: AudioCapture?
    private var chunker = FrameChunker()
    /// samples handed to the segmenter this session == position in the recorded WAV
    private var fedSamples = 0
    private var agc = AutomaticGainControl()
    // 14s cap: speech + 300ms pre-roll + 800ms hangover must fit the preprocessor
    // window (240240 samples ≈ 15s) — worst case 238400 samples at 14s speech.
    private var segmenter = SpeechSegmenter(config: {
        var c = SpeechSegmenter.Config()
        c.maxSegmentMs = 14000
        c.hangoverMs = 800
        c.threshold = 0.3
        return c
    }())
    /// Guards lifecycle-shared state (running/continuation/recorder/capture/
    /// pendingDeviceUID) accessed concurrently from the capture queue, inference
    /// tasks, the device-manager queue and MainActor. Pattern: copy the reference
    /// under the lock, use it outside — yield/append are themselves thread-safe,
    /// the race was on the unsynchronized references (ARC memory-corruption class).
    private let stateLock = NSLock()
    private var running = false

    private var continuation: AsyncStream<RecognitionEvent>.Continuation
    /// events stream is PER-SESSION — recreated in start(), finished in stopImpl().
    /// Proven experimentally: a second consumer attaching to an already-consumed
    /// AsyncStream receives NOTHING (elements vanish). Sharing one stream across
    /// sessions therefore silently starves every session after the first.
    private(set) var events: AsyncStream<RecognitionEvent>
    private var recorder: SessionRecorder?
    /// smoothed input level 0...1, ~10Hz, for the UI meter
    var onLevel: ((Float) -> Void)?
    /// once per session, when the first non-silent buffer arrives. Bluetooth
    /// headsets deliver ~1s of exact zeros while switching to the mic profile
    /// (measured 0.98–1.15s on earbuds); speech in that window is lost.
    var onAudioFlowing: (() -> Void)?
    private var audioFlowing = false
    /// device uid requested before capture started — applied at start()
    private var pendingDeviceUID: String??

    private func snapshotContinuation() -> AsyncStream<RecognitionEvent>.Continuation {
        stateLock.withLock { continuation }
    }

    private func snapshotRecorder() -> SessionRecorder? {
        stateLock.withLock { recorder }
    }

    private func isRunning() -> Bool {
        stateLock.withLock { running }
    }

    /// re-target capture at a different input device (live mid-session switching).
    /// Safe before start(): the uid is stored and applied when capture begins.
    func retargetInputDevice(_ uid: String?) {
        let capture = stateLock.withLock { () -> AudioCapture? in
            pendingDeviceUID = uid
            return self.capture
        }
        capture?.switchDevice(uid: uid)
    }

    /// serializes inference so at most one segment is transcribed at a time
    private var inferenceChain: Task<Void, Never>?
    /// serializes start/stop — end-of-session stop() races new-session start()
    /// (both fire from independent Tasks); chaining guarantees execution order
    private var lifecycleChain: Task<Void, Never>?
    /// guards inference bookkeeping shared by the audio thread and inference tasks
    private let inferenceLock = NSLock()
    private var inferencePendingCount = 0
    private var eventGeneration = 0

    /// live-count partial passes: one second of new voiced audio, with the newest
    /// 400ms trimmed away so incomplete words at the audio tail cannot count early.
    private var partialScheduler = PartialTranscriptionScheduler(intervalFrames: 31, minimumVoicedFrames: 31)
    private let partialSafetyTailMs = 400
    private let partialMinimumSnapshotSamples = 16000

    init(vad: VADScoring = EnergyVAD(), transcriber: SegmentTranscriber, agcEnabled: Bool = true) {
        self.vad = vad
        self.transcriber = transcriber
        self.agcEnabled = agcEnabled
        var cont: AsyncStream<RecognitionEvent>.Continuation!
        self.events = AsyncStream { cont = $0 }
        self.continuation = cont
    }

    private func makeStream() {
        var cont: AsyncStream<RecognitionEvent>.Continuation!
        let stream = AsyncStream<RecognitionEvent> { cont = $0 }
        stateLock.lock()
        events = stream
        continuation = cont
        stateLock.unlock()
    }

    func start() async throws {
        // chain start behind prior lifecycle work exactly like stop(): without
        // this, a stop() landing while start() is suspended at the permission
        // prompt leaves a zombie capture session running after stop() returns.
        let prior = lifecycleChain
        let op = Task { [weak self] in
            await prior?.value
            await self?.startImpl()
        }
        lifecycleChain = op
        await op.value
    }

    private func startImpl() async {
        // serialized by the lifecycle chain — a prior start/stop has fully
        // completed by the time this runs, so `running` here means a controller
        // logic error (start with no matching stop), never a timing race.
        guard !isRunning() else {
            snapshotContinuation().yield(.error("recognizer busy — lifecycle race"))
            return
        }
        guard await AudioCapture.requestPermission() else {
            snapshotContinuation().yield(.error("Microphone permission denied — enable in System Settings → Privacy → Microphone"))
            return
        }
        // fresh pipeline state for every session — leftover frames/segmenter state
        // from the previous session corrupt the new one's first seconds
        makeStream()
        resetInferenceStateForNewSession()
        chunker = FrameChunker()
        fedSamples = 0
        audioFlowing = false
        agc = AutomaticGainControl()
        vad.reset()
        partialScheduler.reset()
        // tuned against real continuous fast recitation (eval replay):
        // 800ms hangover bridges mumbled low-energy gaps; 0.3 threshold admits
        // low-confidence quiet speech while Silero's spectral detector rejects noise
        segmenter = SpeechSegmenter(config: {
            var c = SpeechSegmenter.Config()
            c.maxSegmentMs = 14000
            c.hangoverMs = 800
            c.threshold = 0.3
            return c
        }())
        levelSmoothed = 0

        // recording is user-controlled (visible toggle in the panel footer);
        // without a recorder the session leaves zero on-disk artifacts
        let recorder = SessionRecorder.isEnabled ? SessionRecorder() : nil
        let deviceUID = stateLock.withLock { () -> String? in
            running = true
            self.recorder = recorder
            return pendingDeviceUID ?? nil
        }

        recorder?.log("capture", "start")
        let capture = AudioCapture { [weak self] buffer in
            self?.ingest(buffer)
        }
        capture.onDeviceChange = { [weak self] name in
            self?.snapshotRecorder()?.log("device", name)
            self?.snapshotContinuation().yield(.deviceChanged(name))
        }
        capture.onError = { [weak self] message in
            self?.snapshotRecorder()?.log("capture-error", message)
            self?.snapshotContinuation().yield(.error(message))
        }
        stateLock.withLock { self.capture = capture }
        do {
            try capture.start(deviceUID: deviceUID)
        } catch {
            // capture failure is a session-scoped error, not a crash path —
            // surface it as an event like every other runtime failure
            snapshotContinuation().yield(.error("mic error: \(error.localizedDescription)"))
            stateLock.withLock {
                running = false
                self.capture = nil
            }
        }
    }

    func stop() async {
        // chain behind prior lifecycle work, and record the chain so a later start() awaits us
        let prior = lifecycleChain
        let op = Task { [weak self] in
            await prior?.value
            await self?.stopImpl()
        }
        lifecycleChain = op
        await op.value
    }

    private func stopImpl() async {
        let capture = stateLock.withLock { () -> AudioCapture? in
            running = false
            let c = self.capture
            self.capture = nil
            return c
        }
        capture?.stop()

        // Flush the tail BEFORE closing the event stream, then wait for the
        // inference chain to drain: the final repetitions of the session are
        // transcribed and yielded while the consumer is still listening.
        // (The old order finished the stream first — the tail was transcribed
        // into a dead stream and the user's last repetitions never counted,
        // while the wasted inference delayed the next session's first segment.)
        let tail = segmenter.flush()
        for output in tail {
            if case .segment(let samples, segmentID: let segmentID) = output {
                snapshotRecorder()?.log("segment", segmentDetail(samples.count))
                enqueueInference(samples, segmentID: segmentID, kind: .final)
            }
        }
        await inferenceChainTail()?.value

        snapshotContinuation().finish()
        let recorder = stateLock.withLock { () -> SessionRecorder? in
            let r = self.recorder
            self.recorder = nil
            return r
        }
        if let url = recorder?.finalize() {
            NSLog("session audio recorded: \(url.path)")
        }
    }

    /// forwards session events (counts, milestones) into the recording log
    func logEvent(_ kind: String, _ detail: String) {
        snapshotRecorder()?.log(kind, detail)
    }

    var currentInputDeviceName: String {
        stateLock.withLock { capture }?.currentDeviceName ?? ""
    }

    // MARK: - pipeline

    private var levelSmoothed: Float = 0
    private var levelCounter = 0

    private func ingest(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData else { return }
        let (running, recorder, continuation) = stateLock.withLock {
            (self.running, self.recorder, self.continuation)
        }
        guard running else { return }
        let samples = Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
        recorder?.append(samples)
        if !audioFlowing, samples.contains(where: { $0 != 0 }) {
            audioFlowing = true
            recorder?.log("audio", "first non-silent input")
            onAudioFlowing?()
        }

        // input level: RMS normalized to a useful display range, smoothed, ~10Hz updates
        var sq: Float = 0
        for x in samples { sq += x * x }
        let rms = (sq / Float(max(1, samples.count))).squareRoot()
        levelSmoothed = levelSmoothed * 0.7 + rms * 0.3
        levelCounter += 1
        if levelCounter % 5 == 0, let onLevel {
            // 0.08 rms ≈ loud speech → full scale
            onLevel(min(1, levelSmoothed / 0.08))
        }

        let frames = chunker.feed(samples)
        for frame in frames {
            // Raw audio is what SessionRecorder writes (replay evidence); the
            // model pipeline sees the same AGC-normalized frames in live capture
            // and offline replay. The UI level meter intentionally stays raw.
            let gainedFrame = agcEnabled ? agc.process(frame: frame) : frame
            fedSamples += frame.count
            let prob = vad.score(frame: gainedFrame)
            for output in segmenter.feed(frame: gainedFrame, speechProbability: prob) {
                switch output {
                case .speechStarted(segmentID: let segmentID):
                    continuation.yield(.speechStarted(segmentID: segmentID))
                case .speechEnded(segmentID: let segmentID):
                    continuation.yield(.speechEnded(segmentID: segmentID))
                case .segmentRebased(segmentID: let segmentID):
                    continuation.yield(.segmentRebased(segmentID: segmentID))
                case .segment(let samples, segmentID: let segmentID):
                    recorder?.log("segment", segmentDetail(samples.count))
                    enqueueInference(samples, segmentID: segmentID, kind: .final)
                }
            }
            schedulePartialIfNeeded()
        }
    }

    /// Exact WAV sample range of a just-emitted segment. Event wall time lags the
    /// audio (a forced cap splits at an earlier quiet frame), so replays need this.
    /// A cap split leaves its remainder open in the segmenter; a silence end or
    /// flush leaves nothing open, so the segment ends at the last fed sample.
    private func segmentDetail(_ count: Int) -> String {
        let end = fedSamples - (segmenter.openSegmentSnapshot()?.count ?? 0)
        return "\(count) samples (\(count / 16000)s) range=\(end - count)-\(end)"
    }

    private func schedulePartialIfNeeded() {
        let snapshot = segmenter.openSegmentSnapshot(trimmingTailMs: partialSafetyTailMs)
        let eligible = (snapshot?.count ?? 0) >= partialMinimumSnapshotSamples
        guard partialScheduler.observe(
            segmentID: segmenter.openSegmentID,
            voicedFrames: segmenter.openSegmentVoicedFrames,
            snapshotIsEligible: eligible,
            inferenceBusy: inferenceBusy()
        ), let snapshot, let segmentID = segmenter.openSegmentID else { return }

        snapshotRecorder()?.log("partial", "\(snapshot.count) samples (\(snapshot.count / 16000)s)")
        enqueueInference(snapshot, segmentID: segmentID, kind: .partial)
    }


    private func resetInferenceStateForNewSession() {
        inferenceLock.withLock { eventGeneration += 1 }
    }

    private func inferenceBusy() -> Bool {
        inferenceLock.withLock { inferencePendingCount > 0 }
    }

    private func adjustInferencePending(by delta: Int) {
        inferenceLock.withLock {
            inferencePendingCount = max(0, inferencePendingCount + delta)
        }
    }

    private func isCurrentGeneration(_ generation: Int) -> Bool {
        inferenceLock.withLock { eventGeneration == generation }
    }

    private func enqueueInference(_ samples: [Float], segmentID: Int, kind: InferenceKind) {
        // chain onto prior inference so segments transcribe in order, one at a time.
        // chain read-modify-write and bookkeeping under one lock: enqueue is called
        // from both the capture queue and the lifecycle thread (stop flush).
        // One critical section covers pending-count, generation, and the chain
        // read-modify-write — the task body itself runs later, off-lock.
        inferenceLock.withLock {
            inferencePendingCount += 1
            let generation = eventGeneration
            let prior = inferenceChain
            inferenceChain = makeInferenceTask(
                samples: samples, segmentID: segmentID, kind: kind,
                generation: generation, prior: prior
            )
        }
    }

    private func makeInferenceTask(
        samples: [Float], segmentID: Int, kind: InferenceKind,
        generation: Int, prior: Task<Void, Never>?
    ) -> Task<Void, Never> {
        Task { [weak self] in
            await prior?.value
            guard let self else { return }
            defer { self.adjustInferencePending(by: -1) }
            do {
                switch kind {
                case .final:
                    let text: String
                    let detail: SegmentTranscription?
                    if let detailedTranscriber = self.transcriber as? DetailedSegmentTranscriber {
                        let d = try await detailedTranscriber.transcribeDetailed(samples: samples)
                        text = d.text
                        detail = d
                    } else {
                        text = try await self.transcriber.transcribe(samples: samples)
                        detail = nil
                    }
                    guard self.isCurrentGeneration(generation) else { return }
                    self.snapshotRecorder()?.log("transcript", text.isEmpty ? "(empty)" : text)
                    self.snapshotContinuation().yield(.transcript(text, segmentID: segmentID, detail: detail))
                case .partial:
                    let text = try await self.transcriber.transcribe(samples: samples)
                    guard self.isCurrentGeneration(generation) else { return }
                    self.snapshotRecorder()?.log("partial-transcript", text.isEmpty ? "(empty)" : text)
                    self.snapshotContinuation().yield(.partialTranscript(text, segmentID: segmentID))
                }
            } catch {
                guard self.isCurrentGeneration(generation) else { return }
                switch kind {
                case .final:
                    // A failed final inference must still retire its segment in the
                    // live-count overlay: without the completion signal the segment's
                    // partial placeholder leaks and inflates every later count.
                    // Empty transcripts are lifecycle completions per the events contract.
                    self.snapshotRecorder()?.log("transcript-error", error.localizedDescription)
                    self.snapshotContinuation().yield(.transcript("", segmentID: segmentID))
                    self.snapshotContinuation().yield(.error(error.localizedDescription))
                case .partial:
                    // partials are best-effort display hints; never surface a transient
                    // partial failure as a recognition error when the final pass may succeed
                    self.snapshotRecorder()?.log("partial-error", error.localizedDescription)
                }
            }
        }
    }

    /// The tail of the inference chain — used by stopImpl to drain all in-flight
    /// transcription before closing the event stream.
    private func inferenceChainTail() -> Task<Void, Never>? {
        inferenceLock.withLock { inferenceChain }
    }
}
