import Foundation

/// Pure aggregation for the history surface. It performs no IO: DhikrStore
/// enumerates existing day files, this type turns them into mirror-style facts
/// (totals, relative intensity, per-dhikr ordering, streaks) that the UI renders.
public struct HistoryAnalytics: Sendable, Equatable {
    public struct DhikrCount: Sendable, Equatable {
        public let dhikrId: String
        public let count: Int
        public let fractionOfTotal: Double

        public init(dhikrId: String, count: Int, fractionOfTotal: Double) {
            self.dhikrId = dhikrId
            self.count = count
            self.fractionOfTotal = fractionOfTotal
        }
    }

    /// Sorted ascending by date. Missing days are simply absent; the UI owns
    /// rendering neutral empty cells for them.
    public let entries: [DayLogEntry]
    public let totalCount: Int
    public let activeDays: Int
    public let maximumDayTotal: Int
    public let perDhikr: [DhikrCount]

    private let byDayKey: [String: DayLogEntry]

    public init(entries: [DayLogEntry]) {
        let sorted = entries.sorted { $0.date < $1.date }
        self.entries = sorted
        self.totalCount = sorted.reduce(0) { $0 + $1.log.total }
        self.activeDays = sorted.filter { $0.log.total > 0 }.count
        self.maximumDayTotal = sorted.map(\.log.total).max() ?? 0
        self.byDayKey = Dictionary(
            sorted.map { (Self.dayKey($0.date, calendar: .current), $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        var totals: [String: Int] = [:]
        for entry in sorted {
            for (dhikrId, count) in entry.log.totalByDhikr where count > 0 {
                totals[dhikrId, default: 0] += count
            }
        }
        let total = max(self.totalCount, 1)
        self.perDhikr = totals.map { dhikrId, count in
            DhikrCount(
                dhikrId: dhikrId,
                count: count,
                fractionOfTotal: Double(count) / Double(total)
            )
        }
        .sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.dhikrId < $1.dhikrId
        }
    }

    public func entry(for date: Date) -> DayLogEntry? {
        byDayKey[Self.dayKey(date, calendar: .current)]
    }

    public func total(for date: Date) -> Int {
        entry(for: date)?.log.total ?? 0
    }

    /// Calendar color intensity is always relative to the user's own best day
    /// in the loaded range — a mirror scale, not a score or target.
    public func intensity(for date: Date) -> Double {
        guard maximumDayTotal > 0 else { return 0 }
        return Double(total(for: date)) / Double(maximumDayTotal)
    }

    /// Consecutive active days ending at `referenceDate`, with the same humane
    /// rule as DhikrStore.streak: today may still be empty if yesterday was active.
    /// The result is bounded by the entries supplied to this analytics instance.
    public func streak(referenceDate: Date = Date(), calendar: Calendar = .current) -> Int {
        let activeKeys = Set(entries.filter { $0.log.total > 0 }.map {
            Self.dayKey($0.date, calendar: calendar)
        })
        guard !activeKeys.isEmpty else { return 0 }

        var day = calendar.startOfDay(for: referenceDate)
        if !activeKeys.contains(Self.dayKey(day, calendar: calendar)) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day) else { return 0 }
            day = yesterday
        }

        var count = 0
        while activeKeys.contains(Self.dayKey(day, calendar: calendar)) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }

    /// Fixed 6×7 month grid. Dates are start-of-day values and may include days
    /// from adjacent months; rendering decides whether they are in the displayed
    /// month. Calendar arithmetic is used rather than 86400-second increments so
    /// DST transitions cannot duplicate or skip days.
    public static func monthGrid(containing date: Date, calendar: Calendar = .current) -> [Date] {
        guard let month = calendar.dateInterval(of: .month, for: date) else { return [] }
        let first = calendar.startOfDay(for: month.start)
        let weekday = calendar.component(.weekday, from: first)
        let offset = (weekday - calendar.firstWeekday + 7) % 7
        return (0..<42).compactMap { index in
            calendar.date(byAdding: .day, value: index - offset, to: first)
                .map { calendar.startOfDay(for: $0) }
        }
    }

    /// The actual dates inside a calendar month, without adjacent-grid padding.
    public static func monthDates(containing date: Date, calendar: Calendar = .current) -> [Date] {
        guard let month = calendar.dateInterval(of: .month, for: date) else { return [] }
        var dates: [Date] = []
        var day = calendar.startOfDay(for: month.start)
        let end = calendar.startOfDay(for: month.end)
        while day < end {
            dates.append(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = calendar.startOfDay(for: next)
        }
        return dates
    }

    /// The seven dates of the locale-aware week containing `date`.
    public static func weekDates(containing date: Date, calendar: Calendar = .current) -> [Date] {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: date) else { return [] }
        let first = calendar.startOfDay(for: week.start)
        return (0..<7).compactMap { index in
            calendar.date(byAdding: .day, value: index, to: first)
                .map { calendar.startOfDay(for: $0) }
        }
    }

    private static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return "" }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }
}
