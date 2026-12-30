import XCTest
@testable import EchoKit

/// Replays Deezer fixtures by exact URL path (offline).
private struct DeezerFixtures: HTTPTransport {
    let routes: [String: String]
    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        guard let file = routes[url.path] else { return (Data(), 404) }
        return (try Fixture.data(file), 200)
    }
}

/// Remembers the headers of each call; answers an empty page.
private final class HeaderRecorder: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [[String: String]] = []
    var headers: [[String: String]] { lock.withLock { seen } }

    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        lock.withLock { seen.append(headers) }
        return (Data(#"{"data":[]}"#.utf8), 200)
    }
}

/// Deezer answering field searches with nothing, plain ones with results.
private struct FieldSearchBroken: HTTPTransport {
    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value ?? ""
        if q.contains("artist:") { return (Data(#"{"data":[],"total":0}"#.utf8), 200) }
        return (try Fixture.data("deezer-search-track-pusher.json"), 200)
    }
}

/// Answers generated track pages and remembers the URLs asked.
private final class PagedTracks: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [URL] = []
    /// Tracks in all (nil: endless), and whether pages name the next one.
    let total: Int?
    let rank: (Int) -> Int

    init(total: Int?, rank: @escaping (Int) -> Int = { $0 }) {
        self.total = total
        self.rank = rank
    }

    var urls: [URL] { lock.withLock { asked } }

    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        lock.withLock { asked.append(url) }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let limit = items.first { $0.name == "limit" }?.value.flatMap { Int($0) } ?? 25
        let index = items.first { $0.name == "index" }?.value.flatMap { Int($0) } ?? 0
        let end = total.map { min($0, index + limit) } ?? index + limit
        let data = (index..<max(index, end)).map { i in
            #"{"id":\#(i + 1),"title":"T\#(i)","duration":200,"rank":\#(rank(i)),"artist":{"id":7,"name":"A"},"album":{"id":9,"title":"Al"}}"#
        }
        var body = #"{"data":[\#(data.joined(separator: ","))]"#
        if total.map({ end < $0 }) ?? true {
            body += #","next":"https://api.deezer.com\#(url.path)?limit=\#(limit)&index=\#(end)""#
        }
        return (Data((body + "}").utf8), 200)
    }
}

final class DeezerCatalogTests: XCTestCase {

    func testAsksForFrenchNames() async throws {
        let recorder = HeaderRecorder()
        let catalog = DeezerCatalog(transport: recorder)
        _ = try await catalog.genres()
        XCTAssertEqual(recorder.headers.first?["Accept-Language"]?.hasPrefix("fr"), true,
                       "genre and radio names in French, whatever the device's language")
    }
    private func catalog() -> DeezerCatalog {
        DeezerCatalog(transport: DeezerFixtures(routes: [
            "/search/track": "deezer-search-track-pusher.json",
            "/search/album": "deezer-search-album-pusher.json",
            "/search/artist": "deezer-search-artist-pusher.json",
            "/album/302127": "deezer-album-discovery.json",
            "/album/302127/tracks": "deezer-album-discovery-tracks.json",
            "/artist/27": "deezer-artist-daft-punk.json",
            "/artist/27/top": "deezer-artist-daft-punk-top.json",
            "/artist/27/albums": "deezer-artist-daft-punk-albums.json",
            "/artist/27/radio": "deezer-artist-daft-punk-radio.json",
            "/chart/0": "deezer-chart.json",
            "/chart/106": "deezer-chart.json",
            "/editorial/0/selection": "deezer-editorial-selection.json",
        ]))
    }

    /// Deezer's artist chart is the country's whatever the genre: a genre's
    /// artists are those of its tracks and albums, in turn.
    func testGenreArtistsComeFromItsTracksAndAlbums() async throws {
        let feed = try await catalog().genreFeed(id: "106")
        XCTAssertEqual(feed.artists.prefix(4).map(\.name), ["Shakira", "Jul", "Tame Impala", "Bouss"])
        XCTAssertEqual(Set(feed.artists.map(\.id)).count, feed.artists.count)
        XCTAssertNotNil(feed.artists.first?.avatarURL)
        // The whole catalog's chart keeps Deezer's artist chart.
        let all = try await catalog().genreFeed(id: "0")
        XCTAssertEqual(all.artists.prefix(2).map(\.name), ["Jul", "Ninho"])
    }

