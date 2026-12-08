import XCTest
@testable import MonochromeKit

/// Finds what it was given, by title, and nothing else.
private struct StubCatalog: MusicCatalog {
    var tracks: [String: Track] = [:]
    var releases: [String: Release] = [:]
    var artists: [String: ArtistSummary] = [:]

    func search(_ query: String) async throws -> SearchResults { .empty }
    func release(id: String) async throws -> Release { throw CatalogError.decoding("stub") }
    func artist(id: String) async throws -> Artist { throw CatalogError.decoding("stub") }
    func matchTrack(title: String, artist: String, isrc: String?, duration: TimeInterval?) async throws -> Track? { tracks[title] }
    func matchRelease(title: String, artist: String) async throws -> Release? { releases[title] }
    func matchArtist(name: String) async throws -> ArtistSummary? { artists[name] }
}

final class WebLibraryImportTests: XCTestCase {
    /// The shape `db.exportData()` writes: millisecond dates, numeric ids,
    /// UUID playlists, folders listing playlist ids.
    private let export = #"""
    {
      "favorites_tracks": [
        {"id": 77, "addedAt": 1700000000000, "title": "Pusher", "duration": 424, "explicit": false,
         "artist": {"id": 1, "name": "Justice"}, "artists": [{"id": 1, "name": "Justice"}],
         "album": {"id": 9, "title": "Pusher", "cover": "aa-bb"}, "isrc": "FR0000000001", "isTracker": false},
        {"id": "podcast_3", "title": "Episode", "isPodcast": true},
        {"id": 78, "addedAt": 1600000000000, "title": "Unknown Song", "artist": {"name": "Nobody"}}
      ],
      "favorites_albums": [
        {"id": 5, "addedAt": 1650000000000, "title": "Hyperdrama", "artist": {"name": "Justice", "id": 1}, "type": "ALBUM"}
      ],
      "favorites_artists": [{"id": 1, "addedAt": 1690000000000, "name": "Justice", "picture": "x"}],
      "favorites_playlists": [], "favorites_mixes": [], "history_tracks": [],
      "user_playlists": [
        {"id": "3F2504E0-4F89-11D3-9A0C-0305E82C3301", "name": "Night", "createdAt": 1500000000000, "updatedAt": 1710000000000,
         "tracks": [{"id": 77, "title": "Pusher", "artist": {"name": "Justice"}}, {"id": 78, "title": "Unknown Song", "artist": {"name": "Nobody"}}]}
      ],
      "user_folders": [
        {"id": "9B2504E0-4F89-11D3-9A0C-0305E82C3301", "name": "Moods", "cover": "", "playlists": ["3F2504E0-4F89-11D3-9A0C-0305E82C3301", "gone"], "createdAt": 1400000000000}
      ]
    }
    """#

    private let justice = ArtistRef(id: "27", name: "Justice")

    func testDecodesTheWebExport() throws {
        let e = try WebLibraryExport.decode(Data(export.utf8))
        XCTAssertEqual(e.tracks.map(\.id), ["77", "78"], "podcasts are skipped")
        XCTAssertEqual(e.tracks.first?.artistName, "Justice")
        XCTAssertEqual(e.tracks.first?.addedAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(e.albums.first?.title, "Hyperdrama")
        XCTAssertEqual(e.playlists.first?.tracks.count, 2)
        XCTAssertEqual(e.folders.first?.playlistIds.count, 2)
    }

    func testRejectsOtherJSON() {
        XCTAssertThrowsError(try WebLibraryExport.decode(Data(#"{"hello": 1}"#.utf8)))
        XCTAssertThrowsError(try WebLibraryExport.decode(Data("[]".utf8)))
    }

    func testImportMapsItemsToTheCatalog() async throws {
        let e = try WebLibraryExport.decode(Data(export.utf8))
        let pusher = Track(id: "d1", title: "Pusher (feat. Gesaffelstein)", artists: [justice], releaseId: "r1", duration: 424)
        let catalog = StubCatalog(tracks: ["Pusher": pusher],
                                  releases: ["Hyperdrama": Release(id: "r9", title: "Hyperdrama", artists: [justice])],
                                  artists: ["Justice": ArtistSummary(id: "27", name: "Justice", avatarURL: nil)])
        let steps = Steps()
        let result = await WebLibraryImport.run(e, catalog: catalog) { done, total in await steps.add(done, total) }

        XCTAssertEqual(result.likedTracks.map(\.item.id), ["d1"])
        XCTAssertEqual(result.likedTracks.first?.addedAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(result.savedReleases.map(\.item.id), ["r9"])
        XCTAssertEqual(result.followedArtists.map(\.item.id), ["27"])
        let playlist = try XCTUnwrap(result.playlists.first)
        XCTAssertEqual(playlist.id, UUID(uuidString: "3F2504E0-4F89-11D3-9A0C-0305E82C3301"))
        XCTAssertEqual(playlist.tracks.map(\.id), ["d1"])
        XCTAssertEqual(playlist.updatedAt, Date(timeIntervalSince1970: 1_710_000_000))
        XCTAssertEqual(result.folders.first?.playlistIds, [playlist.id], "unknown playlist ids are dropped")
        XCTAssertEqual(result.missing, ["Unknown Song — Nobody"], "a missing track is reported once")
        // 2 distinct tracks, 1 album, 1 artist.
        let seen = await steps.values
        XCTAssertEqual(seen.last?.0, 4)
        XCTAssertTrue(seen.allSatisfy { $0.1 == 4 })

        var lib = UserLibrary()
        lib.merge(likedTracks: result.likedTracks, savedReleases: result.savedReleases, followedArtists: result.followedArtists,
                  playlists: result.playlists, folders: result.folders)
        XCTAssertEqual(lib.playlists(in: result.folders[0].id).map(\.name), ["Night"])
        let again = lib
        lib.merge(playlists: result.playlists, folders: result.folders)
        XCTAssertEqual(lib, again, "a second import adds nothing")
    }

    private actor Steps {
        var values: [(Int, Int)] = []
        func add(_ done: Int, _ total: Int) { values.append((done, total)) }
    }
}
