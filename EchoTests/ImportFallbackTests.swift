import XCTest
@testable import EchoKit

/// Finds songs by title; fails the first `failures` times it is asked.
private actor FlakyCatalog: MusicCatalog {
    var tracks: [String: Track] = [:]
    var releases: [String: Release] = [:]
    var failures = 0

    init(tracks: [String: Track] = [:], releases: [String: Release] = [:], failures: Int = 0) {
        self.tracks = tracks
        self.releases = releases
        self.failures = failures
    }

    nonisolated func search(_ query: String) async throws -> SearchResults { .empty }
    func release(id: String) async throws -> Release {
        guard let r = releases.values.first(where: { $0.id == id }) else { throw CatalogError.decoding("stub") }
        return r
    }
    nonisolated func artist(id: String) async throws -> Artist { throw CatalogError.decoding("stub") }
    func matchTrack(title: String, artist: String, isrc: String?, duration: TimeInterval?) async throws -> Track? {
        if failures > 0 { failures -= 1; throw CatalogError.http(429) }
        return tracks[title]
    }
    func matchTrackLoosely(title: String, artists: [String], duration: TimeInterval?) async throws -> Track? {
        if failures > 0 { failures -= 1; throw CatalogError.http(429) }
        return nil
    }
    func matchRelease(title: String, artist: String) async throws -> Release? { releases[title] }
}

final class ImportFallbackTests: XCTestCase {
    private let daft = ArtistRef(id: "27", name: "Daft Punk")

    private func song(_ title: String, _ artist: String, _ duration: TimeInterval = 200) -> WebTrack {
        WebTrack(title: title, artists: [artist], duration: duration)
    }

    /// YouTube has "On YouTube", SoundCloud has "On SoundCloud", nobody has "Nowhere".
    private let fallback = ImportFallback(
        youtube: { track in
            track.title == "On YouTube" ? .found(artwork: URL(string: "https://i.ytimg.com/vi/x/hqdefault.jpg")) : .none
        },
        soundcloud: { track in
            track.title == "On SoundCloud"
                ? SoundCloudTrack(id: "42", title: "on soundcloud", artist: "Uploader", uploader: "Uploader", duration: 201,
                                  artworkURL: URL(string: "https://i1.sndcdn.com/a-t500x500.jpg"), pageURL: nil)
                : nil
        })

    func testEverySongIsKeptWithAFallback() async throws {
        let catalogSong = Track(id: "1", title: "Around the World", artists: [daft], releaseId: "r1", duration: 200)
        var export = WebLibraryExport()
        export.tracks = [song("Around the World", "Daft Punk"), song("On YouTube", "M-22 & Kiara Nelson"),
                         song("On SoundCloud", "Golpe"), song("Nowhere", "Somebody")]
        export.playlists = [WebPlaylist(name: "Mix", tracks: export.tracks.reversed())]
        let catalog = FlakyCatalog(tracks: ["Around the World": catalogSong])

        let result = await WebLibraryImport.run(export, catalog: catalog, fallback: fallback)

        XCTAssertEqual(result.likedTracks.count, 4, "no song is left out")
        XCTAssertTrue(result.missing.isEmpty)
        let ids = result.likedTracks.map(\.item.id)
        XCTAssertEqual(ids[0], "1")
        XCTAssertTrue(ids[1].hasPrefix("import:"), "YouTube songs play from a search: \(ids[1])")
        XCTAssertEqual(ids[2], "soundcloud:42")
        XCTAssertTrue(ids[3].hasPrefix("import:"))
        XCTAssertEqual(result.sources[.catalog], 1)
        XCTAssertEqual(result.sources[.youtube], 1)
        XCTAssertEqual(result.sources[.soundcloud], 1)
        XCTAssertEqual(result.sources[.unverified], 1)
        XCTAssertEqual(result.unverified, ["Nowhere — Somebody"])
        XCTAssertEqual(result.playlists.first?.tracks.map(\.id), ids.reversed(), "the playlist keeps every song, in order")

        let youtube = result.likedTracks[1].item
        XCTAssertEqual(youtube.artists.map(\.name), ["M-22", "Kiara Nelson"], "one name each, as YouTube credits them")
        XCTAssertEqual(youtube.artists.map(\.id), ["", ""])
        XCTAssertNotNil(youtube.artworkURL)
        XCTAssertNil(youtube.releaseId)

        let soundcloud = result.likedTracks[2].item
        XCTAssertEqual(soundcloud.title, "On SoundCloud", "the imported title, not the upload's")
        XCTAssertEqual(soundcloud.duration, 200)
        XCTAssertTrue(soundcloud.isFromSite)
    }

