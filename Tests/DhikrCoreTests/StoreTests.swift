import XCTest
@testable import DhikrCore

final class StoreTests: XCTestCase {

    func tempStore() -> DhikrStore {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return DhikrStore(dir: tmp)
    }

    func testUnfinishedRoundTrip() {
        let store = tempStore()
        let s = PersistedSession(setId: "tasbih-after-prayer", setName: "Tasbih after prayer",
                                 counts: [33, 20, 0], targets: [33, 33, 34], currentStep: 1,
                                 startedAt: Date(), lastActiveAt: Date())
        store.saveUnfinished(s)
        XCTAssertEqual(store.loadUnfinished(), s)
        store.clearUnfinished()
        XCTAssertNil(store.loadUnfinished())
    }

    func testDayLogAccumulates() {
        let store = tempStore()
        store.logCounts(["subhanallah": 33])
        store.logCounts(["subhanallah": 10, "salawat": 5])
        let log = store.dayLog()
        XCTAssertEqual(log.totalByDhikr["subhanallah"], 43)
        XCTAssertEqual(log.totalByDhikr["salawat"], 5)
        XCTAssertEqual(log.total, 48)
    }

    func testStreakCountsConsecutiveDays() {
        let store = tempStore()
        let today = Date()
        store.logCounts(["subhanallah": 5], on: today)
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today)!
        store.logCounts(["subhanallah": 5], on: yesterday)
        XCTAssertEqual(store.streak(referenceDate: today), 2)
    }

    func testStreakZeroWhenNoActivity() {
        let store = tempStore()
        XCTAssertEqual(store.streak(), 0)
    }

    func testDayLogsInRangeReturnsSortedExistingLogsOnly() {
        let store = tempStore()
        let nov2 = day(2026, 11, 2)
        let nov3 = day(2026, 11, 3)
        let nov4 = day(2026, 11, 4)
        let nov10 = day(2026, 11, 10)
        store.logCounts(["subhanallah": 33], on: nov3)
        store.logCounts(["salawat": 10], on: nov4)
        store.logCounts(["istighfar": 100], on: nov10)

        let entries = store.dayLogs(in: nov2...nov4)

        XCTAssertEqual(entries.map { DhikrStore.dayKey($0.date) }, ["2026-11-03", "2026-11-04"])
        XCTAssertEqual(entries.first?.log.totalByDhikr["subhanallah"], 33)
        XCTAssertEqual(entries.last?.log.totalByDhikr["salawat"], 10)
    }

    func testDayLogsMonthContainingReturnsOnlyThatMonth() {
        let store = tempStore()
        store.logCounts(["subhanallah": 33], on: day(2026, 10, 31))
        store.logCounts(["salawat": 10], on: day(2026, 11, 1))
        store.logCounts(["istighfar": 100], on: day(2026, 11, 30))
        store.logCounts(["tahlil": 20], on: day(2026, 12, 1))

        let entries = store.dayLogs(monthContaining: day(2026, 11, 15))

        XCTAssertEqual(entries.map { DhikrStore.dayKey($0.date) }, ["2026-11-01", "2026-11-30"])
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day))!
    }
}
