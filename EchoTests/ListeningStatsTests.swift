import XCTest
@testable import EchoKit

final class ListeningStatsTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Paris")!
        return c
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    private let daft = ArtistRef(id: "27", name: "Daft Punk")
    private let justice = ArtistRef(id: "11", name: "Justice")
    private lazy var oneMoreTime = Track(id: "1", title: "One More Time", artists: [daft], duration: 320)
    private lazy var genesis = Track(id: "2", title: "Genesis", artists: [justice], duration: 234)

    func testThreshold() {
        XCTAssertEqual(ListeningStats.threshold(for: 320), 30)
        XCTAssertEqual(ListeningStats.threshold(for: 40), 20)
        XCTAssertEqual(ListeningStats.threshold(for: 0), 30)
    }

    func testMonthAddsUp() {
        var stats = ListeningStats()
        stats.heard(oneMoreTime, seconds: 300, at: date(2026, 12, 1, 21), calendar: calendar)
        stats.countPlay(oneMoreTime, at: date(2026, 12, 1, 21), calendar: calendar)
        stats.heard(genesis, seconds: 120, at: date(2026, 12, 3, 8), calendar: calendar)
        stats.countPlay(genesis, at: date(2026, 12, 3, 8), calendar: calendar)
        stats.countPlay(oneMoreTime, at: date(2026, 12, 4, 22), calendar: calendar)
        stats.heard(oneMoreTime, seconds: 60, at: date(2026, 11, 30), calendar: calendar)

        let december = stats.summary(.month(year: 2026, month: 12))
        XCTAssertEqual(december.seconds, 420)
        XCTAssertEqual(december.minutes, 7)
        XCTAssertEqual(december.plays, 3)
        XCTAssertEqual(december.days, 3)
        XCTAssertEqual(december.topTracks.map(\.item.id), ["1", "2"])
        XCTAssertEqual(december.topTracks.first?.plays, 2)
        XCTAssertEqual(december.topArtists.map(\.item.name), ["Daft Punk", "Justice"])
        XCTAssertEqual(december.hours[21], 300)
        XCTAssertEqual(december.favouriteDayPart, .evening)

        let year = stats.summary(.year(2026))
        XCTAssertEqual(year.seconds, 480)
        XCTAssertEqual(year.byMonth.map(\.month), ["2026-11", "2026-12"])
        XCTAssertEqual(stats.summary(.all).seconds, 480)
        XCTAssertTrue(stats.summary(.year(2025)).isEmpty)
    }

    func testTracksHeardWithoutAListenAreNotRanked() {
        var stats = ListeningStats()
        stats.heard(genesis, seconds: 10, at: date(2026, 12, 1), calendar: calendar)
        let summary = stats.summary(.all)
        XCTAssertTrue(summary.topTracks.isEmpty)
        XCTAssertEqual(summary.topArtists.map(\.item.name), ["Justice"])
    }

    func testSeedOnceFromEarlierHistory() {
        var stats = ListeningStats()
        stats.heard(genesis, seconds: 100, at: date(2026, 12, 10), calendar: calendar)
        let history = [
            HistoryEntry(track: genesis, playedAt: date(2026, 12, 10, 13)),   // counted already
            HistoryEntry(track: oneMoreTime, playedAt: date(2026, 11, 2)),
        ]
        stats.seed(from: history, calendar: calendar)
        stats.seed(from: history, calendar: calendar)
        XCTAssertEqual(stats.summary(.month(year: 2026, month: 11)).plays, 1)
        XCTAssertEqual(stats.summary(.month(year: 2026, month: 11)).seconds, 320)
        XCTAssertEqual(stats.summary(.month(year: 2026, month: 12)).plays, 0)
    }

    func testSeededSetsCountTenMinutes() {
        var stats = ListeningStats()
        let set = Track(id: "hearthis:1", title: "Live", artists: [justice], duration: 3 * 3600)
        stats.seed(from: [HistoryEntry(track: set, playedAt: date(2026, 12, 1))], calendar: calendar)
        XCTAssertEqual(stats.summary(.all).seconds, ListeningStats.seededListenLimit)
    }

    func testPeriodsHeard() {
        var stats = ListeningStats()
        stats.heard(genesis, seconds: 100, at: date(2025, 3, 1), calendar: calendar)
        stats.heard(genesis, seconds: 100, at: date(2026, 12, 1), calendar: calendar)
        stats.heard(genesis, seconds: 100, at: date(2026, 1, 1), calendar: calendar)
        XCTAssertEqual(stats.monthsHeard.map { "\($0.year)-\($0.month)" }, ["2026-12", "2026-1", "2025-3"])
        XCTAssertEqual(stats.yearsHeard, [2026, 2025])
    }

    func testRoundTrip() throws {
        var stats = ListeningStats()
        stats.heard(genesis, seconds: 100, at: date(2026, 12, 1), calendar: calendar)
        stats.countPlay(genesis, at: date(2026, 12, 1), calendar: calendar)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("stats-\(UUID()).json")
        try stats.save(to: url)
        XCTAssertEqual(ListeningStats.load(from: url), stats)
        try? FileManager.default.removeItem(at: url)
    }
}
