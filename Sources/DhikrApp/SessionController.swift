import Foundation
import AppKit
import DhikrCore
import DhikrAppleML
import DhikrAudioMac

/// Owns the session engine + recognizer wiring + persistence. The view layer observes this.
@MainActor
final class SessionController: ObservableObject {
    @Published var engine: SessionEngine?
    @Published var listening = false
    /// false until the mic delivers real audio — Bluetooth headsets send ~1s of
    /// silence first, so the panel says "Starting mic…" instead of "Listening"
    @Published var micReady = false
    @Published var lastTranscript = ""
    @Published var unfinished: PersistedSession?
    @Published var todayTotal = 0
    @Published var streak = 0
    @Published var voiceAvailable = false
    @Published var audioLevel: Float = 0
    @Published var inputDeviceName = ""
    @Published var inputDevices: [AudioDeviceManager.InputDevice] = []
    @Published var inputUsesSystemDefault = true
    @Published var selectedInputUID: String?
    /// committed count + volatile partial-count overlay; what the user sees
    @Published var displayedCount = 0

    // MARK: free-form state
    /// non-nil while a free-form (auto-detection) session is active — the
    /// guided `engine` is nil then; the two modes are mutually exclusive
    @Published var freeform: FreeformSessionState?

    /// View-facing snapshot of the free-form session — the engine itself is a
    /// reference type; this struct is republished on every committed change so
    /// SwiftUI observes it.
    struct FreeformSessionState: Equatable {
        var blocks: [FreeformSessionEngine.Block]
        var activeBlockId: Int?
        var totalsByDhikr: [String: Int]
        var activeDisplayCount: Int
        var activeEpisodeCount: Int  // current run only — displayed as secondary "+N this run"
        var activeLabel: String  // transliteration of the active block's dhikr
        var activeArabic: String
        var activeIsDiscovered: Bool
        var discoveredLabels: [String: String]
    }

    var onCountChange: ((Int) -> Void)?
    var onMilestone: (() -> Void)?
    var onTargetReached: (() -> Void)?
    /// fired whenever a session (re)starts — used to auto-dismiss the panel
    var onSessionStarted: (() -> Void)?

    /// app-global input device resolution (VoiceInk pattern) — drives capture binding
    let deviceManager = AudioDeviceManager()
    private var recognizer: DhikrRecognizer?
    private var acousticScorer: NawahAcousticScorer?
    private var eventTask: Task<Void, Never>?
    private let store = DhikrStore()
    private var countOverlay = LiveCountOverlay()
    private var sessionStartedAt = Date()
    private var currentSetName = ""
    /// increments per session — events arriving from a previous session's stream
    /// must not ingest into the new session's engine
    private var sessionToken = 0
    /// bumped whenever the user library changes — the picker reads the merged
    /// library computed properties, so it needs a published invalidation signal
    @Published var userLibraryVersion = 0
    /// how much of each step's count has already been logged to DayLog —
    /// the anti-double-count watermark for End→Resume cycles
    private var loggedCountsWatermark: [Int] = []
    /// re-entrancy guard: the first finalize wins, later ones are dropped
    private var finalizeInFlight = false
    /// free-form detection state — all pure DhikrCore, matching runs off-main
    /// in the recognizer; decode+engine ingest is cheap enough for MainActor
    private var freeformPipeline: FreeformDetectionPipeline?
    /// segment ids explicitly created by forced-cap rebases in the current
    /// recognition session; never time-inferred
    private var forcedCapContinuationSegmentIDs = Set<Int>()
    private var forcedCapPrefixSegmentIDs = Set<Int>()
    private var recognitionOpenSegmentID: Int?
    /// volatile rep count of the active dhikr in the current open segment —
    /// display-only, never opens or switches blocks
    private var freeformVolatileReps = 0
    /// per-dhikr logging watermark for free-form End/Resume cycles, keyed by id
    private var freeformLoggedWatermark: [String: Int] = [:]
    /// last time any dhikr was actually DETECTED (a decode path with at least
    /// one interval) — NOT sound. Real environments never go truly quiet:
    /// fans, speech, and music keep the VAD firing forever, so a sound-based
    /// clock never expires. The correct semantic is inactivity of the thing
    /// the session is for. Drives the auto-end preference.
    private var lastDhikrActivityAt = Date()
    private var autoEndTimer: Timer?

