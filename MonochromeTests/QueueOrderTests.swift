import XCTest
@testable import MonochromeKit

final class QueueOrderTests: XCTestCase {
    func testNextFollowsTheRepeatMode() {
        XCTAssertEqual(QueueOrder.next(after: 0, count: 3, repeat: .off), 1)
        XCTAssertNil(QueueOrder.next(after: 2, count: 3, repeat: .off))
        XCTAssertEqual(QueueOrder.next(after: 2, count: 3, repeat: .all), 0)
        XCTAssertEqual(QueueOrder.next(after: 1, count: 3, repeat: .one), 1)
        XCTAssertNil(QueueOrder.next(after: 0, count: 0, repeat: .all))
    }

    func testSkipIgnoresRepeatOne() {
        XCTAssertEqual(QueueOrder.skip(after: 1, count: 3, repeat: .one), 2)
        XCTAssertEqual(QueueOrder.skip(after: 2, count: 3, repeat: .one), 0)
        XCTAssertNil(QueueOrder.skip(after: 2, count: 3, repeat: .off))
    }

    func testRepeatModeCycles() {
        XCTAssertEqual(RepeatMode.off.next, .all)
        XCTAssertEqual(RepeatMode.all.next, .one)
        XCTAssertEqual(RepeatMode.one.next, .off)
    }

    func testShuffleKeepsTheCurrentItemFirst() {
        var generator = SeededGenerator(seed: 7)
        let items = Array(0..<20)
        let result = QueueOrder.shuffled(items, keeping: 5, using: &generator)
        XCTAssertEqual(result.items.first, 5)
        XCTAssertEqual(result.current, 0)
        XCTAssertEqual(result.items.sorted(), items)
        XCTAssertNotEqual(result.items, [5] + items.filter { $0 != 5 })
    }

    func testUnshuffleRestoresTheOrderAndFollowsTheCurrentItem() {
        let original = ["a", "b", "c", "d"]
        let shuffled = ["c", "a", "d", "b", "e"] // "e" queued after shuffling
        let result = QueueOrder.unshuffled(shuffled, original: original, current: 0) { $0 }
        XCTAssertEqual(result.items, ["a", "b", "c", "d", "e"])
        XCTAssertEqual(result.current, 2)
    }

    func testUnshuffleDropsItemsNoLongerQueued() {
        let result = QueueOrder.unshuffled(["b", "a"], original: ["a", "b", "c"], current: 1) { $0 }
        XCTAssertEqual(result.items, ["a", "b"])
        XCTAssertEqual(result.current, 0)
    }

    func testUpcomingFollowsRepeatMode() {
        XCTAssertEqual(QueueOrder.upcoming(after: 0, count: 5, repeat: .off, limit: 3), [1, 2, 3])
        XCTAssertEqual(QueueOrder.upcoming(after: 3, count: 5, repeat: .off, limit: 3), [4])
        XCTAssertEqual(QueueOrder.upcoming(after: 3, count: 5, repeat: .all, limit: 3), [4, 0, 1])
        XCTAssertEqual(QueueOrder.upcoming(after: 1, count: 3, repeat: .all, limit: 5), [2, 0])
        XCTAssertEqual(QueueOrder.upcoming(after: 0, count: 5, repeat: .one, limit: 3), [])
        XCTAssertEqual(QueueOrder.upcoming(after: 0, count: 1, repeat: .all, limit: 3), [])
    }
}

/// A deterministic generator for shuffle tests (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

}

final class PlayedSourcesTests: XCTestCase {
    private func release(_ id: String) -> Release {
        Release(id: id, title: "R\(id)", artists: [ArtistRef(id: "a", name: "A")], kind: .album, releaseDate: nil)
    }
    private func candidate(_ hash: String) -> TorrentCandidate {
        TorrentCandidate(name: "T", infoHash: hash, size: 1, seeders: 1, leechers: 0, provider: "p")
    }

    func testRecordReplacesAndOrdersByRecency() {
        var s = PlayedSources()
        let t = Track(id: "t1", title: "One", artists: [], duration: 10)
        s.record(trackId: "t1", release: release("r1"), listed: t, candidate: candidate(String(repeating: "a", count: 40)))
        s.record(trackId: "t2", release: release("r1"), listed: t, candidate: candidate(String(repeating: "b", count: 40)))
        s.record(trackId: "t1", release: release("r2"), listed: t, candidate: candidate(String(repeating: "c", count: 40)))
        XCTAssertEqual(s.entries.map(\.trackId), ["t1", "t2"])
        XCTAssertEqual(s.entry(for: "t1")?.release.id, "r2")
        XCTAssertEqual(s.candidate(forRelease: "r1")?.infoHash, String(repeating: "B", count: 40))
    }

    func testForgetAndRoundTrip() throws {
        var s = PlayedSources()
        let t = Track(id: "t1", title: "One", artists: [], duration: 10)
        s.record(trackId: "t1", release: release("r1"), listed: t, candidate: candidate(String(repeating: "a", count: 40)))
        s.record(trackId: "t2", release: release("r2"), listed: t, candidate: candidate(String(repeating: "a", count: 40)))
        let decoded = try JSONDecoder().decode(PlayedSources.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(decoded.entries.count, 2)
        XCTAssertEqual(decoded.entry(for: "t2")?.listed.title, "One")
        s.forget(infoHash: String(repeating: "a", count: 40), releaseId: "r1")
        XCTAssertEqual(s.entries.map(\.trackId), ["t2"])
    }
}

final class InternetArchiveProviderTests: XCTestCase {
    func testParsesItemsWithTorrent() throws {
        let json = """
        {"response":{"docs":[
          {"identifier":"discovery_202507","title":"Discovery (CD Rip)","creator":"Daft Punk","btih":"b23129ae7db496c944f70d20e3e35381bce91efc","item_size":118444400},
          {"identifier":"no-torrent","title":"Random Access Memories","creator":"Daft Punk","item_size":5},
          {"identifier":"gd1977","title":"Grateful Dead Live at Barton Hall on 1977-05-08","creator":["Grateful Dead","Taper"],"btih":"52c3099c2b6ffa703d72c6f89e113e7c659c94c7"}
        ]}}
        """
        let found = try InternetArchiveProvider.parse(Data(json.utf8))
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[0].name, "Daft Punk - Discovery (CD Rip)")
        XCTAssertEqual(found[0].infoHash, "B23129AE7DB496C944F70D20E3E35381BCE91EFC")
        XCTAssertEqual(found[0].torrentURL?.absoluteString, "https://archive.org/download/discovery_202507/discovery_202507_archive.torrent")
        XCTAssertTrue(found[0].magnet.contains("&ws=https://archive.org/download/"))
        XCTAssertTrue(found[0].magnet.contains("bt1.archive.org"))
        XCTAssertEqual(found[1].name, "Grateful Dead Live at Barton Hall on 1977-05-08")
    }

    func testQueryMatchesEveryWordInTitleOrCreator() {
        XCTAssertEqual(InternetArchiveProvider.query("Daft Punk"),
                       "(title:Daft OR creator:Daft) AND (title:Punk OR creator:Punk) AND mediatype:audio")
    }
}