    func testWithoutAFallbackTheCatalogAloneDecides() async {
        var export = WebLibraryExport()
        export.tracks = [song("Nowhere", "Somebody")]
        let result = await WebLibraryImport.run(export, catalog: FlakyCatalog())
        XCTAssertTrue(result.likedTracks.isEmpty)
        XCTAssertEqual(result.missing, ["Nowhere — Somebody"])
    }

    func testAKeptSongHasTheSameIdAtEachImport() {
        let a = WebLibraryImport.plainTrack(song("Nowhere (feat. X)", "Somebody & Other"))
        let b = WebLibraryImport.plainTrack(song("Nowhere (feat. X)", "Somebody & Other"))
        XCTAssertEqual(a.id, b.id)
        XCTAssertTrue(a.id.contains(":"), "never taken for a catalog id")
        XCTAssertEqual(a.artists.map(\.name), ["Somebody", "Other"])
    }

    func testACatalogFailureIsAskedAgainNotTakenForAMiss() async {
        let found = Track(id: "9", title: "Song", artists: [daft], releaseId: "r", duration: 200)
        var export = WebLibraryExport()
        export.tracks = [song("Song", "Daft Punk")]
        let result = await WebLibraryImport.run(export, catalog: FlakyCatalog(tracks: ["Song": found], failures: 1),
                                                fallback: fallback)
        XCTAssertEqual(result.likedTracks.map(\.item.id), ["9"])
        XCTAssertEqual(result.sources[.catalog], 1)
    }

    func testAnAlbumTheCatalogLacksIsKeptAsAPlaylist() async throws {
        var export = WebLibraryExport()
        let known = Release(id: "r1", title: "Discovery", artists: [daft])
        export.albums = [WebAlbum(title: "Discovery", artistName: "Daft Punk", tracks: [song("One More Time", "Daft Punk")]),
                         WebAlbum(title: "Master At Work - Single", artistName: "Golpe",
                                  tracks: [song("On YouTube", "Golpe"), song("Nowhere", "Golpe")])]
        let result = await WebLibraryImport.run(export, catalog: FlakyCatalog(releases: ["Discovery": known]), fallback: fallback)

        XCTAssertEqual(result.savedReleases.map(\.item.id), ["r1"])
        XCTAssertEqual(result.albumsAsPlaylists, 1)
        let playlist = try XCTUnwrap(result.playlists.first)
        XCTAssertEqual(playlist.name, "Master At Work - Single")
        XCTAssertEqual(playlist.notes, "Album de Golpe")
        XCTAssertEqual(playlist.tracks.count, 2)
        let folder = try XCTUnwrap(result.folders.first)
        XCTAssertEqual(folder.id, WebLibraryImport.offCatalogFolderId)
        XCTAssertEqual(folder.playlistIds, [playlist.id])
        XCTAssertTrue(result.missing.isEmpty)

        let again = await WebLibraryImport.run(export, catalog: FlakyCatalog(releases: ["Discovery": known]), fallback: fallback)
        XCTAssertEqual(again.playlists.first?.id, playlist.id, "imported again: the same playlist")

        // Its songs keep the date they were added to the library it comes from.
        let added = Date(timeIntervalSince1970: 1_370_000_000)
        for i in export.albums[1].tracks.indices { export.albums[1].tracks[i].addedAt = added }
        let dated = await WebLibraryImport.run(export, catalog: FlakyCatalog(releases: ["Discovery": known]), fallback: fallback)
        XCTAssertEqual(dated.playlists.first?.addedDates.map { Set($0.values) }, [added])
        XCTAssertEqual(dated.playlists.first?.addedDates?.count, 2)
    }

    func testCreditLines() {
        XCTAssertEqual(WebLibraryImport.credits("M-22 & Kiara Nelson"), ["M-22", "Kiara Nelson"])
        XCTAssertEqual(WebLibraryImport.credits("Martin Garrix, Mesto feat. WILHELM"), ["Martin Garrix", "Mesto", "WILHELM"])
        XCTAssertEqual(WebLibraryImport.credits("Ida Corr vs. Fedde Le Grand"), ["Ida Corr", "Fedde Le Grand"])
        XCTAssertEqual(WebLibraryImport.credits("Daft Punk"), ["Daft Punk"])
        XCTAssertEqual(WebLibraryImport.credits("Lil Nas X"), ["Lil Nas X"], "a name ending in X is one name")
        XCTAssertEqual(WebLibraryImport.credits("W&W"), ["W&W"], "no spaces: one name")
        XCTAssertEqual(WebLibraryImport.credits("W&W & Dimitri Vegas"), ["W&W", "Dimitri Vegas"])
    }

