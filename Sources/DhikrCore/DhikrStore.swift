import Foundation

/// A session interrupted mid-way — the "where you stopped" state.
public struct PersistedSession: Codable, Sendable, Equatable {
    public let setId: String
    public let setName: String
    public let counts: [Int]
    public let targets: [Int]
    public let currentStep: Int
    public let startedAt: Date
    public var lastActiveAt: Date
    /// Structural step identity — survives hyphenated dhikr ids, unlike parsing
    /// setId ("single-subhanallah-wabihamdih-100" split on "-" loses everything
    /// after the first hyphen). Optional: absent in saves written before it existed.
    public var dhikrIds: [String]?
    /// tagged-union discriminator (spec section 5): nil/"guided" = guided session
    /// (all legacy saves), "freeform" = free-form session — blocks live in
    /// freeformBlocks and counts/targets/currentStep are unused
    public var mode: String?
    public var freeformBlocks: [FreeformBlock]?
    /// per-dhikr watermark for free-form delta-logging, keyed by dhikrId
    /// (counts are per-step indexed in guided mode; free-form has no steps)
    public var freeformLoggedTotals: [String: Int]?
    /// Watermark: how much of each step's count was already logged to DayLog by a
    /// previous finalize. Without it, End→Resume→End logs the resumed counts twice.
    public var loggedCounts: [Int]?

    public init(setId: String, setName: String, counts: [Int], targets: [Int], currentStep: Int, startedAt: Date, lastActiveAt: Date, dhikrIds: [String]? = nil, loggedCounts: [Int]? = nil, mode: String? = nil, freeformBlocks: [FreeformBlock]? = nil, freeformLoggedTotals: [String: Int]? = nil) {
        self.mode = mode
        self.freeformBlocks = freeformBlocks
        self.freeformLoggedTotals = freeformLoggedTotals
        self.setId = setId
        self.setName = setName
        self.counts = counts
        self.targets = targets
        self.currentStep = currentStep
        self.startedAt = startedAt
        self.lastActiveAt = lastActiveAt
        self.dhikrIds = dhikrIds
        self.loggedCounts = loggedCounts
    }
}

/// Per-day aggregate counts, keyed by yyyy-MM-dd.
/// User-configured library additions — custom phrases and composed routines.
/// Builtins are immutable seeds; this layer is purely additive and fully
/// user-controlled. Detection treats these as pure data: a custom dhikr is
/// extractable, decodable, and block-counted exactly like a builtin.
public struct UserLibrary: Codable, Sendable, Equatable {
    public var customAdhkar: [Dhikr]
    public var customSets: [DhikrSet]
    public init(customAdhkar: [Dhikr] = [], customSets: [DhikrSet] = []) {
        self.customAdhkar = customAdhkar
        self.customSets = customSets
    }
}

public struct FreeformBlock: Codable, Sendable, Equatable {
    public let id: Int
    public let dhikrId: String
    public var count: Int
    public var discoveredArabic: String?
    /// Ephemeral consensus control state is duplicated on each block of the
    /// same discovery because the existing persistence schema is block-shaped.
    /// Restore consumes the first non-nil value per dhikr id.
    public var discoveryLocked: Bool?
    public var discoveryConverged: Bool?
    public var discoverySamples: [String]?
    /// Original birth surfaces retained only as suppression aliases. They are
    /// never user-library variants and never become independent discoveries
    /// after refinement or manual correction.
    public var discoveryBirthCompacts: [String]?

    public init(
        id: Int,
        dhikrId: String,
        count: Int,
        discoveredArabic: String? = nil,
        discoveryLocked: Bool? = nil,
        discoveryConverged: Bool? = nil,
        discoverySamples: [String]? = nil,
        discoveryBirthCompacts: [String]? = nil
    ) {
        self.id = id
        self.dhikrId = dhikrId
        self.count = count
        self.discoveredArabic = discoveredArabic
        self.discoveryLocked = discoveryLocked
        self.discoveryConverged = discoveryConverged
        self.discoverySamples = discoverySamples
        self.discoveryBirthCompacts = discoveryBirthCompacts
    }
}

public struct DayLog: Codable, Sendable, Equatable {
    public var totalByDhikr: [String: Int]
    public var total: Int
    public var discoveredLabels: [String: String]?

    public init(totalByDhikr: [String: Int], total: Int, discoveredLabels: [String: String]? = nil) {
        self.totalByDhikr = totalByDhikr
        self.total = total
        self.discoveredLabels = discoveredLabels
    }
}

/// One existing day file, normalized to the local calendar day it represents.
public struct DayLogEntry: Sendable, Equatable {
    public let date: Date
    public let log: DayLog

    public init(date: Date, log: DayLog) {
        self.date = date
        self.log = log
    }
}

/// JSON-file persistence in ~/Library/Application Support/Dhikr/.
/// Simple by design — the MVP store. Atomic writes via temp+rename.
public final class DhikrStore: Sendable {

    private let dir: URL

    public init(dir: URL? = nil) {
        if let dir {
            self.dir = dir
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.dir = base.appendingPathComponent("Dhikr", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.dir, withIntermediateDirectories: true)
    }

    // MARK: - unfinished session

    public func saveUnfinished(_ session: PersistedSession) {
        write(session, to: "unfinished-session.json")
    }

    public func loadUnfinished() -> PersistedSession? {
        read(PersistedSession.self, from: "unfinished-session.json")
    }

    public func clearUnfinished() {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("unfinished-session.json"))
    }