    func testGenreOfAReleaseAndOfAnArtist() async throws {
        let release = try await catalog().genreId(ofRelease: "302127")
        XCTAssertEqual(release, "106")
        // The artist's: the first album of their top tracks that answers
        // (here the first fails, the second is Discovery's fixture).
        let c = DeezerCatalog(transport: DeezerFixtures(routes: [
            "/artist/27/top": "deezer-artist-daft-punk-top.json",
            "/album/6516139": "deezer-album-discovery.json",
        ]))
        let artist = try await c.genreId(ofArtist: "27")
        XCTAssertEqual(artist, "106")
    }

    /// The catalog this replaced had no trace of it a month after release.
    func testSearchFindsARecentSingle() async throws {
        let r = try await catalog().search("justice pusher")
        let pusher = try XCTUnwrap(r.tracks.first)
        XCTAssertTrue(pusher.title.hasPrefix("Pusher"))
        XCTAssertEqual(pusher.primaryArtist, "Justice")
        XCTAssertNotNil(pusher.releaseId)
        XCTAssertNotNil(pusher.artworkURL)
        XCTAssertGreaterThan(pusher.duration, 60)
        XCTAssertFalse(r.releases.isEmpty)
    }

    func testSearchSaysWhichListsHaveMorePages() async throws {
        let r = try await catalog().search("justice pusher")
        XCTAssertEqual(r.nextOffsets[.tracks], 25)
        XCTAssertEqual(r.nextOffsets[.releases], 25)
        XCTAssertNil(r.nextOffsets[.artists]) // Deezer gave no next page
        XCTAssertTrue(r.hasMore(.tracks))
        XCTAssertFalse(r.hasMore(.artists))
    }

    func testNextPageAppendsOnlyNewItems() async throws {
        let c = catalog()
        let first = try await c.search("justice pusher")
        let page = try await c.searchPage("justice pusher", kind: .tracks, offset: 25)
        XCTAssertEqual(page.nextOffsets[.tracks], 50)
        XCTAssertTrue(page.releases.isEmpty && page.artists.isEmpty)
        // The fixture replays the same tracks: nothing new to add.
        let merged = first.appending(page, of: .tracks)
        XCTAssertEqual(merged.tracks.map(\.id), first.tracks.map(\.id))
        XCTAssertEqual(merged.nextOffsets[.tracks], 50)
        XCTAssertEqual(merged.nextOffsets[.releases], 25)

        var last = page
        last.tracks = [Track(id: "new", title: "New", artists: [], duration: 1)]
        last.nextOffsets = [:]
        let end = merged.appending(last, of: .tracks)
        XCTAssertEqual(end.tracks.last?.id, "new")
        XCTAssertFalse(end.hasMore(.tracks))
    }

    func testHomeHasChartsAndSelection() async throws {
        let feed = try await catalog().home()
        XCTAssertEqual(feed.topTracks.count, 10)
        XCTAssertEqual(feed.topTracks.first?.title, "Dai Dai")
        XCTAssertTrue(feed.topTracks.allSatisfy { $0.releaseId != nil && !$0.artists.isEmpty && $0.duration > 0 })
        XCTAssertFalse(feed.topReleases.isEmpty)
        XCTAssertTrue(feed.topReleases.allSatisfy { $0.artworkURL != nil && !$0.artists.isEmpty })
        XCTAssertEqual(feed.topArtists.count, 10)
        XCTAssertEqual(feed.selection.first?.title, "Wrath")
        XCTAssertFalse(feed.isEmpty)
    }

    func testHomeFailsOnlyWhenEverythingFails() async {
        let offline = DeezerCatalog(transport: DeezerFixtures(routes: [:]))
        do {
            _ = try await offline.home()
            XCTFail("expected an error")
        } catch {}
    }