    func testTwoRecordingsKeepTwoIds() {
        let plain = WebLibraryImport.plainTrack(song("Song", "Somebody"))
        XCTAssertNotEqual(plain.id, WebLibraryImport.plainTrack(song("Song (Acoustic Version)", "Somebody")).id)
        XCTAssertNotEqual(plain.id, WebLibraryImport.plainTrack(song("Song", "Somebody", 320)).id, "another length, another recording")
        XCTAssertNotEqual(song("Intro", "A").id, song("Intro (Remastered)", "A").id)
        let isrc = WebTrack(title: "Song", artists: ["Somebody"], duration: 200, isrc: "FR0000000001")
        XCTAssertEqual(WebLibraryImport.plainTrack(isrc).id, "import:isrc:FR0000000001")
    }

    func testASilentCatalogAddsNothing() async {
        WebLibraryImport.catalogPause = 0.001
        defer { WebLibraryImport.catalogPause = 1.5 }
        var export = WebLibraryExport()
        export.tracks = (1...8).map { song("Song \($0)", "Somebody") }
        let result = await WebLibraryImport.run(export, catalog: FlakyCatalog(failures: 10_000), fallback: fallback)
        XCTAssertTrue(result.catalogFailed)
        XCTAssertTrue(result.likedTracks.isEmpty, "its songs are not taken for songs it lacks")
    }

    func testTheArtistsOfLovedSongsAreFollowed() async {
        let one = Track(id: "1", title: "One", artists: [daft], releaseId: "r", duration: 200)
        let two = Track(id: "2", title: "Two", artists: [daft, ArtistRef(id: "5", name: "Pharrell")], releaseId: "r", duration: 200)
        var export = WebLibraryExport()
        export.tracks = [song("One", "Daft Punk"), song("Two", "Daft Punk")]
        export.followArtistsLovedAtLeast = 2
        let result = await WebLibraryImport.run(export, catalog: FlakyCatalog(tracks: ["One": one, "Two": two]), fallback: fallback)
        XCTAssertEqual(result.followedArtists.map(\.item.id), ["27"], "two loved songs: followed; one: not")
    }

    func testTwoAlbumsOfOneNameStayTwo() async {
        var export = WebLibraryExport()
        export.albums = [WebAlbum(id: "a", title: "Greatest Hits", artistName: "Golpe", tracks: [song("Nowhere", "Golpe")]),
                         WebAlbum(id: "b", title: "Greatest Hits", artistName: "Golpe", tracks: [song("Elsewhere", "Golpe")])]
        let result = await WebLibraryImport.run(export, catalog: FlakyCatalog(), fallback: fallback)
        XCTAssertEqual(Set(result.playlists.map(\.id)).count, 2)
    }

    func testASongFoundElsewhereStaysOneLike() {
        var library = UserLibrary()
        let kept = Track(id: "import:somebody|song|200", title: "Song", artists: [ArtistRef(id: "", name: "Somebody")], duration: 200)
        library.mergeImported(likedTracks: [Saved(kept, addedAt: Date(timeIntervalSince1970: 1))])
        let catalog = Track(id: "77", title: "Song", artists: [ArtistRef(id: "9", name: "Somebody")], releaseId: "r", duration: 201)
        library.mergeImported(likedTracks: [Saved(catalog, addedAt: Date())])
        XCTAssertEqual(library.likedTracks.map(\.item.id), ["77"], "the catalog's copy replaces it")
        XCTAssertEqual(library.likedTracks.first?.addedAt, Date(timeIntervalSince1970: 1), "at the same place")
        library.mergeImported(likedTracks: [Saved(kept, addedAt: Date())])
        XCTAssertEqual(library.likedTracks.map(\.item.id), ["77"], "found elsewhere again: not added twice")
    }