    // MARK: - day logs

    public func logCounts(_ byDhikr: [String: Int], discoveredLabels: [String: String] = [:], on date: Date = Date()) {
        let key = Self.dayKey(date)
        var log = read(DayLog.self, from: "day-\(key).json") ?? DayLog(totalByDhikr: [:], total: 0)
        for (id, n) in byDhikr {
            log.totalByDhikr[id, default: 0] += n
            log.total += n
        }
        if !discoveredLabels.isEmpty {
            var labels = log.discoveredLabels ?? [:]
            for (id, label) in discoveredLabels {
                labels[id] = label
            }
            log.discoveredLabels = labels
        }
        write(log, to: "day-\(key).json")
    }

    /// Refresh display labels for already-logged ephemeral discoveries without
    /// altering counts. Never creates a day file: labels are coherence metadata,
    /// not activity evidence.
    public func updateDiscoveredLabels(_ discoveredLabels: [String: String], on date: Date = Date()) {
        guard !discoveredLabels.isEmpty else { return }
        let name = "day-\(Self.dayKey(date)).json"
        guard var log = read(DayLog.self, from: name) else { return }
        var labels = log.discoveredLabels ?? [:]
        var changed = false
        for (id, label) in discoveredLabels where log.totalByDhikr[id] != nil || labels[id] != nil {
            if labels[id] != label {
                labels[id] = label
                changed = true
            }
        }
        guard changed else { return }
        log.discoveredLabels = labels
        write(log, to: name)
    }

    /// Merge free-form logging watermarks by addition. Merged blocks represent
    /// one underlying recitation, so their already-logged totals must move
    /// together rather than being overwritten or double-logged later.
    public static func mergeLoggedWatermark(_ watermark: inout [String: Int], from sourceId: String, into targetId: String) {
        guard sourceId != targetId, let logged = watermark.removeValue(forKey: sourceId) else { return }
        watermark[targetId, default: 0] += logged
    }

    public func loadUserLibrary() -> UserLibrary {
        read(UserLibrary.self, from: "user-library.json") ?? UserLibrary()
    }

    public func saveUserLibrary(_ library: UserLibrary) {
        write(library, to: "user-library.json")
    }

    public func dayLog(for date: Date = Date()) -> DayLog {
        read(DayLog.self, from: "day-\(Self.dayKey(date)).json") ?? DayLog(totalByDhikr: [:], total: 0)
    }

    /// Read-only enumeration of existing day files inside an inclusive date range.
    /// Filenames are the index: ISO day keys sort lexicographically, so no database
    /// or per-day probing is needed. Malformed files are ignored rather than
    /// treated as empty days — absence and corruption must remain distinguishable.
    public func dayLogs(in range: ClosedRange<Date>) -> [DayLogEntry] {
        let startKey = Self.dayKey(range.lowerBound)
        let endKey = Self.dayKey(range.upperBound)
        guard startKey <= endKey,
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path)
        else { return [] }

        return names.compactMap { name -> DayLogEntry? in
            guard name.hasPrefix("day-"), name.hasSuffix(".json") else { return nil }
            let key = String(name.dropFirst("day-".count).dropLast(".json".count))
            guard key.count == 10, key >= startKey, key <= endKey,
                  let date = Self.date(forDayKey: key),
                  let log = read(DayLog.self, from: name)
            else { return nil }
            return DayLogEntry(date: date, log: log)
        }
        .sorted { $0.date < $1.date }
    }

    /// Existing day files for the calendar month containing `date`.
    public func dayLogs(monthContaining date: Date) -> [DayLogEntry] {
        let calendar = Calendar.current
        guard let interval = calendar.dateInterval(of: .month, for: date),
              let lastDay = calendar.date(byAdding: .day, value: -1, to: interval.end)
        else { return [] }
        return dayLogs(in: interval.start...lastDay)
    }

    /// Consecutive days with total > 0 ending today or yesterday.
    public func streak(referenceDate: Date = Date()) -> Int {
        var count = 0
        var day = referenceDate
        // allow today to be empty if yesterday wasn't (streak unbroken until tomorrow)
        if dayLog(for: day).total == 0 {
            day = Calendar.current.date(byAdding: .day, value: -1, to: day)!
        }
        while dayLog(for: day).total > 0 {
            count += 1
            guard let prev = Calendar.current.date(byAdding: .day, value: -1, to: day) else { break }
            day = prev
        }
        return count
    }

    public static func dayKey(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: date)
    }

    private static func date(forDayKey key: String) -> Date? {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.isLenient = false
        return f.date(from: key)
    }

    // MARK: - io

    private func write<T: Encodable>(_ value: T, to name: String) {
        do {
            let data = try JSONEncoder().encode(value)
            let tmp = dir.appendingPathComponent(name + ".tmp")
            try data.write(to: tmp)
            _ = try? FileManager.default.replaceItemAt(dir.appendingPathComponent(name), withItemAt: tmp)
            if FileManager.default.fileExists(atPath: tmp.path) {
                try? data.write(to: dir.appendingPathComponent(name), options: .atomic)
                try? FileManager.default.removeItem(at: tmp)
            }
        } catch {
            NSLog("DhikrStore write failed: \(error)")
        }
    }

    private func read<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        let url = dir.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
