import XCTest
@testable import EchoKit

final class LibrarySyncTests: XCTestCase {
    private func track(_ id: String) -> Track {
        Track(id: id, title: "T\(id)", artists: [], releaseId: nil, artworkURL: nil, duration: 200)
    }
    private func at(_ s: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + s) }

    func testLikesFromBothDevicesAreKept() {
        var a = UserLibrary(), b = UserLibrary()
        a.toggleLike(track("1"), at: at(10))
        b.toggleLike(track("2"), at: at(20))
        let merged = UserLibrary.synced([a, b], now: at(100))
        XCTAssertEqual(merged.likedTracks.map(\.item.id), ["2", "1"])
        XCTAssertEqual(UserLibrary.synced([b, a], now: at(100)).likedTracks.map(\.item.id), ["2", "1"])
    }

    func testAnUnlikeOnOneDeviceIsNotUndoneByTheOther() {
        var a = UserLibrary()
        a.toggleLike(track("1"), at: at(10))
        var b = a
        b.toggleLike(track("1"), at: at(20))   // unliked on B
        XCTAssertFalse(UserLibrary.synced([a, b], now: at(100)).isLiked("1"))
        // Liked again later on A: back.
        a.toggleLike(track("1"), at: at(30))
        a.toggleLike(track("1"), at: at(40))
        XCTAssertTrue(UserLibrary.synced([a, b], now: at(100)).isLiked("1"))
    }

    func testTheLatestEditOfAPlaylistWinsAndADeletionSticks() {
        var a = UserLibrary()
        let p = a.createPlaylist(named: "Soirée", tracks: [track("1")], at: at(10))
        var b = a
        a.renamePlaylist(p.id, to: "Soirée d'été", at: at(20))
        b.add([track("2")], to: p.id, at: at(30))
        let merged = UserLibrary.synced([a, b], now: at(100))
        XCTAssertEqual(merged.playlists.count, 1)
        XCTAssertEqual(merged.playlists[0].tracks.map(\.id), ["1", "2"])

        b.deletePlaylist(p.id, at: at(40))
        XCTAssertTrue(UserLibrary.synced([a, b], now: at(100)).playlists.isEmpty)
    }

    func testHistoryIsTheUnionPastTheLatestClearing() {
        var a = UserLibrary(), b = UserLibrary()
        a.recordPlay(track("1"), at: at(0))
        b.recordPlay(track("2"), at: at(4000))
        a.recordPlay(track("3"), at: at(8000))
        var merged = UserLibrary.synced([a, b], now: at(9000))
        XCTAssertEqual(merged.history.map(\.track.id), ["3", "2", "1"])

        b.clearHistory(at: at(5000))
        merged = UserLibrary.synced([a, b], now: at(9000))
        XCTAssertEqual(merged.history.map(\.track.id), ["3"])
    }

    func testTheSameTrackReplayedSoonKeepsOnePlay() {
        var a = UserLibrary(), b = UserLibrary()
        a.recordPlay(track("1"), at: at(0))
        b.recordPlay(track("1"), at: at(600))
        XCTAssertEqual(UserLibrary.synced([a, b], now: at(1000)).history.map(\.playedAt), [at(600)])
    }

    func testAPlaylistStaysInOneFolderAndPinsFollowTheLatest() {
        var a = UserLibrary()
        let p = a.createPlaylist(named: "P", at: at(0))
        let f1 = a.createFolder(named: "Un", at: at(1))
        let f2 = a.createFolder(named: "Deux", at: at(2))
        var b = a
        a.move(playlist: p.id, to: f1.id, at: at(10))
        b.move(playlist: p.id, to: f2.id, at: at(20))
        b.togglePin(f2.id, at: at(21))
        let merged = UserLibrary.synced([a, b], now: at(100))
        XCTAssertEqual(merged.folder(containing: p.id)?.id, f2.id)
        XCTAssertEqual(merged.pinned, [f2.id])
    }

    func testOlderFilesWithoutRemovalsStillDecode() throws {
        let json = #"{"likedTracks":[],"playlists":[],"pinned":[]}"#
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lib-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let library = UserLibrary.load(from: url)
        XCTAssertTrue(library.removed.isEmpty)
        XCTAssertNil(library.historyClearedAt)
    }
}

final class SyncCodeTests: XCTestCase {
    func testCodesAreReadableAndTypedAnyWay() throws {
        let code = SyncCode.generate()
        XCTAssertEqual(code.count, 14)
        XCTAssertEqual(SyncCode.normalized(code.lowercased().replacingOccurrences(of: "-", with: " ")), code)
        XCTAssertNil(SyncCode.normalized("ABCD-EFGH-JKL"))
        XCTAssertNil(SyncCode.normalized("ABCD-EFGH-JKL0"))
    }

    func testOnlyTheSameCodeOpensASnapshot() throws {
        let code = SyncCode.generate()
        var library = UserLibrary()
        library.toggleLike(Track(id: "9", title: "Nine", artists: [], releaseId: nil, artworkURL: nil, duration: 100),
                           at: Date(timeIntervalSince1970: 1_800_000_000))
        let snapshot = SyncSnapshot(deviceId: "A", deviceName: "iPhone", platform: "iPhone", library: library,
                                    stats: ListeningStats(), taste: nil, tasteUpdatedAt: nil)
        let sealed = try SyncCode.seal(try snapshot.encoded(), with: SyncCode.key(for: code))
        let opened = try XCTUnwrap(SyncCode.open(sealed, with: SyncCode.key(for: code)))
        XCTAssertEqual(SyncSnapshot.decode(opened)?.library, library)
        XCTAssertNil(SyncCode.open(sealed, with: SyncCode.key(for: SyncCode.generate())))
        XCTAssertNotEqual(SyncCode.tag(for: code), SyncCode.tag(for: SyncCode.generate()))
    }

    func testFolderFileNames() {
        XCTAssertEqual(SyncSnapshot.deviceId(fromFileName: SyncSnapshot.fileName(deviceId: "X-1")), "X-1")
        XCTAssertNil(SyncSnapshot.deviceId(fromFileName: "notes.json"))
    }

    func testStatsAddUp() {
        let t = Track(id: "1", title: "One", artists: [], releaseId: nil, artworkURL: nil, duration: 100)
        var a = ListeningStats(), b = ListeningStats()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        a.heard(t, seconds: 50, at: date)
        a.countPlay(t, at: date)
        b.heard(t, seconds: 70, at: date)
        b.countPlay(t, at: date)
        let sum = a.adding(b)
        XCTAssertEqual(sum.summary(.all).seconds, 120, accuracy: 0.01)
        XCTAssertEqual(sum.summary(.all).plays, 2)
    }
}