    func testASongFromYouTubeKeepsItsVideo() async {
        var video = song("Live Session", "Somebody")
        video.videoId = "dQw4w9WgXcQ"
        var export = WebLibraryExport()
        export.tracks = [video]
        let result = await WebLibraryImport.run(export, catalog: FlakyCatalog(), fallback: fallback)
        let kept = result.likedTracks.first?.item
        XCTAssertEqual(kept?.id, "youtube:dQw4w9WgXcQ", "its own video, no search")
        XCTAssertEqual(kept.flatMap(YouTubeSource.videoId(of:)), "dQw4w9WgXcQ")
        XCTAssertEqual(kept?.isFromSite, false, "played through YouTube like any song the catalog lacks")
        XCTAssertEqual(result.sources[.youtube], 1)
    }

    func testAnEarlierCopyIsUpdatedNotAddedTwice() {
        let a = Track(id: "1", title: "A", artists: [daft]), b = Track(id: "2", title: "B", artists: [daft])
        let c = Track(id: "3", title: "C", artists: [daft])
        var library = UserLibrary()
        let earlier = Playlist(name: "Running", tracks: [a, b], createdAt: Date(timeIntervalSince1970: 1))
        let mine = Playlist(name: "Chill", tracks: [c], createdAt: Date(timeIntervalSince1970: 1))
        library.merge(playlists: [earlier, mine])

        var result = WebLibraryImport()
        let running = Playlist(name: "running", tracks: [a, b, c])
        let chill = Playlist(name: "Chill", tracks: [a])
        result.playlists = [running, chill]
        result.folders = [PlaylistFolder(name: "Sport", playlistIds: [running.id])]
        result.adoptEarlierCopies(in: library)

        XCTAssertEqual(result.playlists[0].id, earlier.id, "same name, most of its songs: the same playlist")
        XCTAssertEqual(result.folders[0].playlistIds, [earlier.id])
        XCTAssertNotEqual(result.playlists[1].id, mine.id, "a playlist of that name with other songs is left alone")
        XCTAssertEqual(result.playlistsToRefresh(in: library).map(\.id), [earlier.id])
    }

    func testAnOlderExportDoesNotUndoAnEdit() {
        let a = Track(id: "1", title: "A", artists: [daft]), b = Track(id: "2", title: "B", artists: [daft])
        var library = UserLibrary()
        var edited = Playlist(name: "Mix", tracks: [a, b])
        edited.importedAt = Date(timeIntervalSince1970: 1_500)
        edited.updatedAt = Date(timeIntervalSince1970: 2_000)
        library.merge(playlists: [edited])
        var result = WebLibraryImport()
        var old = Playlist(id: edited.id, name: "Mix", tracks: [a])
        old.updatedAt = Date(timeIntervalSince1970: 1_000)
        result.playlists = [old]
        for r in result.playlistsToRefresh(in: library) {
            XCTAssertTrue(r.addingOnly)
            XCTAssertFalse(library.refreshImported(r.id, with: r.tracks, addingOnly: r.addingOnly), "nothing new: nothing changes")
        }
        XCTAssertEqual(library.playlists.first?.tracks.map(\.id), ["1", "2"])
    }

    func testAnEditStaysTheListenersAndRemovedSongsStayRemoved() {
        let a = Track(id: "1", title: "A", artists: [daft]), b = Track(id: "2", title: "B", artists: [daft])
        let c = Track(id: "3", title: "C", artists: [daft]), d = Track(id: "4", title: "D", artists: [daft])
        var library = UserLibrary()
        var imported = Playlist(name: "Mix", tracks: [a, b])
        imported.importedAt = Date(timeIntervalSince1970: 1_000)
        imported.updatedAt = Date(timeIntervalSince1970: 1_000)
        imported.importedTrackIds = ["1", "2"]
        library.merge(playlists: [imported])
        library.removeTracks(at: IndexSet(integer: 1), from: imported.id, at: Date(timeIntervalSince1970: 2_000))

        // The source gains C: added; B, removed in Echo, is not put back.
        XCTAssertTrue(library.refreshImported(imported.id, with: [a, b, c], addingOnly: true, at: Date(timeIntervalSince1970: 3_000)))
        XCTAssertEqual(library.playlists.first?.tracks.map(\.id), ["1", "3"])
        XCTAssertEqual(library.playlists.first?.isEditedSinceImport, true, "still the listener's after an addition")

        var result = WebLibraryImport()
        result.playlists = [Playlist(id: imported.id, name: "Mix", tracks: [a, b, c, d])]
        let next = result.playlistsToRefresh(in: library)
        XCTAssertEqual(next.first?.addingOnly, true, "a later import does not replace it either")
        library.refreshImported(imported.id, with: next[0].tracks, addingOnly: true)
        XCTAssertEqual(library.playlists.first?.tracks.map(\.id), ["1", "3", "4"])
    }

