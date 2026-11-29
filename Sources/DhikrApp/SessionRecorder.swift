import Foundation

/// Records raw session audio (16kHz mono WAV) + pipeline event log for offline replay.
/// Every real-world miscount becomes a reproducible test case. Local-only, never leaves
/// the device; keeps the most recent sessions only.
final class SessionRecorder: @unchecked Sendable {

    struct Event: Codable {
        let t: TimeInterval   // seconds since recording start
        let kind: String      // "segment", "transcript", "count"
        let detail: String
    }

    /// User-controlled recording toggle. Default ON during personal beta —
    /// recordings are the accuracy workflow's fuel and there is a single user.
    /// HARD RULE: must default OFF before any external install (privacy review).
    static let defaultsKey = "sessionRecordingEnabled"
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }
    static func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: defaultsKey)
    }

    private var samples: [Float] = []
    private var events: [Event] = []
    private let startTime = Date()
    private let lock = NSLock()
    private let maxSeconds = 600  // 10 min cap ≈ 38MB (float32)

    /// Stamped into Info.plist by build.sh; replays must know which build made a recording.
    static let buildID = Bundle.main.object(forInfoDictionaryKey: "DhikrGitCommit") as? String ?? "unknown"

    init() {
        log("build", Self.buildID)
    }

    static let recordingsDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("Dhikr/recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    func append(_ pcm: [Float]) {
        lock.lock()
        defer { lock.unlock() }
        guard samples.count < maxSeconds * 16000 else { return }
        samples.append(contentsOf: pcm)
    }

    func log(_ kind: String, _ detail: String) {
        lock.lock()
        defer { lock.unlock() }
        events.append(Event(t: Date().timeIntervalSince(startTime), kind: kind, detail: detail))
    }

    /// Writes WAV + JSONL log, prunes old recordings, returns the wav URL.
    func finalize() -> URL? {
        lock.lock()
        let pcm = samples
        let evts = events
        lock.unlock()
        guard pcm.count > 16000 else { return nil }  // ignore <1s sessions

        let stamp = ISO8601DateFormatter().string(from: startTime).replacingOccurrences(of: ":", with: "-")
        let wavURL = Self.recordingsDir.appendingPathComponent("session-\(stamp).wav")
        let logURL = Self.recordingsDir.appendingPathComponent("session-\(stamp).jsonl")

        try? Self.wavData(pcm).write(to: wavURL)
        // one JSON object per line via JSONEncoder — hand-formatting breaks on
        // backslashes/newlines inside transcript details
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let logText = evts.compactMap { evt -> String? in
            guard let data = try? encoder.encode(evt) else { return nil }
            return String(data: data, encoding: .utf8)
        }.joined(separator: "\n")
        try? logText.write(to: logURL, atomically: true, encoding: .utf8)

        prune(keep: 10)
        return wavURL
    }

    private func prune(keep: Int) {
        let fm = FileManager.default
        func creationDate(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
        }
        guard let files = try? fm.contentsOfDirectory(at: Self.recordingsDir, includingPropertiesForKeys: [.creationDateKey])
            .filter({ $0.pathExtension == "wav" })
            .sorted(by: { creationDate($0) > creationDate($1) })
        else { return }
        for old in files.dropFirst(keep) {
            try? fm.removeItem(at: old)
            try? fm.removeItem(at: old.deletingPathExtension().appendingPathExtension("jsonl"))
        }
    }

    /// 32-bit float WAV of the exact samples the pipeline saw. Int16 rounding was
    /// enough to flip transcripts and counts on replay, so a replay must be bit-exact.
    static func wavData(_ pcm: [Float]) -> Data {
        var data = Data()
        let byteCount = UInt32(pcm.count * 4)
        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46])  // RIFF
        data.appendLE(UInt32(50) + byteCount)  // WAVE + fmt(26) + fact(12) + data header(8)
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45])  // WAVE
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20])  // fmt
        data.appendLE(UInt32(18))      // fmt size (non-PCM carries cbSize)
        data.appendLE(UInt16(3))       // WAVE_FORMAT_IEEE_FLOAT
        data.appendLE(UInt16(1))       // mono
        data.appendLE(UInt32(16000))   // rate
        data.appendLE(UInt32(64000))   // byte rate
        data.appendLE(UInt16(4))       // block align
        data.appendLE(UInt16(32))      // bits
        data.appendLE(UInt16(0))       // cbSize
        data.append(contentsOf: [0x66, 0x61, 0x63, 0x74])  // fact
        data.appendLE(UInt32(4))
        data.appendLE(UInt32(pcm.count))
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61])  // data
        data.appendLE(byteCount)
        pcm.withUnsafeBufferPointer { data.append($0) }  // little-endian on Apple platforms
        return data
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var v = value.littleEndian
        append(UnsafeBufferPointer(start: &v, count: 1))
    }
}
