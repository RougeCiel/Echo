import XCTest
@testable import EchoKit

final class PlaybackSnapshotTests: XCTestCase {
    // Whole seconds: `Track` writes its duration in ms and reads it back by size.
    private func t(_ id: String, _ duration: TimeInterval = 200) -> Track {
        Track(id: id, title: "Title \(id)", artists: [ArtistRef(id: "a\(id)", name: "Artist \(id)")],
              releaseId: "r\(id)", artworkURL: URL(string: "https://example.com/\(id).jpg"), duration: duration)
    }

    private func make(_ queue: [Track], index: Int?, elapsed: TimeInterval = 0, duration: TimeInterval = 200,
                      resume: (trackId: String, offset: TimeInterval)? = nil, shuffled: Bool = false,
                      original: [Track] = [], autoplay: Set<String> = [],
                      radio: PlaybackSnapshot.Radio? = nil) -> PlaybackSnapshot? {
        PlaybackSnapshot.make(queue: queue, index: index, elapsed: elapsed, duration: duration, pendingResume: resume,
                              isShuffled: shuffled, originalQueue: original, autoplayIds: autoplay, radio: radio,
                              now: Date(timeIntervalSince1970: 1_000_000))
    }

    func testRoundTripKeepsEverything() throws {
        let queue = [t("1"), t("hearthis:dj/set-2024", 7200), t("soundcloud:123"), t("youtube:abcdEFGH123"), t("ytset:xyz", 5400)]
        let snapshot = try XCTUnwrap(make(queue, index: 1, elapsed: 3600.5, duration: 7200, shuffled: true,
                                          original: queue.reversed(), autoplay: ["soundcloud:123"],
                                          radio: .init(name: "Artist", artistId: "42")))
        let decoded = try XCTUnwrap(PlaybackSnapshot.decode(snapshot.encoded()))
        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(decoded.queue.map(\.id), queue.map(\.id))
        XCTAssertEqual(decoded.index, 1)
        XCTAssertEqual(decoded.position, 3600.5)
        XCTAssertEqual(decoded.radio, .init(name: "Artist", artistId: "42"))
    }

    func testNothingToKeep() {
        XCTAssertNil(make([], index: 0))
        XCTAssertNil(make([t("1")], index: nil))
        XCTAssertNil(make([t("1")], index: 1))
        XCTAssertNil(make([t("1")], index: -1))
    }

    func testOldHistoryIsDroppedAndQueueCapped() throws {
        let queue = (0..<1200).map { t("\($0)") }
        let snapshot = try XCTUnwrap(make(queue, index: 900, elapsed: 10))
        XCTAssertEqual(snapshot.index, PlaybackSnapshot.historyKept)
        XCTAssertEqual(snapshot.queue.first?.id, "850")
        XCTAssertEqual(snapshot.queue[snapshot.index].id, "900")
        XCTAssertEqual(snapshot.queue.count, 1200 - 850)

        let long = (0..<3000).map { t("\($0)") }
        let capped = try XCTUnwrap(make(long, index: 10, elapsed: 10))
        XCTAssertEqual(capped.index, 10)
        XCTAssertEqual(capped.queue.count, PlaybackSnapshot.maxTracks)
        XCTAssertEqual(capped.queue[10].id, "10")
    }

    func testShuffleOrderFollowsWhatIsKept() throws {
        let original = (0..<60).map { t("\($0)") } + [t("5")]
        let shuffled = Array(original.reversed())
        let snapshot = try XCTUnwrap(make(shuffled, index: 55, elapsed: 10, shuffled: true, original: original))
        // Five tracks played long ago go, from the order to restore too.
        XCTAssertEqual(snapshot.queue.count, 56)
        XCTAssertEqual(snapshot.originalQueue.count, 56)
        XCTAssertEqual(Set(snapshot.originalQueue.map(\.id)), Set(snapshot.queue.map(\.id)))
        XCTAssertEqual(snapshot.originalQueue.filter { $0.id == "5" }.count, snapshot.queue.filter { $0.id == "5" }.count)

        let plain = try XCTUnwrap(make(original, index: 0, shuffled: false, original: shuffled))
        XCTAssertEqual(plain.originalQueue, [])
    }

    func testAutoplayIdsStillQueued() throws {
        let queue = (0..<60).map { t("\($0)") }
        let snapshot = try XCTUnwrap(make(queue, index: 59, elapsed: 10, autoplay: ["2", "58", "59", "gone"]))
        XCTAssertEqual(snapshot.autoplayIds, ["58", "59"])
    }

    func testPosition() throws {
        let queue = [t("1"), t("2", 300), t("3")]
        XCTAssertEqual(make(queue, index: 0, elapsed: -3)?.position, 0)
        XCTAssertEqual(make(queue, index: 0, elapsed: .nan)?.position, 0)
        XCTAssertEqual(make(queue, index: 0, elapsed: 120)?.position, 120)
        // Within the last seconds: the next track, from its start, with its length.
        let ending = try XCTUnwrap(make(queue, index: 0, elapsed: 197))
        XCTAssertEqual(ending.index, 1)
        XCTAssertEqual(ending.position, 0)
        XCTAssertEqual(ending.duration, 300)
        XCTAssertEqual(make(queue, index: 0, elapsed: 250)?.index, 1)
        // The last track: itself again.
        let last = try XCTUnwrap(make(queue, index: 2, elapsed: 199))
        XCTAssertEqual(last.index, 2)
        XCTAssertEqual(last.position, 0)
        // Length unknown (a set still loading): kept as it is.
        XCTAssertEqual(make(queue, index: 0, elapsed: 5000, duration: 0)?.position, 5000)
    }

    func testPendingResumeOfTheCurrentTrackWins() {
        let queue = [t("1", 7200), t("2")]
        XCTAssertEqual(make(queue, index: 0, elapsed: 0, duration: 7200, resume: ("1", 4000))?.position, 4000)
        XCTAssertEqual(make(queue, index: 0, elapsed: 12, duration: 7200, resume: ("2", 4000))?.position, 12)
    }

    func testDecodeRefusesBadData() throws {
        XCTAssertNil(PlaybackSnapshot.decode(Data("not json".utf8)))
        XCTAssertNil(PlaybackSnapshot.decode(Data()))
        var other = try XCTUnwrap(make([t("1")], index: 0))
        other.format = PlaybackSnapshot.currentFormat + 1
        XCTAssertNil(PlaybackSnapshot.decode(try other.encoded()))
        var outside = try XCTUnwrap(make([t("1")], index: 0))
        outside.index = 3
        XCTAssertNil(PlaybackSnapshot.decode(try outside.encoded()))
    }
}