    init() {
        refreshMeta()
        inputDevices = deviceManager.refreshDevices()
        syncModeState()
        deviceManager.onChange = { [weak self] in
            Task { @MainActor in self?.devicesChanged() }
        }
    }

    // MARK: - user library (custom adhkar + composed routines)

    /// Custom dhikr ids are uuid-backed so they are stable across resume and
    /// never collide with builtins. Detection picks them up automatically:
    /// extractor/engine are built from the merged library at session start.
    @discardableResult
    func saveCustomDhikr(id: String?, arabic: String, transliteration: String, target: Int, origin: DhikrOrigin? = nil) -> String {
        var library = store.loadUserLibrary()
        let resolvedId = id ?? "custom-\(UUID().uuidString.lowercased())"
        let existing = id.flatMap { lookupId in library.customAdhkar.first(where: { $0.id == lookupId }) }
        let dhikr = Dhikr(
            id: resolvedId,
            arabic: arabic.trimmingCharacters(in: .whitespacesAndNewlines),
            transliteration: transliteration.trimmingCharacters(in: .whitespacesAndNewlines),
            defaultTarget: target,
            origin: origin ?? existing?.origin,
            requiresRepetition: existing?.requiresRepetition ?? false)
        if let id, let idx = library.customAdhkar.firstIndex(where: { $0.id == id }) {
            library.customAdhkar[idx] = dhikr
        } else {
            library.customAdhkar.append(dhikr)
        }
        store.saveUserLibrary(library)
        userLibraryVersion += 1
        return resolvedId
    }

    @discardableResult
    func saveDiscoveredDhikr(discoveredId: String, arabic: String, transliteration: String, target: Int) -> String {
        let savedId = saveCustomDhikr(
            id: nil,
            arabic: arabic,
            transliteration: transliteration,
            target: target,
            origin: .discovered
        )
        guard let saved = DhikrLibrary.dhikr(savedId), let pipeline = freeformPipeline else { return savedId }
        pipeline.promoteDiscovered(from: discoveredId, to: saved)
        DhikrStore.mergeLoggedWatermark(&freeformLoggedWatermark, from: discoveredId, into: savedId)
        publishFreeform()
        return savedId
    }

    func editDiscoveredArabic(discoveredId: String, arabic: String) {
        guard let pipeline = freeformPipeline,
              pipeline.updateDiscoveredArabic(id: discoveredId, arabic: arabic) else { return }
        if freeformLoggedWatermark[discoveredId] != nil {
            store.updateDiscoveredLabels([discoveredId: pipeline.displayArabic(for: discoveredId) ?? arabic])
        }
        publishFreeform()
    }

    func mergeDiscovered(from sourceId: String, into targetId: String) {
        guard let pipeline = freeformPipeline,
              pipeline.mergeDiscovered(from: sourceId, into: targetId) else { return }
        DhikrStore.mergeLoggedWatermark(&freeformLoggedWatermark, from: sourceId, into: targetId)
        (recognizer as? NawahRecognizer)?.logEvent("merged", "manual \(sourceId)->\(targetId)")
        publishFreeform()
    }

    func deleteCustomDhikr(id: String) {
        var library = store.loadUserLibrary()
        library.customAdhkar.removeAll { $0.id == id }
        store.saveUserLibrary(library)
        userLibraryVersion += 1
    }

    @discardableResult
    func saveCustomSet(id: String?, name: String, steps: [SetStep]) -> String {
        var library = store.loadUserLibrary()
        let resolvedId = id ?? "custom-set-\(UUID().uuidString.lowercased())"
        let set = DhikrSet(
            id: resolvedId,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            steps: steps)
        if let id, let idx = library.customSets.firstIndex(where: { $0.id == id }) {
            library.customSets[idx] = set
        } else {
            library.customSets.append(set)
        }
        store.saveUserLibrary(library)
        userLibraryVersion += 1
        return resolvedId
    }