    func testLatestReleasesAreNewestFirstAndCredited() async throws {
        let releases = try await catalog().latestReleases(of: ArtistRef(id: "27", name: "Daft Punk"))
        XCTAssertFalse(releases.isEmpty)
        XCTAssertTrue(releases.allSatisfy { $0.artists.first?.name == "Daft Punk" })
        let dates = releases.compactMap(\.releaseDate)
        XCTAssertEqual(dates, dates.sorted(by: >))
    }

    func testMatchingPicksTheSameSongArtistAndLength() async throws {
        let c = catalog()
        let track = try await c.matchTrack(title: "Pusher", artist: "Justice", isrc: nil, duration: 424)
        XCTAssertEqual(track?.title, "Pusher (feat. Gesaffelstein)")
        let none = try await c.matchTrack(title: "Pusher", artist: "Someone Else", isrc: nil, duration: nil)
        XCTAssertNil(none)
        let album = try await c.matchRelease(title: "Hyperdrama", artist: "Justice")
        XCTAssertEqual(album?.title, "Hyperdrama")
        let artist = try await c.matchArtist(name: "justice")
        XCTAssertEqual(artist?.name, "Justice")
        let other = try await c.matchArtist(name: "Daft Punk")
        XCTAssertNil(other)
    }

    func testMatchingFallsBackToAPlainQuery() async throws {
        let c = DeezerCatalog(transport: FieldSearchBroken())
        let track = try await c.matchTrack(title: "Genesis", artist: "Justice", isrc: nil, duration: nil)
        XCTAssertEqual(track?.title, "Genesis")
    }

    func testRadioMixesTheArtistWithSimilarOnes() async throws {
        let tracks = try await catalog().radio(artistId: "27")
        XCTAssertGreaterThan(tracks.count, 20)
        XCTAssertTrue(tracks.allSatisfy { $0.releaseId != nil && !$0.artists.isEmpty })
        XCTAssertTrue(tracks.contains { $0.artists.first?.id == "27" })
        XCTAssertGreaterThan(Set(tracks.compactMap { $0.artists.first?.id }).count, 5)
        // Sorted by popularity, most listened to first.
        XCTAssertEqual(tracks.first?.title, "Disparate Youth")
    }

    func testReleaseHasNumberedTracksAndDetails() async throws {
        let r = try await catalog().release(id: "302127")
        XCTAssertEqual(r.title, "Discovery")
        XCTAssertEqual(r.artists.first?.name, "Daft Punk")
        XCTAssertEqual(r.kind, .album)
        XCTAssertEqual(r.year, 2001)
        XCTAssertEqual(r.tracks.count, 14)
        XCTAssertEqual(r.discCount, 1)
        let first = try XCTUnwrap(r.tracks.first)
        XCTAssertEqual(first.title, "One More Time")
        XCTAssertEqual(first.trackNumber, 1)
        XCTAssertEqual(first.discNumber, 1)
        XCTAssertEqual(first.isrc, "GBDUW0000053")
        XCTAssertEqual(first.duration, 320)
        XCTAssertEqual(first.releaseId, "302127")
        XCTAssertEqual(first.releaseTitle, "Discovery")
        XCTAssertNotNil(first.artworkURL)
    }

    func testArtistPageSortsReleasesByKindAndDropsDuplicates() async throws {
        let a = try await catalog().artist(id: "27")
        XCTAssertEqual(a.name, "Daft Punk")
        XCTAssertNotNil(a.avatarURL)
        XCTAssertFalse(a.topTracks.isEmpty)
        XCTAssertTrue(a.albums.contains { $0.title == "Discovery" })
        XCTAssertTrue(a.albums.allSatisfy { $0.kind == .album || $0.kind == .other })
        XCTAssertTrue(a.singles.allSatisfy { $0.kind == .single || $0.kind == .ep })
        let all = a.albums + a.singles + a.compilations
        let keys = all.map { "\(TextNormalizer.normalize($0.title))|\($0.kind)" }
        XCTAssertEqual(Set(keys).count, keys.count)
        // Newest first.
        let dates = a.albums.compactMap(\.releaseDate)
        XCTAssertEqual(dates, dates.sorted(by: >))
    }

