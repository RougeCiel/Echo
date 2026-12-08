import XCTest
@testable import MonochromeKit

final class AutoplayTests: XCTestCase {
    private func t(_ id: String, _ title: String, by artist: String) -> Track {
        Track(id: id, title: title, artists: [ArtistRef(id: artist, name: "Artist \(artist)")], releaseId: "r\(id)")
    }

    func testExtendsNearTheEndUnlessRepeating() {
        XCTAssertFalse(Autoplay.shouldExtend(index: 0, count: 10, repeat: .off))
        XCTAssertTrue(Autoplay.shouldExtend(index: 8, count: 10, repeat: .off))
        XCTAssertTrue(Autoplay.shouldExtend(index: 0, count: 1, repeat: .off))
        XCTAssertFalse(Autoplay.shouldExtend(index: 9, count: 10, repeat: .all))
        XCTAssertFalse(Autoplay.shouldExtend(index: 9, count: 10, repeat: .one))
    }

    func testSeedsAreRecentDistinctArtists() {
        let q = [t("1", "a", by: "A"), t("2", "b", by: "B"), t("3", "c", by: "B"), t("4", "d", by: "C"), t("5", "e", by: "D")]
        XCTAssertEqual(Autoplay.seeds(from: q, upTo: 3), ["C", "B", "A"])
        XCTAssertEqual(Autoplay.seeds(from: q, upTo: 1, limit: 5), ["B", "A"])
        XCTAssertEqual(Autoplay.seeds(from: q, upTo: 9), [])
    }

    func testPickSkipsQueuedTracksAndSpreadsArtists() {
        let queue = [t("1", "One More Time", by: "A")]
        let candidates = [
            t("1", "One More Time", by: "A"),               // same id
            t("9", "One More Time (Radio Edit)", by: "A"),  // same song
            t("2", "Aerodynamic", by: "A"), t("3", "Voyager", by: "A"), t("4", "Digital Love", by: "A"), t("5", "Too Long", by: "A"),
            t("6", "Genesis", by: "B"), t("7", "Phantom", by: "B"),
            t("8", "Divine", by: "C"),
        ]
        let picked = Autoplay.pick(candidates, excluding: queue, limit: 10).map(\.id)
        XCTAssertEqual(picked, ["2", "6", "8", "3", "7", "4"])
        XCTAssertEqual(Autoplay.pick(candidates, excluding: queue, limit: 2).map(\.id), ["2", "6"])
    }

    func testMergeInterleaves() {
        let a = [t("1", "a", by: "A"), t("2", "b", by: "A"), t("3", "c", by: "A")]
        let b = [t("4", "d", by: "B")]
        XCTAssertEqual(Autoplay.merge([a, b]).map(\.id), ["1", "4", "2", "3"])
    }
}
