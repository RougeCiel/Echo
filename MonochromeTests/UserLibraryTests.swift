import XCTest
@testable import MonochromeKit

final class UserLibraryTests: XCTestCase {
    private let artist = ArtistRef(id: "27", name: "Daft Punk")

    private func track(_ n: Int) -> Track {
        Track(id: "t\(n)", title: "Track \(n)", artists: [artist], duration: 100)
    }

    func testLikeTogglesAndKeepsNewestFirst() {
        var lib = UserLibrary()
        XCTAssertTrue(lib.toggleLike(track(1)))
        XCTAssertTrue(lib.toggleLike(track(2)))
        XCTAssertEqual(lib.likedTracks.map(\.item.id), ["t2", "t1"])
        XCTAssertFalse(lib.toggleLike(track(1)))
        XCTAssertFalse(lib.isLiked("t1"))
        XCTAssertTrue(lib.isLiked("t2"))
    }

    func testSavedReleaseDropsItsTrackList() {
        var lib = UserLibrary()
        let release = Release(id: "r1", title: "Discovery", artists: [artist], tracks: [track(1), track(2)])
        lib.toggleSave(release)
        XCTAssertTrue(lib.isSaved(release: "r1"))
        XCTAssertEqual(lib.savedReleases.first?.item.tracks, [])
        lib.toggleSave(release)
        XCTAssertFalse(lib.isSaved(release: "r1"))
    }

    func testFollow() {
        var lib = UserLibrary()
        XCTAssertTrue(lib.toggleFollow(FollowedArtist(id: "27", name: "Daft Punk")))
        XCTAssertTrue(lib.isFollowing("27"))
        XCTAssertFalse(lib.toggleFollow(FollowedArtist(id: "27", name: "Daft Punk")))
        XCTAssertTrue(lib.followedArtists.isEmpty)
    }

    func testReplayingSoonMovesTheEntryUp() {
        var lib = UserLibrary()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        lib.recordPlay(track(1), at: t0)
        lib.recordPlay(track(2), at: t0.addingTimeInterval(60))
        lib.recordPlay(track(1), at: t0.addingTimeInterval(120))
        XCTAssertEqual(lib.history.map(\.track.id), ["t1", "t2"])
        // Much later: a new entry.
        lib.recordPlay(track(2), at: t0.addingTimeInterval(7200))
        XCTAssertEqual(lib.history.map(\.track.id), ["t2", "t1", "t2"])
        XCTAssertEqual(lib.recentTracks(limit: 10).map(\.id), ["t2", "t1"])
    }

    func testHistoryIsCapped() {
        var lib = UserLibrary()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        for i in 0..<(UserLibrary.historyLimit + 20) { lib.recordPlay(track(i), at: t0.addingTimeInterval(Double(i))) }
        XCTAssertEqual(lib.history.count, UserLibrary.historyLimit)
        XCTAssertEqual(lib.history.first?.track.id, "t\(UserLibrary.historyLimit + 19)")
    }

    func testPlaylistEditing() throws {
        var lib = UserLibrary()
        let p = lib.createPlaylist(named: "  ")
        XCTAssertEqual(p.name, "Playlist 1")
        XCTAssertEqual(lib.defaultPlaylistName, "Playlist 2")
        lib.add([track(1), track(2), track(3)], to: p.id)
        lib.moveTracks(from: [0], to: 3, in: p.id)
        XCTAssertEqual(lib.playlist(id: p.id)?.tracks.map(\.id), ["t2", "t3", "t1"])
        lib.moveTracks(from: [2], to: 0, in: p.id)
        XCTAssertEqual(lib.playlist(id: p.id)?.tracks.map(\.id), ["t1", "t2", "t3"])
        lib.removeTracks(at: [1], from: p.id)
        XCTAssertEqual(lib.playlist(id: p.id)?.tracks.map(\.id), ["t1", "t3"])
        lib.renamePlaylist(p.id, to: "Route")
        lib.renamePlaylist(p.id, to: "")
        XCTAssertEqual(lib.playlist(id: p.id)?.name, "Route")

        let other = lib.createPlaylist(named: "Soir")
        XCTAssertEqual(lib.playlists.first?.id, other.id)
        lib.add([track(4)], to: p.id)
        XCTAssertEqual(lib.playlists.first?.id, p.id, "adding moves a playlist to the top")
        lib.deletePlaylist(other.id)
        XCTAssertEqual(lib.playlists.count, 1)
    }

    func testRoundTripsThroughDisk() throws {
        var lib = UserLibrary()
        lib.toggleLike(track(1))
        lib.recordPlay(track(2))
        lib.createPlaylist(named: "Route", tracks: [track(3)])
        lib.toggleFollow(FollowedArtist(id: "27", name: "Daft Punk", avatarURL: URL(string: "https://e.com/a.jpg")))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("library-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try lib.save(to: url)
        let loaded = UserLibrary.load(from: url)
        XCTAssertEqual(loaded.likedTracks.map(\.item.id), ["t1"])
        XCTAssertEqual(loaded.history.map(\.track.id), ["t2"])
        XCTAssertEqual(loaded.playlists.first?.tracks.map(\.id), ["t3"])
        XCTAssertEqual(loaded.followedArtists.first?.item.avatarURL?.absoluteString, "https://e.com/a.jpg")
    }

    func testMissingFileGivesEmptyLibrary() {
        let lib = UserLibrary.load(from: URL(fileURLWithPath: "/nonexistent/library.json"))
        XCTAssertEqual(lib, UserLibrary())
    }
}