    func deleteCustomSet(id: String) {
        var library = store.loadUserLibrary()
        library.customSets.removeAll { $0.id == id }
        store.saveUserLibrary(library)
        userLibraryVersion += 1
    }

    // MARK: - input device selection

    private func devicesChanged() {
        inputDevices = deviceManager.devices.isEmpty ? deviceManager.refreshDevices() : deviceManager.devices
        syncModeState()
        // re-resolve and re-target capture — even if the resolution didn't change,
        // capture's switchDevice dedupes by uid so this is cheap
        (recognizer as? NawahRecognizer)?.retargetInputDevice(deviceManager.resolveTargetUID())
    }

    private func syncModeState() {
        switch deviceManager.mode {
        case .systemDefault:
            inputUsesSystemDefault = true
            selectedInputUID = nil
        case .custom(let uid, _):
            inputUsesSystemDefault = false
            selectedInputUID = uid
        }
    }

    func selectInputDevice(uid: String?) {
        if let uid {
            deviceManager.selectDevice(uid: uid)
        } else {
            deviceManager.selectSystemDefault()
        }
        syncModeState()
        inputDevices = deviceManager.refreshDevices()
        (recognizer as? NawahRecognizer)?.retargetInputDevice(deviceManager.resolveTargetUID())
    }

    func refreshMeta() {
        unfinished = store.loadUnfinished()
        todayTotal = store.dayLog().total
        streak = store.streak()
    }

    // MARK: - session lifecycle

    func startSession(set: DhikrSet) {
        engine = SessionEngine(set: set)
        sessionStartedAt = Date()
        currentSetName = set.name
        currentSetIdValue = set.id
        loggedCountsWatermark = Array(repeating: 0, count: set.steps.count)
        finalizeInFlight = false
        store.clearUnfinished()
        unfinished = nil
        resetLiveCount()
        startListening()
    }

    func startSingle(_ dhikr: Dhikr, target: Int) {
        engine = SessionEngine(single: dhikr, target: target)
        sessionStartedAt = Date()
        currentSetName = dhikr.transliteration
        currentSetIdValue = "single-\(dhikr.id)-\(target)"
        loggedCountsWatermark = [0]
        finalizeInFlight = false
        store.clearUnfinished()
        unfinished = nil
        resetLiveCount()
        startListening()
    }

    private func makeFreeformPipeline(restoring blocks: [FreeformBlock] = []) -> FreeformDetectionPipeline {
        let pipeline = FreeformDetectionPipeline(
            libraryAdhkar: DhikrLibrary.adhkar,
            restoring: blocks,
            openSetEnabled: ProcessInfo.processInfo.environment["PIPELINE_OPENSET"] != "0"
        )
        pipeline.engine.onMilestone = { [weak self] _, _ in
            Task { @MainActor in self?.onMilestone?() }
        }
        return pipeline
    }

    /// Free-form session: no dhikr chosen, detection follows the recitation.
    /// Sentinel-only pause — the mic never closes mid-session; manual End only.
    func startFreeform() {
        engine = nil
        freeformPipeline = makeFreeformPipeline()
        sessionStartedAt = Date()
        currentSetName = "Free listening"
        currentSetIdValue = "freeform"
        loggedCountsWatermark = []
        freeformLoggedWatermark = [:]
        finalizeInFlight = false
        store.clearUnfinished()
        unfinished = nil
        resetLiveCount()
        publishFreeform()
        startListening()
        startAutoEndTimer()
    }

    func resumeUnfinished() {
        if let u = unfinished, u.mode == "freeform" {
            engine = nil
            freeformPipeline = makeFreeformPipeline(restoring: u.freeformBlocks ?? [])
            sessionStartedAt = u.startedAt
            currentSetName = "Free listening"
            currentSetIdValue = "freeform"
            freeformLoggedWatermark = u.freeformLoggedTotals ?? [:]
            finalizeInFlight = false
            unfinished = nil
            resetLiveCount()
            publishFreeform()
            startListening()
            startAutoEndTimer()
            return
        }
        guard let u = unfinished, let set = resolveSet(for: u) else { return }
        engine = SessionEngine(resuming: set, counts: u.counts, currentStep: u.currentStep)
        sessionStartedAt = u.startedAt
        currentSetName = u.setName
        currentSetIdValue = u.setId
        // legacy saves carry no watermark — treat as nothing-logged (the pre-fix
        // behavior double-logged anyway; zeroing is the conservative fresh start)
        var watermark = u.loggedCounts ?? []
        if watermark.count < u.counts.count {
            watermark += Array(repeating: 0, count: u.counts.count - watermark.count)
        }
        loggedCountsWatermark = watermark
        finalizeInFlight = false
        unfinished = nil
        resetLiveCount()
        startListening()
    }

