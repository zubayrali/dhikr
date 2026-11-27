import XCTest
@testable import DhikrCore

final class HistoryAnalyticsTests: XCTestCase {

    func testSummaryAggregatesTotalsActiveDaysMaximumAndPerDhikrRanking() {
        let analytics = HistoryAnalytics(entries: [
            entry(2026, 11, 1, ["subhanallah": 33, "salawat": 10]),
            entry(2026, 11, 2, [:]),
            entry(2026, 11, 3, ["subhanallah": 67, "istighfar": 100]),
        ])

        XCTAssertEqual(analytics.totalCount, 210)
        XCTAssertEqual(analytics.activeDays, 2)
        XCTAssertEqual(analytics.maximumDayTotal, 167)
        XCTAssertEqual(analytics.perDhikr.map(\.dhikrId), ["istighfar", "subhanallah", "salawat"])
        XCTAssertEqual(analytics.perDhikr.map(\.count), [100, 100, 10])
        XCTAssertEqual(analytics.perDhikr.first?.fractionOfTotal ?? 0, 100.0 / 210.0, accuracy: 0.0001)
    }

    func testIntensityIsRelativeToUsersOwnMaximumDay() {
        let analytics = HistoryAnalytics(entries: [
            entry(2026, 11, 1, ["subhanallah": 25]),
            entry(2026, 11, 2, ["subhanallah": 100]),
        ])

        XCTAssertEqual(analytics.intensity(for: day(2026, 11, 1)), 0.25, accuracy: 0.0001)
        XCTAssertEqual(analytics.intensity(for: day(2026, 11, 2)), 1.0, accuracy: 0.0001)
        XCTAssertEqual(analytics.intensity(for: day(2026, 11, 3)), 0)
    }

    func testEmptyHistoryHasNeutralZeroValues() {
        let analytics = HistoryAnalytics(entries: [])

        XCTAssertEqual(analytics.totalCount, 0)
        XCTAssertEqual(analytics.activeDays, 0)
        XCTAssertEqual(analytics.maximumDayTotal, 0)
        XCTAssertTrue(analytics.perDhikr.isEmpty)
        XCTAssertEqual(analytics.intensity(for: Date()), 0)
        XCTAssertEqual(analytics.streak(referenceDate: Date()), 0)
    }

    func testStreakAllowsTodayToStillBeEmpty() {
        let reference = day(2026, 11, 4)
        let analytics = HistoryAnalytics(entries: [
            entry(2026, 11, 2, ["subhanallah": 10]),
            entry(2026, 11, 3, ["subhanallah": 10]),
        ])

        XCTAssertEqual(analytics.streak(referenceDate: reference), 2)
    }

    func testStreakBreaksOnFirstInactiveDay() {
        let reference = day(2026, 11, 5)
        let analytics = HistoryAnalytics(entries: [
            entry(2026, 11, 2, ["subhanallah": 10]),
            entry(2026, 11, 4, ["subhanallah": 10]),
            entry(2026, 11, 5, ["subhanallah": 10]),
        ])

        XCTAssertEqual(analytics.streak(referenceDate: reference), 2)
    }

    func testMonthGridIsExactlyFortyTwoDaysAndHonorsFirstWeekday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2  // Monday

        let dates = HistoryAnalytics.monthGrid(containing: day(2026, 11, 15, calendar: calendar), calendar: calendar)

        XCTAssertEqual(dates.count, 42)
        XCTAssertEqual(calendar.component(.weekday, from: dates[0]), 2)
        XCTAssertEqual(calendar.component(.weekday, from: dates[6]), 1)
        XCTAssertTrue(dates.contains(day(2026, 11, 1, calendar: calendar)))
        XCTAssertTrue(dates.contains(day(2026, 11, 30, calendar: calendar)))
    }

    func testMonthDatesContainOnlyDaysInsideMonth() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!

        let dates = HistoryAnalytics.monthDates(containing: day(2026, 11, 15, calendar: calendar), calendar: calendar)

        XCTAssertEqual(dates.count, 30)
        XCTAssertEqual(dates.first, day(2026, 11, 1, calendar: calendar))
        XCTAssertEqual(dates.last, day(2026, 11, 30, calendar: calendar))
    }

    func testWeekDatesContainSevenDaysStartingAtLocaleWeekStart() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2

        let dates = HistoryAnalytics.weekDates(containing: day(2026, 11, 26, calendar: calendar), calendar: calendar)

        XCTAssertEqual(dates.count, 7)
        XCTAssertEqual(dates.first, day(2026, 11, 23, calendar: calendar))
        XCTAssertEqual(dates.last, day(2026, 11, 29, calendar: calendar))
    }

    private func entry(_ year: Int, _ month: Int, _ day: Int, _ totals: [String: Int]) -> DayLogEntry {
        DayLogEntry(
            date: self.day(year, month, day),
            log: DayLog(totalByDhikr: totals, total: totals.values.reduce(0, +))
        )
    }

    private func day(_ year: Int, _ month: Int, _ day: Int, calendar: Calendar = .current) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}