    func testAnotherSourcesPlaylistOfTheSameNameIsNotTakenOver() {
        let a = Track(id: "1", title: "A", artists: [daft]), b = Track(id: "2", title: "B", artists: [daft])
        let c = Track(id: "3", title: "C", artists: [daft])
        var library = UserLibrary()
        var spotify = Playlist(name: "Running", tracks: [a, b])
        spotify.importedAt = Date(timeIntervalSince1970: 1)
        library.merge(playlists: [spotify])
        var result = WebLibraryImport()
        result.playlists = [Playlist(name: "Running", tracks: [c])]
        result.adoptEarlierCopies(in: library)
        XCTAssertNotEqual(result.playlists[0].id, spotify.id, "no song in common: its own playlist")
    }

    func testAnEditMadeInEchoIsKept() {
        let a = Track(id: "1", title: "A", artists: [daft]), b = Track(id: "2", title: "B", artists: [daft])
        let mine = Track(id: "9", title: "Mine", artists: [daft]), c = Track(id: "3", title: "C", artists: [daft])
        var library = UserLibrary()
        var imported = Playlist(name: "Mix", tracks: [a, b])
        imported.importedAt = Date(timeIntervalSince1970: 1_000)
        imported.updatedAt = Date(timeIntervalSince1970: 1_000)
        library.merge(playlists: [imported])
        var result = WebLibraryImport()
        result.playlists = [Playlist(id: imported.id, name: "Mix", tracks: [a, c])]

        let untouched = result.playlistsToRefresh(in: library)
        XCTAssertEqual(untouched.first?.addingOnly, false, "not changed in Echo: replaced by the source")

        library.add([mine], to: imported.id, at: Date(timeIntervalSince1970: 2_000))
        let refresh = result.playlistsToRefresh(in: library)
        XCTAssertEqual(refresh.first?.addingOnly, true)
        library.refreshImported(imported.id, with: refresh[0].tracks, addingOnly: true)
        XCTAssertEqual(library.playlists.first?.tracks.map(\.id), ["1", "2", "9", "3"], "the listener's song stays, the new one joins")
    }

    func testACatalogSongIsNotDowngraded() {
        let catalog = Track(id: "1", title: "Song", artists: [ArtistRef(id: "9", name: "Somebody")], releaseId: "r", duration: 200)
        let kept = Track(id: "import:somebody|song|200", title: "Song", artists: [ArtistRef(id: "", name: "Somebody")], duration: 200)
        var library = UserLibrary()
        var p = Playlist(name: "Mix", tracks: [catalog])
        p.importedAt = Date(timeIntervalSince1970: 1)
        p.updatedAt = Date(timeIntervalSince1970: 1)
        library.merge(playlists: [p])
        var result = WebLibraryImport()
        result.playlists = [Playlist(id: p.id, name: "Mix", tracks: [kept])]
        XCTAssertTrue(result.playlistsToRefresh(in: library).isEmpty, "a run that missed the catalog changes nothing")
    }

    // MARK: Importing again

    private func again(_ old: [Track], source: [Track], foundSince: [String: Track] = [:], had: [String]? = nil) -> [String] {
        var p = Playlist(name: "Mix", tracks: old)
        p.importedTrackIds = had
        return ImportedSongs(updating: p, from: source, foundSince: foundSince).tracks.map(\.id)
    }

    func testASongFoundSinceTakesItsPlace() {
        let stale = Track(id: "import:snake|reloaded mixed|64", title: "RELOADED (Mixed)", artists: [ArtistRef(id: "", name: "DJ Snake")], duration: 64)
        let full = Track(id: "5", title: "RELOADED", artists: [ArtistRef(id: "1", name: "DJ Snake")], releaseId: "r", duration: 228)
        let other = Track(id: "9", title: "Other", artists: [daft], duration: 200)
        XCTAssertEqual(again([stale, other], source: [full, other], foundSince: [stale.id: full]), ["5", "9"])
        XCTAssertEqual(again([stale, other, full], source: [full, other], foundSince: [stale.id: full]), ["5", "9"], "added next to it earlier: once")
        XCTAssertEqual(again([other], source: [full, other], foundSince: [stale.id: full], had: [stale.id, "9"]), ["9"], "removed in Echo: not put back")
    }