    func tap() {
        if let pipeline = freeformPipeline {
            if pipeline.tap() { publishFreeform() }
            return
        }
        guard let events = engine?.tap() else { return }
        let committed = countValue(in: events) ?? engine?.currentCount ?? 0
        countOverlay.tap(committedCount: committed)
        publishDisplayedCount(logKind: "count")
        publish(events)
    }

    func pauseToggle() {
        guard var e = engine else { return }
        if e.paused { e.resume() } else { e.pause() }
        engine = e
        persistProgress()
    }

    func endSession() {
        finalize(persistUnfinished: true)
    }

    // MARK: - recognizer wiring

    private func startListening() {
        onSessionStarted?()
        guard let recognizer else { listening = false; return }
        micReady = false
        eventTask?.cancel()
        forcedCapContinuationSegmentIDs.removeAll()
        forcedCapPrefixSegmentIDs.removeAll()
        recognitionOpenSegmentID = nil
        sessionToken += 1
        let token = sessionToken
        eventTask = Task { [weak self] in
            do {
                try await recognizer.start()
                await MainActor.run {
                    self?.listening = true
                    if let self, let nawah = recognizer as? NawahRecognizer {
                        let desc = self.engine.map { e in
                            "set=\(self.currentSetId) steps=\(e.steps.map { "\($0.dhikrId):\($0.target)" }.joined(separator: ",")) counts=\(e.counts)"
                        } ?? "no-engine"
                        nawah.logEvent("session", desc)
                    }
                }
            } catch {
                await MainActor.run {
                    self?.listening = false
                    self?.lastTranscript = "mic error: \(error.localizedDescription)"
                }
                return
            }
            // the stream instance is captured once — per-session affinity is
            // automatic; the token additionally guards the engine events land in
            for await event in recognizer.events {
                guard let self else { break }
                await self.handle(event, sessionToken: token)
            }
        }
    }

    func attachRecognizer(_ r: DhikrRecognizer, acousticScorer: NawahAcousticScorer? = nil) {
        recognizer = r
        self.acousticScorer = acousticScorer
        voiceAvailable = true
        if let nawah = r as? NawahRecognizer {
            nawah.onLevel = { [weak self] level in
                Task { @MainActor in self?.audioLevel = level }
            }
            nawah.onAudioFlowing = { [weak self] in
                Task { @MainActor in self?.micReady = true }
            }
            // bind capture to the manager's current resolution from the start
            nawah.retargetInputDevice(deviceManager.resolveTargetUID())
            // device events become session-recording evidence
            deviceManager.onLog = { [weak nawah] msg in
                nawah?.logEvent("device-manager", msg)
            }
        }
        if (engine != nil || freeformPipeline != nil) && !listening {
            startListening()
        }
    }

