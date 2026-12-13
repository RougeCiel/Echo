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

/// Deezer answering field searches with nothing, plain ones with results.
private struct FieldSearchBroken: HTTPTransport {
    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value ?? ""
        if q.contains("artist:") { return (Data(#"{"data":[],"total":0}"#.utf8), 200) }
        return (try Fixture.data("deezer-search-track-pusher.json"), 200)
    }
}

final class DeezerCatalogTests: XCTestCase {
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
}