    func testASongFoundOnYouTubeSinceIsUpdatedInPlace() {
        let stale = Track(id: "import:x", title: "BOOYA (Mixed)", artists: [ArtistRef(id: "", name: "LS41")], duration: 63)
        let found = Track(id: "import:x", title: "BOOYA", artists: [ArtistRef(id: "", name: "LS41")], artworkURL: URL(string: "https://i.ytimg.com/vi/a/hqdefault.jpg"), duration: 0)
        var library = UserLibrary()
        let p = Playlist(name: "Mix", tracks: [stale])
        library.merge(playlists: [p])
        var result = WebLibraryImport()
        result.playlists = [Playlist(id: p.id, name: "Mix", tracks: [found])]
        for r in result.playlistsToRefresh(in: library) { library.refreshImported(r.id, with: r.tracks, addingOnly: r.addingOnly) }
        XCTAssertEqual(library.playlists.first?.tracks, [found])
        // YouTube did not answer the next time: nothing is lost.
        result.playlists[0].tracks = [stale]
        XCTAssertTrue(result.playlistsToRefresh(in: library).isEmpty)
    }

    func testAnotherEditionIsNotAddedNextToTheSong() {
        let single = Track(id: "1", title: "Reboot", artists: [daft], releaseId: "a", duration: 163)
        let album = Track(id: "2", title: "Reboot", artists: [daft], releaseId: "b", duration: 163)
        let live = Track(id: "3", title: "Reboot (Live)", artists: [daft], releaseId: "c", duration: 163)
        XCTAssertEqual(again([single], source: [album]), ["1"], "the same song: not added")
        XCTAssertEqual(again([single, live, album], source: [album, live]), ["2", "3"], "doubled earlier: once, at its first place")
        XCTAssertEqual(again([single, album], source: [album, single]), ["1", "2"], "the source has both: both stay")
        XCTAssertEqual(again([single], source: [single, live]), ["1", "3"], "another recording is added")
        let french = Track(id: "4", title: "Reboot (French Version)", artists: [daft], releaseId: "d", duration: 163)
        XCTAssertEqual(again([single, french], source: [french]), ["1", "4"], "another language is another song")

        var library = UserLibrary()
        library.mergeImported(likedTracks: [Saved(single)])
        library.mergeImported(likedTracks: [Saved(album)])
        XCTAssertEqual(library.likedTracks.map(\.item.id), ["1"])
    }

    func testAPlaylistItsServiceRewritesIsNotKeptTwice() {
        let a = Track(id: "1", title: "A", artists: [daft]), b = Track(id: "2", title: "B", artists: [daft])
        let day = Date(timeIntervalSince1970: 1_000)
        var library = UserLibrary()
        let weekly = Playlist(name: "Énergie", notes: "Mis à jour chaque lundi.", tracks: [a], createdAt: day)
        let mine = Playlist(name: "Énergie", notes: "Pour courir", tracks: [a], createdAt: day)
        let byHand = Playlist(name: "Énergie", notes: "Mis à jour chaque lundi.", tracks: [a], createdAt: Date(timeIntervalSince1970: 5_000))
        library.merge(playlists: [weekly, mine, byHand])
        var result = WebLibraryImport()
        result.playlists = [Playlist(name: "Énergie", notes: "Mis à jour chaque lundi.", tracks: [b])]
        XCTAssertEqual(result.supersededPlaylists(in: library), [weekly.id])
        result.playlists[0].notes = "Importée depuis Apple Music"
        XCTAssertTrue(result.supersededPlaylists(in: library).isEmpty)
    }

    func testAnExcerptsRemixIsNotTheOriginal() async {
        XCTAssertFalse(WebLibraryImport.namesRemix(of: "365 (Forbid Remix) [Mixed]", "365"))
        XCTAssertFalse(WebLibraryImport.namesRemix(of: "Levels (Circo Remix) [Mixed]", "Levels (Radio Edit)"))
        XCTAssertTrue(WebLibraryImport.namesRemix(of: "Itty Bitty (Alex Chapman Remix) [Mixed]", "Itty Bitty (Alex Chapman Remix)"))
        XCTAssertTrue(WebLibraryImport.namesRemix(of: "High on Life (feat. Bonn) [Mixed]", "High On Life (feat. Bonn)"))
        let original = Track(id: "5", title: "365", artists: [ArtistRef(id: "1", name: "Charli xcx")], releaseId: "r", duration: 203)
        var export = WebLibraryExport()
        export.tracks = [song("365 (Forbid Remix) [Mixed]", "Charli xcx", 103)]
        let result = await WebLibraryImport.run(export, catalog: FlakyCatalog(tracks: ["365": original]), fallback: fallback)
        XCTAssertNotEqual(result.likedTracks.first?.item.id, "5")
    }

