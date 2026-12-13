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

    // MARK: Playlist sources

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("library-\(UUID().uuidString).json")
    }

    private let catalogPlaylist = CatalogPlaylist(id: "908622995", title: "  Daft Punk Essentials ", curator: "Deezer Electro",
                                                  trackCount: 3, pictureURL: URL(string: "https://e.com/p.jpg"))

    func testPlaylistFromOldFileHasNoSource() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let old = """
        {"playlists": [{"id": "6F2A1C3E-8B0B-4C55-9E3B-3B6E3C1F0A11", "name": "Route", "createdAt": 1700000000,
          "updatedAt": 1700000000, "tracks": [{"id": "t1", "title": "Track 1", "artists": [], "duration": 100000}]}]}
        """
        try Data(old.utf8).write(to: url)
        let lib = UserLibrary.load(from: url)
        let playlist = try XCTUnwrap(lib.playlists.first)
        XCTAssertEqual(playlist.name, "Route")
        XCTAssertNil(playlist.source)
        XCTAssertTrue(playlist.isHandMade)
        XCTAssertNil(playlist.coverURL)
    }

    func testPlaylistWithoutSourceEncodesNoSourceKey() throws {
        var lib = UserLibrary()
        lib.createPlaylist(named: "Route", tracks: [track(1)])
        let json = String(decoding: try JSONEncoder().encode(lib), as: UTF8.self)
        XCTAssertTrue(json.contains("Route"))
        XCTAssertFalse(json.contains("source"))
    }

    func testSourceIgnoresUnknownKeys() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("user-library.json")
        // Written by a later build: more in the source than this one knows.
        let later = """
        {"playlists": [{"id": "6F2A1C3E-8B0B-4C55-9E3B-3B6E3C1F0A11", "name": "Mix", "createdAt": 1700000000,
          "updatedAt": 1700000000, "tracks": [],
          "source": {"catalogId": "42", "mix": "energy", "syncedAt": 1700000500, "owner": {"id": 1}}}]}
        """
        try Data(later.utf8).write(to: url)
        let lib = UserLibrary.load(from: url)
        XCTAssertEqual(lib.playlists.first?.source, PlaylistSource(catalogId: "42", mix: "energy"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["user-library.json"],
                       "the library was not set aside")
    }

    func testSourceRoundTripsThroughDisk() throws {
        var lib = UserLibrary()
        // Whole seconds: the file keeps dates to the second.
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let saved = lib.save(catalogPlaylist, tracks: [track(1), track(2), track(1)], at: date)
        lib.createPlaylist(named: "Énergie · 13 déc.", tracks: [track(3)], source: PlaylistSource(mix: "energy"), at: date)
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try lib.save(to: url)
        let loaded = UserLibrary.load(from: url)
        XCTAssertEqual(loaded, lib)
        XCTAssertEqual(loaded.playlist(id: saved.id)?.source?.curator, "Deezer Electro")
        XCTAssertEqual(loaded.playlists.first?.source?.mix, "energy")
    }

    func testSavingCatalogPlaylistTwiceKeepsOneCopy() {
        var lib = UserLibrary()
        let first = lib.save(catalogPlaylist, tracks: [track(1), track(2)])
        let second = lib.save(catalogPlaylist, tracks: [track(3)])
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(lib.playlists.count, 1)
        XCTAssertEqual(lib.playlist(catalogId: "908622995")?.tracks.map(\.id), ["t1", "t2"])
        XCTAssertNil(lib.playlist(catalogId: "other"))
    }

    func testSavedCatalogPlaylistTakesTitleCoverCurator() {
        var lib = UserLibrary()
        // Kept in the catalog's order, duplicates included.
        let p = lib.save(catalogPlaylist, tracks: [track(2), track(1), track(2)])
        XCTAssertEqual(p.name, "Daft Punk Essentials")
        XCTAssertEqual(p.tracks.map(\.id), ["t2", "t1", "t2"])
        XCTAssertEqual(p.source?.catalogId, "908622995")
        XCTAssertEqual(p.source?.curator, "Deezer Electro")
        XCTAssertEqual(p.coverURL?.absoluteString, "https://e.com/p.jpg")
        XCTAssertFalse(p.isHandMade)
        let untitled = lib.save(CatalogPlaylist(id: "1", title: "  ", curator: nil, trackCount: nil, pictureURL: nil), tracks: [])
        XCTAssertEqual(untitled.name, "Playlist 1")
        XCTAssertNil(untitled.coverURL)
    }

    func testReplaceTracksKeepsIdNameFolderPinSource() throws {
        var lib = UserLibrary()
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        let p = lib.save(catalogPlaylist, tracks: [track(1)], at: created)
        lib.renamePlaylist(p.id, to: "Ma copie", at: created)
        let other = lib.createPlaylist(named: "Autre", at: created)
        let folder = lib.createFolder(named: "Électro")
        lib.move(playlist: p.id, to: folder.id)
        lib.togglePin(p.id)
        let later = Date(timeIntervalSince1970: 1_800_000_000)
        lib.replaceTracks(of: p.id, with: [track(5), track(6)], at: later)
        let updated = try XCTUnwrap(lib.playlist(id: p.id))
        XCTAssertEqual(updated.tracks.map(\.id), ["t5", "t6"])
        XCTAssertEqual(updated.name, "Ma copie")
        XCTAssertEqual(updated.source, p.source)
        XCTAssertEqual(updated.createdAt, created)
        XCTAssertEqual(updated.updatedAt, later)
        XCTAssertEqual(lib.folder(containing: p.id)?.id, folder.id)
        XCTAssertTrue(lib.isPinned(p.id))
        XCTAssertEqual(lib.playlists.map(\.id), [other.id, p.id], "it stays where it is")
    }

    func testCreatePlaylistWithSource() {
        var lib = UserLibrary()
        let p = lib.createPlaylist(named: " Détente · 13 déc. ", tracks: [track(1)], source: PlaylistSource(mix: "chill"))
        XCTAssertEqual(p.name, "Détente · 13 déc.")
        XCTAssertEqual(lib.playlists.first?.source?.mix, "chill")
        XCTAssertFalse(p.isHandMade)
        XCTAssertNil(lib.playlist(catalogId: "chill"))
    }
}