    private func handle(_ event: RecognitionEvent, sessionToken token: Int) async {
        // stale-session events (e.g. a prior session's tail flush landing after a
        // rapid restart) must never ingest into the current engine
        guard token == sessionToken else { return }
        switch event {
        case .transcript(let text, segmentID: let segmentID, detail: let detail):
            lastTranscript = text
            let continuesPreviousSegment = forcedCapContinuationSegmentIDs.remove(segmentID) != nil
            let continuesIntoNextSegment = forcedCapPrefixSegmentIDs.remove(segmentID) != nil
            if freeformPipeline != nil {
                await handleFreeformTranscript(
                    text,
                    detail: detail,
                    continuesPreviousSegment: continuesPreviousSegment,
                    continuesIntoNextSegment: continuesIntoNextSegment,
                    sessionToken: token
                )
                return
            }
            guard let events = engine?.ingestTranscript(text + " ") else { return }
            if events.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                (recognizer as? NawahRecognizer)?.logEvent("nomatch", String(text.prefix(80)))
            }

            // If this transcript crosses a target, SessionEngine has already advanced;
            // the countChanged event is the authoritative count for the step this
            // segment belonged to. The overlay is retired before the advance reset.
            let committed = countValue(in: events) ?? engine?.currentCount ?? 0
            let priorEstimated = countOverlay.estimatedCount
            countOverlay.commitTranscript(segmentID: segmentID, committedCount: committed)
            if countOverlay.estimatedCount < priorEstimated {
                (recognizer as? NawahRecognizer)?.logEvent(
                    "live-count-regression",
                    "before=\(priorEstimated) after=\(countOverlay.estimatedCount) segment=\(segmentID)"
                )
            }
            publishDisplayedCount(logKind: countValue(in: events) == nil ? nil : "count")
            publish(events)

        case .partialTranscript(let text, segmentID: let segmentID):
            lastTranscript = text
            if freeformPipeline != nil {
                handleFreeformPartial(text)
                return
            }
            guard let engine else { return }
            let before = countOverlay.publishedCount
            countOverlay.updatePartial(
                segmentID: segmentID,
                matches: engine.volatileMatchCount(in: text)
            )
            if countOverlay.publishedCount != before {
                publishDisplayedCount(logKind: "live-count")
            }

        case .speechStarted(segmentID: let segmentID):
            recognitionOpenSegmentID = segmentID
            countOverlay.beginSegment(segmentID)
        case .speechEnded(segmentID: let segmentID):
            if recognitionOpenSegmentID == segmentID { recognitionOpenSegmentID = nil }
            countOverlay.endSegment(segmentID)
        case .segmentRebased(segmentID: let segmentID):
            if let closedSegmentID = recognitionOpenSegmentID {
                forcedCapPrefixSegmentIDs.insert(closedSegmentID)
            }
            recognitionOpenSegmentID = segmentID
            forcedCapContinuationSegmentIDs.insert(segmentID)
            countOverlay.rebaseSegment(segmentID)
        case .error(let msg):
            lastTranscript = "error: \(msg)"
        case .deviceChanged(let name):
            inputDeviceName = name
        }
    }

    // MARK: - auto-end on silence (user preference, free-form only)

    /// Free-form sessions are sentinel-only by default — the mic never closes
    /// and End is manual. This preference makes a long stretch with no detected
    /// dhikr mean the session is over. The clock refreshes on decoded intervals
    /// only — ambient sound, conversation, and music must not keep a session
    /// alive, and continuous recitation refreshes it naturally.
    private func startAutoEndTimer() {
        autoEndTimer?.invalidate()
        lastDhikrActivityAt = Date()
        autoEndTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkAutoEnd() }
        }
    }

    private func checkAutoEnd() {
        guard freeformPipeline != nil, listening else { return }
        let minutes = UserDefaults.standard.integer(forKey: "autoEndMinutes")
        guard minutes > 0 else { return }
        if Date().timeIntervalSince(lastDhikrActivityAt) >= TimeInterval(minutes * 60) {
            (recognizer as? NawahRecognizer)?.logEvent("auto-end", "no-dhikr>\(minutes)m")
            endSession()
        }
    }

    // MARK: - free-form detection pipeline

    /// Final transcript → pipeline decode/mine/engine ingest. All deterministic;
    /// the engine is the only committed-count authority.
    private func handleFreeformTranscript(
        _ text: String,
        detail: SegmentTranscription?,
        continuesPreviousSegment: Bool,
        continuesIntoNextSegment: Bool,
        sessionToken token: Int
    ) async {
        guard let pipeline = freeformPipeline else { return }
        let now = Date().timeIntervalSince1970
        let assistEnabled = ProcessInfo.processInfo.environment["PIPELINE_ACOUSTIC_ASSIST"] != "0"
        let result: FreeformDetectionPipeline.IngestResult
        if assistEnabled, let scorer = acousticScorer, let detail {
            let nawah = recognizer as? NawahRecognizer
            let tieBreaker = AcousticTieBreaker(
                scoreCoverageMatched: { phrases in
                    await Task.detached(priority: .userInitiated) {
                        try? await scorer.coverageMatchedLoopScoresBatch(phrases: phrases, in: detail)
                    }.value
                },
                onDecision: { decision in
                    nawah?.logEvent(
                        "acoustic-assist",
                        "\(decision.kind.rawValue) winner=\(decision.winner) loser=\(decision.loser) margin=\(String(format: "%.1f", decision.margin))"
                    )
                }
            )
            result = await pipeline.ingestFinalAssisted(
                text: text,
                at: now,
                continuesPreviousSegment: continuesPreviousSegment,
                continuesIntoNextSegment: continuesIntoNextSegment,
                tieBreaker: tieBreaker
            )
            guard token == sessionToken, freeformPipeline === pipeline else { return }
        } else {
            result = pipeline.ingestFinal(
                text: text,
                at: now,
                continuesPreviousSegment: continuesPreviousSegment,
                continuesIntoNextSegment: continuesIntoNextSegment
            )
        }
        if result.decodedPath.isEmpty, result.newlyDiscovered == nil,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            (recognizer as? NawahRecognizer)?.logEvent("nomatch", String(text.prefix(80)))
        }
        if result.hadActivity { lastDhikrActivityAt = Date() }
        if let discovery = result.newlyDiscovered {
            (recognizer as? NawahRecognizer)?.logEvent(
                "discovered",
                "\(discovery.id) initialCount=\(discovery.occurrences.count) arabic=\(discovery.arabic)"
            )
        }
        for (id, arabic) in result.refinedDiscoveries {
            (recognizer as? NawahRecognizer)?.logEvent("refined", "\(id) arabic=\(arabic)")
        }
        if let mergedInto = result.mergedInto {
            (recognizer as? NawahRecognizer)?.logEvent("merged", "into=\(mergedInto)")
        }
        freeformVolatileReps = 0  // committed — volatile evidence for this audio retires
        publishFreeform()
    }

    /// Volatile partials may only advance the active block's displayed count —
    /// never open or switch blocks (spec §5). Count consecutive reps of the
    /// active dhikr in the partial's decode.
    private func handleFreeformPartial(_ text: String) {
        guard let pipeline = freeformPipeline, pipeline.engine.activeBlockId != nil else { return }
        let reps = pipeline.volatileActiveReps(inPartial: text)
        if reps > freeformVolatileReps {
            freeformVolatileReps = reps
            publishFreeform()
        }
    }

    private func publishFreeform() {
        guard let pipeline = freeformPipeline else { freeform = nil; displayedCount = 0; return }
        let ff = pipeline.engine
        let active = ff.activeBlock
        let label = active.map { pipeline.displayLabel(for: $0.dhikrId) } ?? ""
        let arabic = active.flatMap { pipeline.displayArabic(for: $0.dhikrId) } ?? ""
        // The big number is the SESSION-CUMULATIVE count for the active dhikr,
        // not the episode count — milestone haptics already fire on cumulative
        // totals, and per-episode display read as data loss every time the user
        // returned to a dhikr (user evidence 2026-11-26). totalsByDhikr is
        // derived live and already includes the active block's committed count.
        let episode = (active?.count ?? 0) + freeformVolatileReps
        let cumulative = active.flatMap { ff.totalsByDhikr[$0.dhikrId] } ?? 0
        let display = cumulative + freeformVolatileReps
        freeform = FreeformSessionState(
            blocks: ff.blocks,
            activeBlockId: ff.activeBlockId,
            totalsByDhikr: ff.totalsByDhikr,
            activeDisplayCount: display,
            activeEpisodeCount: episode,
            activeLabel: label,
            activeArabic: arabic,
            activeIsDiscovered: active.map { pipeline.isDiscovered($0.dhikrId) } ?? false,
            discoveredLabels: pipeline.discoveredAdhkar.mapValues(\.arabic)
        )
        displayedCount = display
        onCountChange?(display)
        persistProgress()
    }

    /// Stop capture fire-and-forget, off the terminate path, so AVFoundation
    /// session teardown can't deadlock AppKit termination. Counts persist
    /// continuously, so nothing is lost even if the hard exit follows.
    func shutdownAudio() {
        eventTask?.cancel()
        if let recognizer {
            let r = recognizer
            Task.detached { await r.stop() }
        }
    }

    // MARK: - events + persistence

    private func resetLiveCount() {
        countOverlay.reset(
            step: engine?.currentStep ?? 0,
            committedCount: engine?.currentCount ?? 0
        )
        publishDisplayedCount()
    }

    private func countValue(in events: [SessionEvent]) -> Int? {
        var result: Int?
        for event in events {
            if case .countChanged(_, let count) = event { result = count }
        }
        return result
    }

    private func publishDisplayedCount(logKind: String? = nil) {
        displayedCount = countOverlay.publishedCount
        onCountChange?(displayedCount)
        if let logKind {
            (recognizer as? NawahRecognizer)?.logEvent(logKind, "\(displayedCount)")
        }
    }

    private func publish(_ events: [SessionEvent]) {
        var counted = false
        for event in events {
            switch event {
            case .countChanged:
                counted = true
            case .milestone:
                onMilestone?()
            case .targetReached:
                onTargetReached?()
            case .sessionCompleted:
                finalize(persistUnfinished: false)
                return
            case .advanced(let step, _):
                countOverlay.reset(step: step, committedCount: engine?.currentCount ?? 0)
                publishDisplayedCount()
            }
        }
        if counted { persistProgress() }
    }

    private func persistProgress() {
        if let pipeline = freeformPipeline {
            let ff = pipeline.engine
            let u = PersistedSession(
                setId: "freeform",
                setName: "Free listening",
                counts: [],
                targets: [],
                currentStep: 0,
                startedAt: sessionStartedAt,
                lastActiveAt: Date(),
                mode: "freeform",
                freeformBlocks: ff.blocks.map { block in
                    let discovered = pipeline.isDiscovered(block.dhikrId)
                    let snapshot = discovered ? pipeline.discoverySnapshot(for: block.dhikrId) : nil
                    return FreeformBlock(
                        id: block.id,
                        dhikrId: block.dhikrId,
                        count: block.count,
                        discoveredArabic: discovered ? pipeline.displayArabic(for: block.dhikrId) : nil,
                        discoveryLocked: snapshot?.locked,
                        discoveryConverged: snapshot?.converged,
                        discoverySamples: snapshot?.samples,
                        discoveryBirthCompacts: discovered ? pipeline.discoveryBirthCompacts(for: block.dhikrId) : nil
                    )
                },
                freeformLoggedTotals: freeformLoggedWatermark)
            store.saveUnfinished(u)
            unfinished = u
            return
        }
        guard let engine, !engine.completed else { return }
        let u = PersistedSession(
            setId: currentSetId,
            setName: currentSetName,
            counts: engine.counts,
            targets: engine.steps.map { $0.target },
            currentStep: engine.currentStep,
            startedAt: sessionStartedAt,
            lastActiveAt: Date(),
            dhikrIds: engine.steps.map { $0.dhikrId },
            loggedCounts: loggedCountsWatermark)
        store.saveUnfinished(u)
        unfinished = u
    }

    private var currentSetIdValue = ""
    private var currentSetId: String { currentSetIdValue }

    /// Reconstruct the session's set from its persisted state:
    /// - structural dhikrIds when present (correct for hyphenated ids)
    /// - library set ids ("tasbih-after-prayer")
    /// - legacy single-dhikr saves ("single-<id>-<target>") — parsed by stripping
    ///   the prefix and trailing target, NOT by splitting on "-" (hyphenated ids
    ///   like subhanallah-wabihamdih survive)
    /// - legacy saves that stored a bare dhikr id ("istighfar")
    private func resolveSet(for u: PersistedSession) -> DhikrSet? {
        if let set = DhikrLibrary.set(u.setId) { return set }
        if let ids = u.dhikrIds, ids.count == u.targets.count, !ids.isEmpty {
            let steps = zip(ids, u.targets).map { SetStep(dhikrId: $0, target: $1) }
            guard steps.allSatisfy({ DhikrLibrary.dhikr($0.dhikrId) != nil }) else { return nil }
            return DhikrSet(id: u.setId, name: u.setName, steps: steps)
        }
        var dhikrId: String?
        if u.setId.hasPrefix("single-") {
            var rest = String(u.setId.dropFirst("single-".count))
            if let range = rest.range(of: "-\\d+$", options: .regularExpression) {
                rest = String(rest[rest.startIndex..<range.lowerBound])
            }
            dhikrId = rest
        } else {
            dhikrId = u.setId  // legacy bare dhikr id
        }
        guard let id = dhikrId, let dhikr = DhikrLibrary.dhikr(id) else { return nil }
        let target = u.targets.first ?? 100
        return DhikrSet(id: u.setId, name: u.setName, steps: [SetStep(dhikrId: dhikr.id, target: target)])
    }

    /// End-of-session, two phases. The UI reflects the end immediately, but the
    /// engine stays alive while the recognizer flushes and transcribes the audio
    /// tail: the final repetitions are ingested through the normal event path
    /// BEFORE counts are logged — the old ordering cancelled the consumer first
    /// and the tail was transcribed into a dead stream, silently losing the
    /// user's last repetitions.
    private func finalize(persistUnfinished: Bool) {
        guard !finalizeInFlight else { return }
        finalizeInFlight = true
        listening = false
        guard let recognizer else {
            finalizeCounts(persistUnfinished: persistUnfinished)
            return
        }
        let task = eventTask
        Task {
            await recognizer.stop()
            // the consumer task exits once the finished stream is fully drained —
            // tail events have been ingested by the time this returns
            await task?.value
            finalizeCounts(persistUnfinished: persistUnfinished)
        }
    }

    private func finalizeCounts(persistUnfinished: Bool) {
        // delta logging: only counts beyond the watermark of prior finalizes —
        // End→Resume→End must not double-log the resumed portion
        if let engine {
            var byDhikr: [String: Int] = [:]
            for (i, step) in engine.steps.enumerated() {
                let logged = i < loggedCountsWatermark.count ? loggedCountsWatermark[i] : 0
                let delta = engine.counts[i] - logged
                if delta > 0 {
                    byDhikr[step.dhikrId, default: 0] += delta
                }
            }
            if !byDhikr.isEmpty {
                store.logCounts(byDhikr)
            }
        }
        // free-form: delta-log per dhikr against the watermark — End/Resume
        // cycles must not double-count the restored portion
        if let pipeline = freeformPipeline {
            let ff = pipeline.engine
            var deltas: [String: Int] = [:]
            for (dhikrId, total) in ff.totalsByDhikr {
                let delta = total - (freeformLoggedWatermark[dhikrId] ?? 0)
                if delta > 0 { deltas[dhikrId] = delta }
            }
            if !deltas.isEmpty {
                store.logCounts(
                    deltas,
                    discoveredLabels: pipeline.discoveredAdhkar.mapValues(\.arabic)
                )
            }
            if !pipeline.discoveredAdhkar.isEmpty {
                store.updateDiscoveredLabels(pipeline.discoveredAdhkar.mapValues(\.arabic))
            }
            // the watermark must advance to what was just logged BEFORE any
            // persistProgress — otherwise resume re-logs the same counts
            for (dhikrId, total) in ff.totalsByDhikr {
                freeformLoggedWatermark[dhikrId] = total
            }
        }
        // a session the tail pushed to completion is finished, not resumable
        let completed = engine?.completed ?? false
        if persistUnfinished && !completed {
            persistProgress()
        } else {
            store.clearUnfinished()
        }
        eventTask = nil
        autoEndTimer?.invalidate()
        autoEndTimer = nil
        listening = false
        engine = nil
        freeformPipeline = nil
        forcedCapContinuationSegmentIDs.removeAll()
        forcedCapPrefixSegmentIDs.removeAll()
        recognitionOpenSegmentID = nil
        freeformVolatileReps = 0
        freeform = nil
        countOverlay.reset(step: 0, committedCount: 0)
        displayedCount = 0
        onCountChange?(0)
        refreshMeta()
        // reminder content depends on unfinished-session state — reschedule now
        // that it changed (the notification was previously stale all day)
        ReminderManager.shared.reschedule()
    }
}