    func testTwoCatalogSongsStayTwoLikes() {
        var library = UserLibrary()
        let studio = Track(id: "1", title: "Song", artists: [daft], releaseId: "r", duration: 200)
        let acoustic = Track(id: "2", title: "Song (Acoustic Version)", artists: [daft], releaseId: "s", duration: 230)
        library.mergeImported(likedTracks: [Saved(studio)])
        library.mergeImported(likedTracks: [Saved(acoustic)])
        XCTAssertEqual(Set(library.likedTracks.map(\.item.id)), ["1", "2"])
    }

    func testACopyFromElsewhereGoesWhenTheCatalogSongIsLiked() {
        var library = UserLibrary()
        let catalog = Track(id: "77", title: "Song", artists: [ArtistRef(id: "9", name: "Simon & Garfunkel")], releaseId: "r", duration: 200)
        let kept = Track(id: "import:x", title: "Song", artists: [ArtistRef(id: "", name: "Simon"), ArtistRef(id: "", name: "Garfunkel")],
                         duration: 201)
        library.mergeImported(likedTracks: [Saved(kept), Saved(catalog)])
        XCTAssertEqual(library.likedTracks.map(\.item.id), ["77"], "one song, one like, in one import too")
        library.mergeImported(likedTracks: [Saved(kept)])
        XCTAssertEqual(library.likedTracks.map(\.item.id), ["77"])
    }

    func testSongsAFoundEditionLacksAreKept() async throws {
        let one = Track(id: "1", title: "Shape of You", artists: [ArtistRef(id: "5", name: "Ed Sheeran")], releaseId: "r", duration: 233)
        let release = Release(id: "r", title: "÷", artists: [ArtistRef(id: "5", name: "Ed Sheeran")], tracks: [one])
        var export = WebLibraryExport()
        export.albums = [WebAlbum(title: "÷ (Deluxe)", artistName: "Ed Sheeran",
                                  tracks: [song("Shape of You", "Ed Sheeran", 233), song("Nowhere", "Ed Sheeran")])]
        let result = await WebLibraryImport.run(export, catalog: FlakyCatalog(releases: ["÷ (Deluxe)": release]), fallback: fallback)
        XCTAssertEqual(result.savedReleases.map(\.item.id), ["r"])
        let others = try XCTUnwrap(result.playlists.first)
        XCTAssertEqual(others.tracks.map(\.title), ["Nowhere"], "the bonus song is kept")
    }

    func testAMixExcerptIsTheWholeSong() async {
        XCTAssertEqual(WebLibraryImport.mixExcerpt("RELOADED (Mixed)"), "RELOADED")
        XCTAssertEqual(WebLibraryImport.mixExcerpt("ID2 (from Tomorrowland Belgium 2026: Novah at Mainstage, Weekend 1) [Mixed]"), "ID2")
        XCTAssertNil(WebLibraryImport.mixExcerpt("Mixed Feelings"))
        let full = Track(id: "5", title: "RELOADED", artists: [ArtistRef(id: "1", name: "DJ Snake")], releaseId: "r", duration: 210)
        var export = WebLibraryExport()
        export.tracks = [song("RELOADED (Mixed)", "DJ Snake & Space Laces", 64)]
        let result = await WebLibraryImport.run(export, catalog: FlakyCatalog(tracks: ["RELOADED": full]), fallback: fallback)
        XCTAssertEqual(result.likedTracks.map(\.item.id), ["5"], "the song itself, not a 64 s excerpt")

        var missing = WebLibraryExport()
        missing.tracks = [song("Nowhere (Mixed)", "Somebody", 64)]
        let kept = await WebLibraryImport.run(missing, catalog: FlakyCatalog(), fallback: fallback).likedTracks.first?.item
        XCTAssertEqual(kept?.title, "Nowhere")
        XCTAssertEqual(kept?.duration, 0, "searched on YouTube at any length when played")
    }

