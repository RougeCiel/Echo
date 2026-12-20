import XCTest
@testable import EchoKit

/// Replays GETs by path and InnerTube POSTs by whether they continue.
private struct ServiceTransport: HTTPTransport {
    var pages: [String: String] = [:]
    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        guard let file = pages.first(where: { url.path.hasPrefix($0.key) })?.value else { return (Data(), 404) }
        return (try Fixture.data(file), 200)
    }
    func post(_ url: URL, body: Data, headers: [String: String]) async throws -> (Data, Int) {
        let fields = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        return (try Fixture.data(fields["continuation"] != nil ? "ytmusic-playlist-continuation.json" : "ytmusic-playlist-browse.json"), 200)
    }
}

final class ServiceLinkTests: XCTestCase {
    func testRecognisesShareLinks() {
        let spotify = ServiceLink(text: "Écoute ça sur Spotify : https://open.spotify.com/intl-fr/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc123")
        XCTAssertEqual(spotify?.service, .spotify)
        XCTAssertEqual(spotify?.kind, .playlist)
        XCTAssertEqual(spotify?.id, "37i9dQZF1DXcBWIGoYBM5M")
        XCTAssertEqual(spotify?.url.absoluteString, "https://open.spotify.com/embed/playlist/37i9dQZF1DXcBWIGoYBM5M")
        XCTAssertEqual(ServiceLink(text: "spotify:album:4m2880jivSbbyEGAKfITCa")?.kind, .album)

        let apple = ServiceLink(text: "https://music.apple.com/fr/album/random-access-memories/617154241?i=617154366")
        XCTAssertEqual(apple?.service, .appleMusic)
        XCTAssertEqual(apple?.kind, .album)
        XCTAssertEqual(apple?.url.absoluteString, "https://music.apple.com/fr/album/random-access-memories/617154241")
        XCTAssertEqual(ServiceLink(text: "https://music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb")?.id,
                       "pl.f4d106fed2bd41149aaacabb233eb5eb")

        let youtube = ServiceLink(text: "https://music.youtube.com/playlist?list=PLxA687tYuMWjrFhZTNBtk13YUL2TkwUnU&si=x")
        XCTAssertEqual(youtube?.service, .youTubeMusic)
        XCTAssertEqual(youtube?.id, "PLxA687tYuMWjrFhZTNBtk13YUL2TkwUnU")
        XCTAssertEqual(ServiceLink(text: "https://www.youtube.com/watch?v=abc&list=OLAK5uy_kmPRjHDECIcuVwnKsx2Ng7fyNgFKWNJFs")?.service, .youTubeMusic)

        XCTAssertEqual(ServiceLink(text: "https://www.deezer.com/fr/playlist/1313621735")?.service, .deezer)
        XCTAssertEqual(ServiceLink(text: "https://www.deezer.com/fr/album/302127")?.kind, .album)

        XCTAssertNil(ServiceLink(text: "https://open.spotify.com/track/3zOYmiNOuyDL0ClxJcEJ0T"), "a single track is not imported")
        XCTAssertNil(ServiceLink(text: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"))
        XCTAssertNil(ServiceLink(text: "daft punk"))
        XCTAssertNotNil(ServiceLink.isShortLink("https://link.deezer.com/s/30xyz"))
    }

    func testReadsSpotifyEmbed() throws {
        let p = try XCTUnwrap(ServicePages.spotify(Fixture.data("spotify-embed-playlist.html")))
        XCTAssertEqual(p.name, "Today’s Top Hits")
        XCTAssertEqual(p.tracks.count, 3)
        XCTAssertEqual(p.tracks[0], ServiceTrack(title: "Stop The Wedding!", artists: ["Ashe"], duration: 198.84))
        XCTAssertEqual(p.tracks[2].artists.count, 3, "no-break-space separated credits")
    }

    func testReadsAppleMusicPlaylistAndAlbum() throws {
        let p = try XCTUnwrap(ServicePages.appleMusic(Fixture.data("apple-music-playlist.html")))
        XCTAssertEqual(p.name, "Today’s Hits")
        XCTAssertEqual(p.tracks.first, ServiceTrack(title: "Housewife", artists: ["Tate McRae"], duration: 208.81))
        XCTAssertEqual(p.tracks.count, 3, "the featured artists below are not tracks")

        let a = try XCTUnwrap(ServicePages.appleMusic(Fixture.data("apple-music-album.html")))
        XCTAssertEqual(a.name, "Random Access Memories")
        XCTAssertEqual(a.author, "Daft Punk")
        XCTAssertEqual(a.declaredCount, 13)
        XCTAssertEqual(a.tracks.first?.artists, ["Daft Punk"], "album tracks take the album's artist")
    }

    func testReadsYouTubeMusicWithItsContinuation() async throws {
        let reader = ServiceLinkReader(transport: ServiceTransport())
        let link = try XCTUnwrap(ServiceLink(text: "https://music.youtube.com/playlist?list=PLxA687tYuMWjrFhZTNBtk13YUL2TkwUnU"))
        let p = try await reader.read(link)
        XCTAssertEqual(p.name, "Top 100 Songs of 2025 - Billboard Hot 100 - Top Hits 2025")
        XCTAssertEqual(p.tracks.count, 3 + 2, "the first page, then its continuation (which offers no more)")
        XCTAssertEqual(p.tracks[0].title, "Ordinary")
        XCTAssertEqual(p.tracks[0].artists, ["Alex Warren"])
        XCTAssertEqual(p.tracks[0].duration, 187)
        XCTAssertTrue(p.tracks.contains { $0.artists == ["Kendrick Lamar", "SZA"] }, "artist runs only, not « & »")
    }

    func testReadsPagesThroughTheReader() async throws {
        let reader = ServiceLinkReader(transport: ServiceTransport(pages: [
            "/embed/playlist": "spotify-embed-playlist.html", "/fr/album": "apple-music-album.html",
        ]))
        let spotify = try await reader.read(XCTUnwrap(ServiceLink(text: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M")))
        XCTAssertEqual(spotify.tracks.count, 3)
        let apple = try await reader.read(XCTUnwrap(ServiceLink(text: "https://music.apple.com/fr/album/x/617154241")))
        XCTAssertEqual(apple.tracks.count, 3)
        do {
            _ = try await reader.read(XCTUnwrap(ServiceLink(text: "https://music.apple.com/us/playlist/x/pl.000")))
            XCTFail("a missing page is unreadable")
        } catch {
            XCTAssertEqual(error as? ServiceLinkError, .unreadable)
        }
    }

    func testVideoTitlesReadAsSongs() {
        let (title, artists) = ServicePages.videoTitle("Daft Punk - Get Lucky (Official Video) ft. Pharrell Williams", channel: ["DaftPunkVEVO"])
        XCTAssertEqual(title, "Get Lucky")
        XCTAssertEqual(artists, ["Daft Punk"], "the VEVO channel is the same artist")
        let song = YouTubeTitles.song(fromOEmbed: Data(#"{"title":"Starboy","author_name":"The Weeknd - Topic"}"#.utf8))
        XCTAssertEqual(song, ServiceTrack(title: "Starboy", artists: ["The Weeknd"]))
        let video = YouTubeTitles.song(fromOEmbed: Data(#"{"title":"Rick Astley - Never Gonna Give You Up (Official Video) (4K Remaster)","author_name":"Rick Astley"}"#.utf8))
        XCTAssertEqual(video, ServiceTrack(title: "Never Gonna Give You Up", artists: ["Rick Astley"]))
    }
}

final class ServiceExportTests: XCTestCase {
    private func file(_ name: String, _ text: String) -> ServiceExport.File { .init(name: name, data: Data(text.utf8)) }

    func testSpotifyDataDownload() {
        let library = file("YourLibrary.json", #"""
        {"tracks": [{"artist": "Justice", "album": "Hyperdrama", "track": "Generator", "uri": "spotify:track:1"}],
         "albums": [{"artist": "Daft Punk", "album": "Discovery", "uri": "spotify:album:2"}],
         "shows": [], "episodes": [], "bannedTracks": [], "artists": [{"name": "SZA", "uri": "spotify:artist:3"}], "other": []}
        """#)
        let playlists = file("Playlist1.json", #"""
        {"playlists": [{"name": "Route", "lastModifiedDate": "2025-06-01", "collaborators": [], "items": [
          {"track": {"trackName": "One More Time", "artistName": "Daft Punk", "albumName": "Discovery", "trackUri": "spotify:track:4"},
           "episode": null, "localTrack": null, "addedDate": "2025-05-30"},
          {"track": null, "episode": {"episodeName": "x"}, "localTrack": null, "addedDate": "2025-05-30"}]}]}
        """#)
        let r = ServiceExport.read([library, playlists])
        XCTAssertEqual(r.service, .spotify)
        XCTAssertEqual(r.export.tracks.map(\.title), ["Generator"])
        XCTAssertEqual(r.export.albums.map(\.title), ["Discovery"])
        XCTAssertEqual(r.export.artists.map(\.name), ["SZA"])
        XCTAssertEqual(r.export.playlists.first?.name, "Route")
        XCTAssertEqual(r.export.playlists.first?.tracks.map(\.title), ["One More Time"], "podcast episodes are skipped")
        XCTAssertEqual(r.export.playlists.first?.notes, "Importée depuis Spotify")
        XCTAssertTrue(r.unreadable.isEmpty)
    }

    func testExportifyCSV() throws {
        let csv = file("Soirée.csv", """
        "Track URI","Track Name","Artist URI(s)","Artist Name(s)","Album Name","Track Duration (ms)","ISRC"
        "spotify:track:1","Tyler, The Song","spotify:artist:a","Tyler, The Creator","X","187000","USUM71900001"
        "spotify:track:2","Get Lucky (feat. Pharrell Williams)","spotify:artist:b,spotify:artist:c","Daft Punk,Pharrell Williams","RAM","369000",""
        """)
        let r = ServiceExport.read([csv])
        let p = try XCTUnwrap(r.export.playlists.first)
        XCTAssertEqual(p.name, "Soirée")
        XCTAssertEqual(p.tracks.count, 2)
        XCTAssertEqual(p.tracks[0].title, "Tyler, The Song", "quoted commas stay in the field")
        XCTAssertEqual(p.tracks[0].isrc, "USUM71900001")
        XCTAssertEqual(p.tracks[0].duration, 187)
        XCTAssertEqual(p.tracks[1].artistName, "Daft Punk")
        XCTAssertEqual(p.tracks[1].otherArtists, ["Pharrell Williams"])
        XCTAssertNil(p.tracks[1].isrc)
    }

    func testTuneMyMusicGroupsByPlaylistAndLikedSongs() {
        let csv = file("My Spotify Library.csv", """
        Track name,Artist name,Album,Playlist name,Type,ISRC
        Starboy,The Weeknd,Starboy,Liked Songs,Playlist,
        Pusher,Justice,Hyperdrama,Night,Playlist,
        Generator,Justice,Hyperdrama,Night,Playlist,
        """)
        let r = ServiceExport.read([csv])
        XCTAssertEqual(r.export.tracks.map(\.title), ["Starboy"])
        XCTAssertEqual(r.export.playlists.map(\.name), ["Night"])
        XCTAssertEqual(r.export.playlists.first?.tracks.count, 2)
    }

    func testMusicAppTextExportInFrench() throws {
        let text = "\u{FEFF}Nom\tArtiste\tCompositeur\tAlbum\tDurée\r\nVeridis Quo\tDaft Punk\t\tDiscovery\t345\r\n"
        var data = Data([0xFF, 0xFE])
        data.append(text.dropFirst().data(using: .utf16LittleEndian)!)
        let r = ServiceExport.read([.init(name: "Travail.txt", data: data)])
        let p = try XCTUnwrap(r.export.playlists.first)
        XCTAssertEqual(r.service, .appleMusic)
        XCTAssertEqual(p.name, "Travail")
        XCTAssertEqual(p.tracks.first?.title, "Veridis Quo")
        XCTAssertEqual(p.tracks.first?.artistName, "Daft Punk")
        XCTAssertEqual(p.tracks.first?.duration, 345)
    }

    func testMusicAppLibraryXML() throws {
        func track(_ id: Int, _ name: String, album: String, loved: Bool = false, extra: [String: Any] = [:]) -> [String: Any] {
            ["Track ID": id, "Name": name, "Artist": "Daft Punk", "Album Artist": "Daft Punk", "Album": album,
             "Total Time": 300_000, "Track Count": 14, "Loved": loved].merging(extra) { $1 }
        }
        let plist: [String: Any] = [
            "Tracks": [
                "1": track(1, "One More Time", album: "Discovery", loved: true, extra: ["Track Number": 1]),
                "2": track(2, "Aerodynamic", album: "Discovery", extra: ["Track Number": 2]),
                "3": track(3, "Digital Love", album: "Discovery", extra: ["Track Number": 3]),
                "4": track(4, "Around the World", album: "Homework"),
                "5": track(5, "Episode 1", album: "Podcast", extra: ["Podcast": true]),
                "6": track(6, "Teachers", album: "Homework"),
                "7": track(7, "Around the World (Clip)", album: "", extra: ["Has Video": true, "Music Video": true]),
                "8": track(8, "A Film", album: "", extra: ["Has Video": true, "Movie": true]),
            ],
            "Playlists": [
                ["Name": "Bibliothèque", "Master": true, "Playlist Items": [["Track ID": 1]]],
                ["Name": "Musique", "Distinguished Kind": 4, "Playlist Items": [["Track ID": 1]]],
                ["Name": "Dossier", "Folder": true],
                ["Name": "Matin", "Playlist Items": [["Track ID": 3], ["Track ID": 4], ["Track ID": 5]]],
            ],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let r = ServiceExport.read([.init(name: "Bibliothèque.xml", data: data)])
        XCTAssertEqual(r.service, .appleMusic)
        XCTAssertEqual(r.export.tracks.map(\.title), ["One More Time"], "loved tracks become liked ones")
        XCTAssertEqual(r.export.albums.map(\.title), ["Discovery"], "three tracks of it are in the library, one of Homework")
        XCTAssertEqual(r.export.albums.first?.tracks.map(\.title), ["One More Time", "Aerodynamic", "Digital Love"],
                       "its songs come along, in order: kept as a playlist if the catalog lacks the album")
        XCTAssertEqual(r.export.playlists.map(\.name), ["Matin", "Autres titres d'Apple Music"])
        XCTAssertEqual(r.export.playlists.first?.tracks.map(\.title), ["Digital Love", "Around the World"], "podcasts are skipped")
        XCTAssertEqual(r.export.playlists.first?.tracks.first?.duration, 300)
        XCTAssertEqual(Set(r.export.playlists.last?.tracks.map(\.title) ?? []), ["Teachers", "Around the World (Clip)"],
                       "every other song is kept, music videos too, not films")
        XCTAssertEqual(r.export.playlists.last?.id, WebLibraryImport.appleOtherSongsPlaylistId, "the same at each import")
        XCTAssertEqual(r.export.followArtistsLovedAtLeast, 2)
        let again = ServiceExport.read([.init(name: "Bibliothèque.xml", data: data)])
        XCTAssertEqual(again.export.playlists.map(\.id), r.export.playlists.map(\.id))
    }

    func testSpotifyLocalFilesAreKept() throws {
        let json = #"{"playlists":[{"name":"Mix","items":[{"track":null,"localTrack":{"uri":"spotify:local:Daft+Punk:Discovery:One+More+Time%21:320"}}]}]}"#
        let r = ServiceExport.read([.init(name: "Playlist1.json", data: Data(json.utf8))])
        let t = try XCTUnwrap(r.export.playlists.first?.tracks.first)
        XCTAssertEqual(t.title, "One More Time!")
        XCTAssertEqual(t.artistName, "Daft Punk")
        XCTAssertEqual(t.duration, 320)
        XCTAssertEqual(t.releaseTitle, "Discovery")
    }

    func testTakeoutLikedSongsKeepTheirVideo() throws {
        let r = ServiceExport.read([file("music library songs.csv", """
        Video ID,Song Title,Album Title,Artist Names
        sNY_2TEmzho,luther,GNX,"Kendrick Lamar, SZA"
        """)])
        let t = try XCTUnwrap((r.export.tracks + r.export.playlists.flatMap(\.tracks)).first)
        XCTAssertEqual(t.videoId, "sNY_2TEmzho")
        XCTAssertEqual(t.releaseTitle, "GNX")
    }

    func testGoogleTakeout() {
        let songs = file("music library songs.csv", """
        Video ID,Song Title,Album Title,Artist Names
        sNY_2TEmzho,luther,GNX,"Kendrick Lamar, SZA"
        """)
        let playlist = file("Running-videos.csv", """
        Video ID,Playlist Video Creation Timestamp
        dQw4w9WgXcQ,2024-01-01T10:00:00+00:00
        b7pE8AG1jjE,2024-01-01T10:01:00+00:00
        """)
        let old = file("Old.csv", """
        Playlist Id,Channel Id,Time Created,Time Updated,Title,Description,Visibility
        PL1,UC1,2020-01-01,2020-01-02,Old,,Private

        Video Id,Time Added
        dQw4w9WgXcQ,2020-01-01
        """)
        var r = ServiceExport.read([songs, playlist, old])
        XCTAssertEqual(r.service, .youTubeMusic)
        XCTAssertEqual(r.export.tracks.map(\.title), ["luther"], "the library songs are the liked ones")
        XCTAssertEqual(r.export.tracks.first?.otherArtists, ["SZA"])
        XCTAssertEqual(r.export.playlists.map(\.name), ["Running", "Old"])
        XCTAssertEqual(r.videoIds, ["dQw4w9WgXcQ", "b7pE8AG1jjE"])

        let (named, missing) = ServiceExport.naming(r.export, with: ["dQw4w9WgXcQ": ServiceTrack(title: "Never Gonna Give You Up", artists: ["Rick Astley"])])
        r.export = named
        XCTAssertEqual(missing, 1)
        XCTAssertEqual(r.export.playlists[0].tracks.map(\.title), ["Never Gonna Give You Up"])
        XCTAssertEqual(r.export.playlists[1].tracks.map(\.artistName), ["Rick Astley"])
        XCTAssertTrue(r.videoIds.isEmpty)
    }

    func testOtherFilesAreReportedUnreadable() {
        let r = ServiceExport.read([file("notes.txt", "Hello\nWorld"), file("data.json", #"{"hello": 1}"#)])
        XCTAssertEqual(r.unreadable, ["notes.txt", "data.json"])
        XCTAssertTrue(r.export.isEmpty)
    }

    func testSimplifiedTitles() {
        XCTAssertEqual(WebLibraryImport.simplifiedTitle("The End Of The World - From “Avengers: Doomsday”"), "The End Of The World")
        XCTAssertEqual(WebLibraryImport.simplifiedTitle("Here Comes The Sun - Remastered 2019"), "Here Comes The Sun")
        XCTAssertEqual(WebLibraryImport.simplifiedTitle("Get Lucky (feat. Pharrell Williams)"), "Get Lucky")
        XCTAssertEqual(WebLibraryImport.simplifiedTitle("Pusher"), "Pusher")
    }

    func testOtherCreditsAreTriedWhenTheFirstFindsNothing() async {
        struct Catalog: MusicCatalog {
            func search(_ query: String) async throws -> SearchResults { .empty }
            func release(id: String) async throws -> Release { throw CatalogError.decoding("stub") }
            func artist(id: String) async throws -> Artist { throw CatalogError.decoding("stub") }
            func matchTrack(title: String, artist: String, isrc: String?, duration: TimeInterval?) async throws -> Track? {
                artist == "Tyler, The Creator" ? Track(id: "1", title: title, artists: [ArtistRef(id: "9", name: artist)]) : nil
            }
        }
        let export = WebLibraryExport(playlists: [WebPlaylist(name: "P", tracks: [
            WebTrack(title: "See You Again", artists: ServiceExport.splitArtists("Tyler, The Creator")),
        ], notes: "Importée depuis Spotify")])
        let result = await WebLibraryImport.run(export, catalog: Catalog())
        XCTAssertEqual(result.playlists.first?.tracks.map(\.id), ["1"])
        XCTAssertEqual(result.playlists.first?.notes, "Importée depuis Spotify")
        XCTAssertTrue(result.missing.isEmpty)
    }
}
