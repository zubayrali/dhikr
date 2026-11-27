import Combine
import DhikrCore
import Foundation

struct HistoryDayDhikrDisplay: Equatable {
    let dhikr: Dhikr?
    let discoveredLabel: String?
    let canSaveDiscovered: Bool
}

/// Small app-shell adapter over DhikrStore + HistoryAnalytics. All aggregation
/// rules stay in DhikrCore; this object only chooses ranges and republishes
/// snapshots for SwiftUI.
@MainActor
final class HistoryViewModel: ObservableObject {
    enum ChartMode: String, CaseIterable, Identifiable {
        case week
        case month

        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    @Published var displayedMonth: Date
    @Published var selectedDate: Date
    @Published var chartMode: ChartMode = .week
    @Published private(set) var allAnalytics = HistoryAnalytics(entries: [])
    @Published private(set) var monthAnalytics = HistoryAnalytics(entries: [])

    let calendar: Calendar
    private let store: DhikrStore

    init(store: DhikrStore = DhikrStore(), referenceDate: Date = Date(), calendar: Calendar = .current) {
        self.store = store
        self.calendar = calendar
        let today = calendar.startOfDay(for: referenceDate)
        self.selectedDate = today
        self.displayedMonth = Self.monthStart(for: today, calendar: calendar)
        reload(referenceDate: referenceDate)
    }

    func reload(referenceDate: Date = Date()) {
        // 1970 is safely before this app's existence. Enumeration is filename-
        // filtered, so the wide range costs no per-day probing.
        let entries = store.dayLogs(in: Date(timeIntervalSince1970: 0)...referenceDate)
        allAnalytics = HistoryAnalytics(entries: entries)
        reloadMonth()
    }

    func reloadMonth() {
        monthAnalytics = HistoryAnalytics(entries: store.dayLogs(monthContaining: displayedMonth))
    }

    var monthGridDates: [Date] {
        HistoryAnalytics.monthGrid(containing: displayedMonth, calendar: calendar)
    }

    var chartDates: [Date] {
        switch chartMode {
        case .week:
            HistoryAnalytics.weekDates(containing: selectedDate, calendar: calendar)
        case .month:
            HistoryAnalytics.monthDates(containing: displayedMonth, calendar: calendar)
        }
    }

    var monthTitle: String {
        displayedMonth.formatted(.dateTime.year().month(.wide))
    }

    func total(on date: Date) -> Int {
        allAnalytics.total(for: date)
    }

    func entry(on date: Date) -> DayLogEntry? {
        allAnalytics.entry(for: date)
    }

    /// History label resolution order: live library first, then the Arabic label
    /// captured when an ephemeral discovery was logged, then the raw id as a
    /// last-resort fallback in the view. An ephemeral row is saveable only while
    /// its exact audible form is not already in the library — otherwise the
    /// phrase was saved after those counts were logged and re-saving would hit
    /// the collision guard.
    static func dayDhikrDisplay(for dhikrId: String, entry: DayLogEntry) -> HistoryDayDhikrDisplay {
        let dhikr = DhikrLibrary.dhikr(dhikrId)
        let label = dhikr == nil ? entry.log.discoveredLabels?[dhikrId] : nil
        let compactLabel = label.map { ArabicNormalize.compact($0) } ?? ""
        let formAlreadyInLibrary = !compactLabel.isEmpty && DhikrLibrary.adhkar.contains { candidate in
            candidate.compactForms.contains(compactLabel)
        }
        return HistoryDayDhikrDisplay(
            dhikr: dhikr,
            discoveredLabel: label,
            canSaveDiscovered: dhikr == nil
                && dhikrId.hasPrefix("discovered-")
                && label != nil
                && !formAlreadyInLibrary
        )
    }

    func intensity(on date: Date) -> Double {
        // Month color is relative to the user's own maximum within the visible
        // month, not a fixed target or streak score.
        guard monthAnalytics.maximumDayTotal > 0 else { return 0 }
        return Double(total(on: date)) / Double(monthAnalytics.maximumDayTotal)
    }

    func isInDisplayedMonth(_ date: Date) -> Bool {
        calendar.isDate(date, equalTo: displayedMonth, toGranularity: .month)
    }

    func isToday(_ date: Date) -> Bool {
        calendar.isDateInToday(date)
    }

    func isSelected(_ date: Date) -> Bool {
        calendar.isDate(date, inSameDayAs: selectedDate)
    }

    func select(_ date: Date) {
        let day = calendar.startOfDay(for: date)
        selectedDate = day
        if !isInDisplayedMonth(day) {
            displayedMonth = Self.monthStart(for: day, calendar: calendar)
            reloadMonth()
        }
    }

    func shiftMonth(by delta: Int) {
        guard let next = calendar.date(byAdding: .month, value: delta, to: displayedMonth) else { return }
        displayedMonth = Self.monthStart(for: next, calendar: calendar)
        selectedDate = displayedMonth
        reloadMonth()
    }

    func goToToday(referenceDate: Date = Date()) {
        let today = calendar.startOfDay(for: referenceDate)
        displayedMonth = Self.monthStart(for: today, calendar: calendar)
        selectedDate = today
        reloadMonth()
    }

    static func monthStart(for date: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
    }
}