    func testTitlesWrittenInOneWordOrTwoAreOne() {
        XCTAssertEqual(DeezerCatalog.looseTitle("The NeverEnding Story"), DeezerCatalog.looseTitle("The Never Ending Story"))
    }

    /// A library of thousands of songs read again: brought up to date at once
    /// (a linear search here once froze the app for minutes).
    func testALargeLibraryIsUpdatedQuickly() {
        let songs = (0..<5_000).map { i in
            Track(id: "\(i)", title: "Song \(i)", artists: [ArtistRef(id: "\(i % 300)", name: "Artist \(i % 300)")], releaseId: "r", duration: 200)
        }
        var library = UserLibrary()
        var imported = Playlist(name: "Autres titres d'Apple Music", tracks: songs)
        imported.importedAt = Date(timeIntervalSince1970: 1)
        imported.updatedAt = Date(timeIntervalSince1970: 1)
        library.merge(playlists: [imported])
        var result = WebLibraryImport()
        result.playlists = [Playlist(id: imported.id, name: imported.name, tracks: songs.enumerated().map { i, t in
            i % 5 == 0 ? Track(id: "import:\(i)", title: t.title, artists: [ArtistRef(id: "", name: t.artists[0].name)], duration: 200) : t
        })]
        let start = Date()
        let refreshes = result.playlistsToRefresh(in: library)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertTrue(refreshes.isEmpty, "every song found elsewhere this time is the catalog's already")
    }

    func testAlbumTitlesMatchOnlyAsAWhole() {
        XCTAssertTrue(WebLibraryImport.sameAlbumTitle("÷ (Deluxe)", "÷"))
        XCTAssertTrue(WebLibraryImport.sameAlbumTitle("Say My Name - EP", "Say My Name"))
        XCTAssertFalse(WebLibraryImport.sameAlbumTitle("Greatest Hits II", "Greatest Hits"))
    }

    func testANewPlaylistJoinsItsFolder() {
        var library = UserLibrary()
        let a = Playlist(name: "A"), b = Playlist(name: "B")
        let folder = PlaylistFolder(id: WebLibraryImport.offCatalogFolderId, name: "Albums hors catalogue", playlistIds: [a.id])
        library.merge(playlists: [a], folders: [folder])
        var again = folder
        again.playlistIds = [a.id, b.id]
        library.merge(playlists: [b], folders: [again])
        XCTAssertEqual(library.folders.count, 1)
        XCTAssertEqual(library.folders.first?.playlistIds, [a.id, b.id])
    }

    func testLooseCatalogRules() {
        XCTAssertEqual(DeezerCatalog.looseTitle("Don't Stop Me Now - Remastered 2011"), DeezerCatalog.looseTitle("Dont Stop Me Now"))
        XCTAssertEqual(DeezerCatalog.looseTitle("Breakaway (feat. WILHELM)"), DeezerCatalog.looseTitle("Breakaway"))
        XCTAssertNotEqual(DeezerCatalog.looseTitle("Breakaway (Live)"), DeezerCatalog.looseTitle("Breakaway"))
        XCTAssertTrue(DeezerCatalog.sameArtist("The Weeknd", "Weeknd"))
        XCTAssertTrue(DeezerCatalog.sameArtist("P!nk", "Pink"))
        XCTAssertTrue(DeezerCatalog.sameArtist("Martin Garrix", "Martin Garrix & Mesto"))
        XCTAssertTrue(DeezerCatalog.sameArtist("THAM", "Tham"))
        XCTAssertFalse(DeezerCatalog.sameArtist("Justice", "Lone Justice"))
        XCTAssertFalse(DeezerCatalog.sameArtist("Mesto", "Martin Garrix"))
    }

    func testReleaseKindsAreNotPartOfTheTitle() {
        XCTAssertEqual(TextNormalizer.strippingEditionNoise("Say My Name EP"), "Say My Name")
        XCTAssertEqual(TextNormalizer.strippingEditionNoise("Say My Name - EP"), "Say My Name")
        XCTAssertEqual(TextNormalizer.strippingEditionNoise("EGO DEATH (EP) [feat. Retarded Sick]"), "EGO DEATH")
        XCTAssertEqual(TextNormalizer.strippingEditionNoise("Think About It - Single"), "Think About It")
        XCTAssertEqual(TextNormalizer.strippingEditionNoise("Deep"), "Deep", "a title ending in ep is kept")
    }
}