    func testQuotaErrorIsRetriedThenSurfaced() async {
        struct Quota: HTTPTransport {
            func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
                (Data(#"{"error":{"type":"Exception","message":"Quota limit exceeded","code":4}}"#.utf8), 200)
            }
        }
        let c = DeezerCatalog(transport: Quota())
        do {
            _ = try await c.release(id: "1")
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue("\(error)".contains("4"))
        }
    }

    // MARK: Genres, pages, radios, charts

    func testReleaseGenreIdDecodesOldFilesAndRoundTrips() throws {
        let old = try JSONDecoder().decode(Release.self, from: Data(#"{"id":"1","title":"Old","artists":[]}"#.utf8))
        XCTAssertNil(old.genreId)
        let numeric = try JSONDecoder().decode(Release.self, from: Data(#"{"id":"1","title":"N","genreId":106}"#.utf8))
        XCTAssertEqual(numeric.genreId, "106")
        let release = Release(id: "2", title: "New", artists: [], genreId: "113")
        let again = try JSONDecoder().decode(Release.self, from: JSONEncoder().encode(release))
        XCTAssertEqual(again, release)
        XCTAssertEqual(again.genreId, "113")
        let bare = String(decoding: try JSONEncoder().encode(Release(id: "3", title: "Bare", artists: [])), as: UTF8.self)
        XCTAssertFalse(bare.contains("genreId"))
    }

    func testArtistWithoutPictureHasNoAvatar() throws {
        let blank = try JSONDecoder().decode(DArtist.self, from: Data(#"""
        {"id":1,"name":"A","picture_xl":"https://e-cdns-images.dzcdn.net/images/artist//1000x1000-000000-80-0-0.jpg"}
        """#.utf8))
        XCTAssertNil(blank.pictureURL)
        XCTAssertNil(blank.summary.avatarURL)
        let real = try JSONDecoder().decode(DArtist.self, from: Data(#"""
        {"id":2,"name":"B","picture_xl":"https://e-cdns-images.dzcdn.net/images/artist/f2bc007e9133c946ac3c3907ddc5d2ea/1000x1000-000000-80-0-0.jpg"}
        """#.utf8))
        XCTAssertNotNil(real.pictureURL)
    }

    func testAlbumReleaseCarriesGenreId() async throws {
        let c = catalog()
        let discovery = try await c.release(id: "302127")
        XCTAssertEqual(discovery.genreId, "106")
        // An artist's releases carry theirs too: the mixes learn them for free.
        let releases = try await c.latestReleases(of: ArtistRef(id: "27", name: "Daft Punk"))
        XCTAssertTrue(releases.contains { $0.genreId == "113" })
        XCTAssertTrue(releases.allSatisfy { $0.genreId != nil })
    }

    func testPlaylistTracksFollowsNextUpTo1000() async throws {
        let three = PagedTracks(total: 450)
        let tracks = try await DeezerCatalog(transport: three).playlistTracks(id: "5")
        XCTAssertEqual(tracks.count, 450)
        XCTAssertEqual(tracks.map(\.id), (1...450).map(String.init), "in the playlist's order")
        XCTAssertEqual(three.urls.count, 3)
        XCTAssertTrue(three.urls.allSatisfy { $0.path == "/playlist/5/tracks" })
        XCTAssertEqual(three.urls.map { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "index" }?.value },
                       [nil, "200", "400"])

        let endless = PagedTracks(total: nil)
        let capped = try await DeezerCatalog(transport: endless).playlistTracks(id: "6")
        XCTAssertEqual(capped.count, 1000)
        XCTAssertEqual(endless.urls.count, 5)
    }

    func testRadioTracksSortedByRankTop60() async throws {
        // 95 tracks, popularity in no order.
        let radio = PagedTracks(total: 95, rank: { ($0 * 37) % 95 })
        let tracks = try await DeezerCatalog(transport: radio).radioTracks(id: "37121")
        XCTAssertEqual(tracks.count, 60)
        let ranks = tracks.compactMap { Int($0.id) }.map { ($0 - 1) * 37 % 95 }
        XCTAssertEqual(ranks, Array((35..<95).reversed()))
        let url = try XCTUnwrap(radio.urls.first)
        XCTAssertEqual(url.path, "/radio/37121/tracks")
        XCTAssertTrue(url.query?.contains("limit=100") ?? false)
        XCTAssertEqual(radio.urls.count, 1)
    }

    func testChartTracksAsksLimit100() async throws {
        let chart = PagedTracks(total: 300)
        let tracks = try await DeezerCatalog(transport: chart).chartTracks(genreId: "132")
        XCTAssertEqual(tracks.count, 100)
        XCTAssertEqual(tracks.first?.id, "1", "the chart's order")
        let url = try XCTUnwrap(chart.urls.first)
        XCTAssertEqual(url.path, "/chart/132/tracks")
        XCTAssertTrue(url.query?.contains("limit=100") ?? false)
        // Cached: asking again sends nothing.
        let c = DeezerCatalog(transport: chart)
        _ = try await c.chartTracks(genreId: "116")
        _ = try await c.chartTracks(genreId: "116")
        XCTAssertEqual(chart.urls.count, 2)
    }

    /// An error answer is not kept: the next call asks again.
    func testErrorAnswersAreNotCached() async throws {
        final class FailsOnce: HTTPTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var calls = 0
            func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
                let first = lock.withLock { () -> Bool in
                    calls += 1
                    return calls == 1
                }
                if first { return (Data(#"{"error":{"type":"DataException","message":"no data","code":800}}"#.utf8), 200) }
                return (Data(#"{"data":[{"id":1,"title":"T","duration":200,"artist":{"id":7,"name":"A"},"album":{"id":9,"title":"Al"}}]}"#.utf8), 200)
            }
        }
        let c = DeezerCatalog(transport: FailsOnce())
        do {
            _ = try await c.chartTracks(genreId: "129")
            XCTFail("expected an error")
        } catch {}
        let tracks = try await c.chartTracks(genreId: "129")
        XCTAssertEqual(tracks.map(\.id), ["1"])
    }

    /// A track's own page (recorded from the real API) has its tempo and
    /// gain; Deezer's 0 means it does not know the tempo, which is frequent.
    func testTrackPageHasTempoAndGain() async throws {
        let c = DeezerCatalog(transport: DeezerFixtures(routes: ["/track/3648679232": "deezer-track-3648679232.json"]))
        let facts = try await c.audioFacts(trackId: "3648679232")
        XCTAssertNil(facts.bpm, "bpm 0 is unknown")
        XCTAssertEqual(try XCTUnwrap(facts.gain), -4.6, accuracy: 0.001)
        let track = try await c.track(id: "3648679232")
        XCTAssertEqual(track?.title, "Pomme De Reinette (Hard Techno)")

        // The same page with a known tempo.
        struct Known: HTTPTransport {
            func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
                let page = String(decoding: try Fixture.data("deezer-track-3648679232.json"), as: UTF8.self)
                XCTAssertTrue(page.contains(#""bpm":0,"#))
                return (Data(page.replacingOccurrences(of: #""bpm":0,"#, with: #""bpm":151.5,"#).utf8), 200)
            }
        }
        let known = try await DeezerCatalog(transport: Known()).audioFacts(trackId: "3648679232")
        XCTAssertEqual(known, TrackAudioFacts(bpm: 151.5, gain: -4.6))
    }

    /// The excerpt's address expires within minutes: never from the cache.
    func testPreviewAddressIsAlwaysFresh() async throws {
        final class Pages: HTTPTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var asked = 0
            func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
                let n = lock.withLock { asked += 1; return asked }
                return (Data(#"{"id":7,"title":"T","preview":"\#(n > 2 ? "" : "https://example.com/\(n).mp3")"}"#.utf8), 200)
            }
        }
        let c = DeezerCatalog(transport: Pages())
        let first = try await c.previewURL(trackId: "7"), second = try await c.previewURL(trackId: "7")
        XCTAssertEqual(first?.lastPathComponent, "1.mp3")
        XCTAssertEqual(second?.lastPathComponent, "2.mp3")
        let none = try await c.previewURL(trackId: "7")
        XCTAssertNil(none)
    }
}
