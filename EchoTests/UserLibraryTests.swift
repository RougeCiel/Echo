import XCTest
@testable import EchoKit

final class UserLibraryTests: XCTestCase {
    private let artist = ArtistRef(id: "27", name: "Daft Punk")

    private func track(_ n: Int) -> Track {
        Track(id: "t\(n)", title: "Track \(n)", artists: [artist], duration: 100)
    }

    func testUnreadableFileIsKeptAside() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("user-library.json")
        let damaged = Data("{\"likedTracks\": [{\"item\": 42}]".utf8)
        try damaged.write(to: url)

        let lib = UserLibrary.load(from: url)

        XCTAssertTrue(lib.likedTracks.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        let aside = try XCTUnwrap(names.first { $0.hasPrefix("user-library.unreadable-") && $0.hasSuffix(".json") })
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(aside)), damaged)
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

    // MARK: Folders and pins

    func testFoldersFileEachPlaylistOnce() {
        var lib = UserLibrary()
        let a = lib.createPlaylist(named: "A")
        let b = lib.createPlaylist(named: "B")
        let rock = lib.createFolder(named: "")
        XCTAssertEqual(rock.name, "Dossier 1")
        let pop = lib.createFolder(named: "Pop")
        lib.move(playlist: a.id, to: rock.id)
        XCTAssertEqual(lib.playlists(in: rock.id).map(\.name), ["A"])
        XCTAssertEqual(lib.loosePlaylists.map(\.name), ["B"])
        lib.move(playlist: a.id, to: pop.id)
        XCTAssertTrue(lib.playlists(in: rock.id).isEmpty)
        XCTAssertEqual(lib.folder(containing: a.id)?.id, pop.id)
        lib.move(playlist: a.id, to: nil)
        XCTAssertNil(lib.folder(containing: a.id))
        lib.move(playlist: b.id, to: pop.id)
        lib.deleteFolder(pop.id)
        XCTAssertEqual(lib.playlists.count, 2, "deleting a folder keeps its playlists")
        XCTAssertEqual(lib.loosePlaylists.count, 2)
        lib.move(playlist: a.id, to: rock.id)
        lib.deletePlaylist(a.id)
        XCTAssertTrue(lib.folder(id: rock.id)!.playlistIds.isEmpty)
    }

    func testPinsAreNewestFirstAndFollowDeletes() {
        var lib = UserLibrary()
        let a = lib.createPlaylist(named: "A")
        let folder = lib.createFolder(named: "F")
        XCTAssertFalse(lib.togglePin(UUID()), "unknown ids are not pinned")
        XCTAssertTrue(lib.togglePin(a.id))
        XCTAssertTrue(lib.togglePin(folder.id))
        XCTAssertEqual(lib.pinned, [folder.id, a.id])
        XCTAssertFalse(lib.togglePin(folder.id))
        XCTAssertTrue(lib.togglePin(folder.id))
        lib.deleteFolder(folder.id)
        lib.deletePlaylist(a.id)
        XCTAssertTrue(lib.pinned.isEmpty)
    }

    func testMergeSkipsKnownIdsAndSortsByDate() {
        var lib = UserLibrary()
        lib.toggleLike(track(1), at: Date(timeIntervalSince1970: 100))
        let existing = lib.createPlaylist(named: "Mine", at: Date(timeIntervalSince1970: 500))
        let imported = Playlist(name: "Web", tracks: [track(3)], createdAt: Date(timeIntervalSince1970: 300))
        let folder = PlaylistFolder(name: "Old", playlistIds: [imported.id, existing.id, UUID()], createdAt: Date(timeIntervalSince1970: 50))
        let twin = PlaylistFolder(name: "Twin", playlistIds: [imported.id], createdAt: Date(timeIntervalSince1970: 60))
        lib.merge(likedTracks: [Saved(track(1), addedAt: Date(timeIntervalSince1970: 900)), Saved(track(2), addedAt: Date(timeIntervalSince1970: 200))],
                  playlists: [imported, existing], folders: [folder, twin])
        XCTAssertEqual(lib.likedTracks.map(\.item.id), ["t2", "t1"])
        XCTAssertEqual(lib.likedTracks.last?.addedAt, Date(timeIntervalSince1970: 100), "known like keeps its date")
        XCTAssertEqual(lib.playlists.map(\.name), ["Mine", "Web"])
        XCTAssertEqual(lib.folders.map(\.name), ["Twin", "Old"])
        XCTAssertEqual(lib.folders.flatMap(\.playlistIds).filter { $0 == imported.id }.count, 1, "a playlist lands in one folder")
        XCTAssertFalse(lib.folders.flatMap(\.playlistIds).contains { lib.playlist(id: $0) == nil })
    }

    func testFoldersAndPinsSurviveSaving() throws {
        var lib = UserLibrary()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let a = lib.createPlaylist(named: "A", at: date)
        let f = lib.createFolder(named: "F", at: date)
        lib.move(playlist: a.id, to: f.id)
        lib.togglePin(f.id)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try lib.save(to: url)
        XCTAssertEqual(UserLibrary.load(from: url), lib)
    }
}
