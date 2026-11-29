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

    // MARK: - open-set persistence compatibility

    func testLegacyUserLibraryJSONWithoutOriginDecodesUnchanged() throws {
        let json = """
        {"customAdhkar":[{"id":"custom-rabbi-zidni","arabic":"رب زدني علما","transliteration":"Rabbi zidni ilman","defaultTarget":100,"variants":[]}],"customSets":[]}
        """

        let library = try JSONDecoder().decode(UserLibrary.self, from: Data(json.utf8))

        XCTAssertEqual(library.customAdhkar.count, 1)
        XCTAssertEqual(library.customAdhkar[0].id, "custom-rabbi-zidni")
        XCTAssertNil(library.customAdhkar[0].origin)
    }

    func testLegacyUserLibraryJSONWithoutRequiresRepetitionDecodesAsFalse() throws {
        let json = """
        {"customAdhkar":[{"id":"custom-rabbi-zidni","arabic":"رب زدني علما","transliteration":"Rabbi zidni ilman","defaultTarget":100,"variants":[]}],"customSets":[]}
        """

        let library = try JSONDecoder().decode(UserLibrary.self, from: Data(json.utf8))

        XCTAssertEqual(library.customAdhkar.first?.requiresRepetition, false)
    }

    func testDiscoveredOriginRoundTripsThroughUserLibrary() {
        let store = tempStore()
        let discovered = Dhikr(
            id: "custom-rabbi-zidni",
            arabic: "رب زدني علما",
            transliteration: "Rabbi zidni ilman",
            defaultTarget: 100,
            origin: .discovered
        )
        store.saveUserLibrary(UserLibrary(customAdhkar: [discovered]))

        let restored = store.loadUserLibrary()

        XCTAssertEqual(restored.customAdhkar, [discovered])
        XCTAssertEqual(restored.customAdhkar.first?.origin, .discovered)
    }

    func testLegacyFreeformBlockJSONWithoutDiscoveredArabicDecodesUnchanged() throws {
        let json = #"{"id":3,"dhikrId":"discovered-abc123","count":7}"#

        let block = try JSONDecoder().decode(FreeformBlock.self, from: Data(json.utf8))

        XCTAssertEqual(block.id, 3)
        XCTAssertEqual(block.dhikrId, "discovered-abc123")
        XCTAssertEqual(block.count, 7)
        XCTAssertNil(block.discoveredArabic)
    }

    func testLegacyFreeformSessionJSONWithoutDiscoveredArabicDecodesUnchanged() throws {
        let json = """
        {"setId":"freeform","setName":"Free listening","counts":[],"targets":[],"currentStep":0,"startedAt":100,"lastActiveAt":200,"mode":"freeform","freeformBlocks":[{"id":1,"dhikrId":"subhanallah","count":10}],"freeformLoggedTotals":{"subhanallah":4}}
        """

        let session = try JSONDecoder().decode(PersistedSession.self, from: Data(json.utf8))

        XCTAssertEqual(session.mode, "freeform")
        XCTAssertEqual(session.freeformBlocks?.count, 1)
        XCTAssertEqual(session.freeformBlocks?.first?.dhikrId, "subhanallah")
        XCTAssertNil(session.freeformBlocks?.first?.discoveredArabic)
        XCTAssertEqual(session.freeformLoggedTotals?["subhanallah"], 4)
    }

    func testFreeformBlockDiscoveredArabicRoundTripsThroughUnfinishedSession() {
        let store = tempStore()
        let block = FreeformBlock(
            id: 1,
            dhikrId: "discovered-abc123",
            count: 8,
            discoveredArabic: "رب زدني علما"
        )
        let session = PersistedSession(
            setId: "freeform",
            setName: "Free listening",
            counts: [],
            targets: [],
            currentStep: 0,
            startedAt: Date(timeIntervalSince1970: 100),
            lastActiveAt: Date(timeIntervalSince1970: 200),
            mode: "freeform",
            freeformBlocks: [block],
            freeformLoggedTotals: ["discovered-abc123": 4]
        )

        store.saveUnfinished(session)

        XCTAssertEqual(store.loadUnfinished(), session)
        XCTAssertEqual(store.loadUnfinished()?.freeformBlocks?.first?.discoveredArabic, "رب زدني علما")
    }

    func testLegacyDayLogJSONWithoutDiscoveredLabelsDecodesUnchanged() throws {
        let json = #"{"totalByDhikr":{"discovered-abc123":5},"total":5}"#

        let log = try JSONDecoder().decode(DayLog.self, from: Data(json.utf8))

        XCTAssertEqual(log.totalByDhikr["discovered-abc123"], 5)
        XCTAssertEqual(log.total, 5)
        XCTAssertNil(log.discoveredLabels)
    }

    func testLogCountsPersistsDiscoveredLabelsWithoutAffectingTotals() {
        let store = tempStore()
        store.logCounts(
            ["discovered-abc123": 5],
            discoveredLabels: ["discovered-abc123": "رب زدني علما"]
        )
        store.logCounts(["subhanallah": 2])

        let log = store.dayLog()

        XCTAssertEqual(log.totalByDhikr["discovered-abc123"], 5)
        XCTAssertEqual(log.totalByDhikr["subhanallah"], 2)
        XCTAssertEqual(log.total, 7)
        XCTAssertEqual(log.discoveredLabels?["discovered-abc123"], "رب زدني علما")
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day))!
    }
    func testUpdateDiscoveredLabelsRefreshesExistingDayLogWithoutChangingTotals() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DhikrStore(dir: dir)
        let date = Date(timeIntervalSince1970: 1_764_201_600)

        store.logCounts(["discovered-abc": 5], discoveredLabels: ["discovered-abc": "استغفر الله العظيم الا الله غفور"], on: date)
        store.updateDiscoveredLabels(["discovered-abc": "استغفر الله العظيم ان الله غفور رحيم"], on: date)

        let log = store.dayLog(for: date)
        XCTAssertEqual(log.total, 5)
        XCTAssertEqual(log.totalByDhikr["discovered-abc"], 5)
        XCTAssertEqual(log.discoveredLabels?["discovered-abc"], "استغفر الله العظيم ان الله غفور رحيم")
    }

    func testUpdateDiscoveredLabelsIsNoOpWhenDayFileDoesNotExist() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DhikrStore(dir: dir)
        let date = Date(timeIntervalSince1970: 1_764_201_600)

        store.updateDiscoveredLabels(["discovered-abc": "رب زدني علما"], on: date)

        let log = store.dayLog(for: date)
        XCTAssertEqual(log.total, 0)
        XCTAssertNil(log.discoveredLabels)
    }

    func testMergeDiscoveredWatermarksSumWithoutDoubleLogging() {
        var watermark: [String: Int] = ["discovered-a": 4, "discovered-b": 7]
        DhikrStore.mergeLoggedWatermark(&watermark, from: "discovered-a", into: "discovered-b")

        XCTAssertNil(watermark["discovered-a"])
        XCTAssertEqual(watermark["discovered-b"], 11)
    }

    func testDiscoveryConsensusMetadataRoundTripsThroughUnfinishedSession() throws {
        let store = tempStore()
        let block = FreeformBlock(
            id: 1,
            dhikrId: "discovered-abc123",
            count: 8,
            discoveredArabic: "رب زدني علما نافعا",
            discoveryLocked: true,
            discoveryConverged: false,
            discoverySamples: ["رب زدني علما", "رب زدني علما نافعا"],
            discoveryBirthCompacts: [ArabicNormalize.compact("رب زدني علما")]
        )
        let session = PersistedSession(
            setId: "freeform",
            setName: "Free listening",
            counts: [],
            targets: [],
            currentStep: 0,
            startedAt: Date(timeIntervalSince1970: 100),
            lastActiveAt: Date(timeIntervalSince1970: 200),
            mode: "freeform",
            freeformBlocks: [block],
            freeformLoggedTotals: ["discovered-abc123": 4]
        )

        store.saveUnfinished(session)

        XCTAssertEqual(store.loadUnfinished(), session)
        XCTAssertEqual(store.loadUnfinished()?.freeformBlocks?.first?.discoveryLocked, true)
        XCTAssertEqual(store.loadUnfinished()?.freeformBlocks?.first?.discoverySamples?.count, 2)
    }

}
