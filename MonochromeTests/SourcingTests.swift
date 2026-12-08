import XCTest
@testable import MonochromeKit

/// Replays fixtures by URL path, longest matching prefix first, and records POST bodies.
private final class RoutedTransport: HTTPTransport, @unchecked Sendable {
    let routes: [(prefix: String, file: String)]
    private let lock = NSLock()
    private var _posted: [Data] = []
    var posted: [Data] { lock.withLock { _posted } }

    init(_ routes: [(String, String)]) {
        self.routes = routes.map { (prefix: $0.0, file: $0.1) }.sorted { $0.prefix.count > $1.prefix.count }
    }

    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        guard let file = routes.first(where: { url.path.hasPrefix($0.prefix) })?.file else { return (Data(), 404) }
        return (try Fixture.data(file), 200)
    }

    func post(_ url: URL, body: Data, headers: [String: String]) async throws -> (Data, Int) {
        lock.withLock { _posted.append(body) }
        return try await get(url, headers: headers)
    }
}

private struct StubProvider: MusicTorrentProvider {
    let name: String
    let results: [TorrentCandidate]
    var delay: TimeInterval = 0
    func search(_ query: String) async throws -> [TorrentCandidate] {
        if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        return results
    }
}

/// Counts its searches.
private final class CountingProvider: MusicTorrentProvider, @unchecked Sendable {
    let name = "counting"
    let results: [TorrentCandidate]
    private let lock = NSLock()
    private var _count = 0
    var count: Int { lock.withLock { _count } }
    init(_ results: [TorrentCandidate]) { self.results = results }
    func search(_ query: String) async throws -> [TorrentCandidate] {
        lock.withLock { _count += 1 }
        try await Task.sleep(nanoseconds: 100_000_000)
        return results
    }
}

private struct StubCatalog: MusicCatalog {
    let releases: [String: Release]
    let containing: [String]
    func search(_ query: String) async throws -> SearchResults { .empty }
    func release(id: String) async throws -> Release {
        guard let r = releases[id] else { throw CatalogError.http(404) }
        return r
    }
    func artist(id: String) async throws -> Artist { throw CatalogError.http(404) }
    func releaseIds(containing track: Track) async throws -> [String] { containing }
}

private func candidate(_ name: String, hash: Character = "A", seeders: Int = 50, provider: String = "t") -> TorrentCandidate {
    TorrentCandidate(name: name, infoHash: String(repeating: hash, count: 40), size: 300_000_000,
                     seeders: seeders, leechers: 0, provider: provider)
}

private func makeRelease(_ title: String, _ artists: [String], kind: Release.Kind = .album, year: Int? = nil) -> Release {
    Release(id: title, title: title, artists: artists.enumerated().map { ArtistRef(id: "\($0.offset)", name: $0.element) },
            kind: kind, releaseDate: year.flatMap { CatalogDate.parse(String($0)) })
}

final class TorrentNameCleanerTests: XCTestCase {
    func testDecodesHTMLEntitiesFromApibay() {
        XCTAssertEqual(TorrentNameCleaner.clean("PNL - Deux Fr&egrave;res 2019"), "PNL - Deux Frères 2019")
        XCTAssertEqual(TorrentNameCleaner.clean("Aya Nakamura - Destin&eacute;e (2025 R&amp;B)"), "Aya Nakamura - Destinée (2025 R&B)")
        XCTAssertEqual(TorrentNameCleaner.clean("Aya Nakamura &ndash; Destin&eacute;e"), "Aya Nakamura – Destinée")
        XCTAssertEqual(TorrentNameCleaner.clean("OrelSan - Perdu d&#39;Avance"), "OrelSan - Perdu d'Avance")
        XCTAssertEqual(TorrentNameCleaner.clean("Bj&#xF6;rk - Homogenic"), "Björk - Homogenic")
        XCTAssertEqual(TorrentNameCleaner.clean("Tom & Jerry &unknown; AT&T"), "Tom & Jerry &unknown; AT&T")
    }

    func testDropsKnabenTruncationMarker() {
        XCTAssertEqual(TorrentNameCleaner.clean("Hania Rani - Music for Film and Thea ..."), "Hania Rani - Music for Film and Thea")
    }

    func testInfoHashForms() {
        XCTAssertEqual(InfoHash.hex("805f621e868a4faf9856ccf7860a176aa0ec17b3"), "805F621E868A4FAF9856CCF7860A176AA0EC17B3")
        XCTAssertEqual(InfoHash.hex("QBPWEHUGRJH27GCWZT3YMCQXNKQOYF5T"), "805F621E868A4FAF9856CCF7860A176AA0EC17B3")
        XCTAssertNil(InfoHash.hex("not a hash"))
        XCTAssertNil(InfoHash.hex(String(repeating: "Z", count: 40)))
    }
}

final class ProviderParsingTests: XCTestCase {
    private func discovery() throws -> Release {
        try JSONDecoder().decode(Release.self, from: Fixture.data("release-discovery.json"))
    }

    func testKnabenParsesAndRanksDiscovery() throws {
        let found = try KnabenProvider.parse(Fixture.data("knaben-discovery.json"))
        XCTAssertGreaterThan(found.count, 10)
        XCTAssertTrue(found.allSatisfy { $0.provider == "knaben" && $0.infoHash.count == 40 && $0.infoHash == $0.infoHash.uppercased() })
        let best = try XCTUnwrap(ReleaseMatching.rank(found, for: discovery()).first)
        XCTAssertTrue(best.candidate.name.contains("Discovery"))
        XCTAssertFalse(best.candidate.parsed.isMultichannel)
    }

    func testKnabenSkipsAudiobooksAndBadHashes() throws {
        let json = """
        {"hits": [
          {"title": "Some Author - A Book", "hash": "\(String(repeating: "A", count: 40))", "seeders": 9, "peers": 9, "bytes": 1, "categoryId": [1000000, 1003000]},
          {"title": "Daft Punk - Homework [FLAC]", "hash": "nope", "seeders": 9, "peers": 9, "bytes": 1, "categoryId": [1002000]},
          {"title": "Daft Punk - Homework (1997) [FLAC]", "hash": "QBPWEHUGRJH27GCWZT3YMCQXNKQOYF5T", "seeders": 9, "peers": 12, "bytes": 5, "categoryId": [1000000, 1002000]}
        ]}
        """
        let found = try KnabenProvider.parse(Data(json.utf8))
        XCTAssertEqual(found.map(\.name), ["Daft Punk - Homework (1997) [FLAC]"])
        XCTAssertEqual(found.first?.infoHash, "805F621E868A4FAF9856CCF7860A176AA0EC17B3")
        XCTAssertEqual(found.first?.leechers, 3)
    }

    func testKnabenPostsAJSONQuery() async throws {
        let transport = RoutedTransport([("/v1", "knaben-discovery.json")])
        let found = try await KnabenProvider(transport: transport).search("Daft Punk Discovery")
        XCTAssertFalse(found.isEmpty)
        let body = try XCTUnwrap(transport.posted.first)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["query"] as? String, "Daft Punk Discovery")
        XCTAssertEqual(json["categories"] as? [Int], KnabenProvider.audioCategories)
    }

    func testBitsearchParsesResultCards() throws {
        let html = String(decoding: try Fixture.data("bitsearch-discovery.html"), as: UTF8.self)
        let found = BitsearchProvider.parse(html)
        XCTAssertGreaterThan(found.count, 10)
        let first = try XCTUnwrap(found.first)
        XCTAssertEqual(first.name, "Daft Punk - Discovery")
        XCTAssertEqual(first.infoHash.count, 40)
        XCTAssertGreaterThan(first.seeders, 0)
        XCTAssertGreaterThan(first.size, 100_000_000)
        XCTAssertFalse(ReleaseMatching.rank(found, for: try JSONDecoder().decode(Release.self, from: Fixture.data("release-discovery.json"))).isEmpty)
        XCTAssertEqual(BitsearchProvider.parseSize("1.5 GB"), 1_610_612_736)
    }

    func testTorznabParsesHashesFromAttributesOrMagnets() throws {
        let found = try TorznabProvider.parse(Fixture.data("torznab-discovery.xml"))
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[0].infoHash, "CB40EE0A2FB0867684AEC8B51178FAA5E15E01F8")
        XCTAssertEqual(found[0].seeders, 42)
        XCTAssertEqual(found[0].leechers, 3)
        XCTAssertEqual(found[0].size, 412_000_000)
        XCTAssertEqual(found[0].fileCount, 16)
        XCTAssertEqual(found[1].infoHash, "AB40EE0A2FB0867684AEC8B51178FAA5E15E01F8")
        let error = Data(#"<?xml version="1.0"?><error code="100" description="Invalid API Key" />"#.utf8)
        XCTAssertThrowsError(try TorznabProvider.parse(error))
        XCTAssertEqual(TorznabProvider.apiURL(URL(string: "http://h:9696/1/")!).absoluteString, "http://h:9696/1/api")
        XCTAssertEqual(TorznabProvider.apiURL(URL(string: "http://h:9117/torznab/api")!).absoluteString, "http://h:9117/torznab/api")
    }

    func testTorrentsCSVParsesAndDropsVideo() throws {
        let found = try TorrentsCSVProvider.parse(Fixture.data("torrents-csv-discovery.json"))
        XCTAssertFalse(found.isEmpty)
        XCTAssertTrue(found.allSatisfy { $0.provider == "torrents-csv" && $0.infoHash.count == 40 })
        XCTAssertNotNil(ReleaseMatching.rank(found, for: try discovery()).first)

        XCTAssertTrue(TorrentsCSVProvider.isNotMusic("Daft Punk - Unchained (2015) 1080p BluRay x264"))
        XCTAssertTrue(TorrentsCSVProvider.isNotMusic("Radiohead in rainbows from the basement DVD"))
        XCTAssertTrue(TorrentsCSVProvider.isNotMusic("Some Show S02E05 WEB-DL"))
        XCTAssertFalse(TorrentsCSVProvider.isNotMusic("Daft Punk - Discovery (2001) [FLAC] 88"))
        XCTAssertFalse(TorrentsCSVProvider.isNotMusic("Hania Rani - Esja (2019) [24-44,1]"))
    }

    func testApibayDecodesEntities() throws {
        let json = """
        [{"name": "PNL - Deux Fr&egrave;res 2019", "info_hash": "\(String(repeating: "B", count: 40))",
          "seeders": "3", "leechers": "1", "size": "100", "num_files": "12", "category": "101"}]
        """
        XCTAssertEqual(try ApibayProvider.parse(Data(json.utf8)).first?.name, "PNL - Deux Frères 2019")
    }
}

final class SourceResolverTests: XCTestCase {
    func testQueriesAreShortAndCoverVariants() {
        XCTAssertEqual(SourceResolver.queries(for: makeRelease("Discovery", ["Daft Punk"])), ["Daft Punk Discovery", "Daft Punk"])
        // Accent-free spelling too: apibay and Knaben match accents literally.
        XCTAssertEqual(SourceResolver.queries(for: makeRelease("Brol", ["Angèle"])), ["Angèle Brol", "Angele Brol", "Angèle", "Angele"])
        // Singles live in packs.
        XCTAssertTrue(SourceResolver.queries(for: makeRelease("Espresso", ["Sabrina Carpenter"], kind: .single))
            .contains("Sabrina Carpenter discography"))
        // Classical: the performer, the title without composer prefix or catalog number.
        let goldberg = makeRelease("Bach: The Goldberg Variations, BWV 988 (1981 Gould Remaster)", ["Johann Sebastian Bach", "Glenn Gould"])
        XCTAssertTrue(SourceResolver.queries(for: goldberg).contains("Glenn Gould The Goldberg Variations"))
        // Long titles are cut: search engines AND every word.
        XCTAssertEqual(SourceResolver.searchTitle("Racine Carrée (Standard US Version)", artists: ["Stromae"]), "Racine Carrée")
        XCTAssertEqual(SourceResolver.searchTitle("One Two Three Four Five Six Seven", artists: []), "One Two Three Four Five")
    }

    func testMergesProvidersByInfoHash() async {
        let a = StubProvider(name: "a", results: [candidate("Daft Punk - Discovery (2001) [FLAC]", hash: "C", seeders: 10, provider: "a")])
        let b = StubProvider(name: "b", results: [
            candidate("Daft Punk - Discovery (2001) [FLAC] 88", hash: "C", seeders: 40, provider: "b"),
            candidate("Daft Punk - Discovery (2001) Mp3 320kbps", hash: "D", seeders: 5, provider: "b"),
        ])
        let resolver = SourceResolver(providers: [a, b], catalog: CatalogClient(transport: RoutedTransport([])))
        let ranked = await resolver.candidates(for: makeRelease("Discovery", ["Daft Punk"], year: 2001))
        XCTAssertEqual(ranked.map(\.candidate.infoHash), [String(repeating: "C", count: 40), String(repeating: "D", count: 40)])
        XCTAssertEqual(ranked.first?.candidate.seeders, 40)
        XCTAssertEqual(ranked.first?.candidate.name, "Daft Punk - Discovery (2001) [FLAC] 88")
    }

    /// A single no torrent has plays from the artist's album holding the song.
    func testFallsBackToAnotherReleaseOfTheSong() async throws {
        let artist = ArtistRef(id: "9", name: "The Supermen Lovers")
        let single = Track(id: "s1", title: "Starlight (Radio Edit)", artists: [artist], releaseId: "single")
        let albumTrack = Track(id: "a3", title: "Starlight", artists: [artist], releaseId: "album", trackNumber: 3)
        let catalog = StubCatalog(releases: [
            "single": Release(id: "single", title: "Starlight", artists: [artist], kind: .single, tracks: [single]),
            "album": Release(id: "album", title: "The Player", artists: [artist], tracks: [albumTrack]),
        ], containing: ["single", "album"])
        let provider = StubProvider(name: "p", results: [candidate("The Supermen Lovers - The Player (2001) [FLAC]")])
        let resolver = SourceResolver(providers: [provider], catalog: catalog)
        let (release, track) = try await resolver.playableRelease(for: single)
        XCTAssertEqual(release.id, "album")
        XCTAssertEqual(track.id, "a3")
        XCTAssertEqual(track.trackNumber, 3)
        // Its own release when it has a torrent.
        let own = try await resolver.playableRelease(for: albumTrack)
        XCTAssertEqual(own.release.id, "album")
    }

    /// The look-ahead and the next track's prefetch asking at once: one search.
    func testConcurrentLookupsShareOneSearch() async {
        let provider = CountingProvider([candidate("Daft Punk - Discovery (2001) [FLAC]")])
        let resolver = SourceResolver(providers: [provider], catalog: CatalogClient(transport: RoutedTransport([])))
        let r = makeRelease("Discovery", ["Daft Punk"], year: 2001)
        async let a = resolver.candidates(for: r)
        async let b = resolver.candidates(for: r)
        let (x, y) = await (a, b)
        XCTAssertEqual(x.count, 1)
        XCTAssertEqual(y.count, 1)
        let searches = provider.count
        XCTAssertEqual(searches, SourceResolver.queries(for: r).count)
        _ = await resolver.candidates(for: r) // cached
        XCTAssertEqual(provider.count, searches)
    }

    func testHasSourceLooksAtOtherReleasesToo() async throws {
        let artist = ArtistRef(id: "9", name: "The Supermen Lovers")
        let single = Track(id: "s1", title: "Starlight (Radio Edit)", artists: [artist], releaseId: "single")
        let albumTrack = Track(id: "a3", title: "Starlight", artists: [artist], releaseId: "album", trackNumber: 3)
        let releases = [
            "single": Release(id: "single", title: "Starlight", artists: [artist], kind: .single, tracks: [single]),
            "album": Release(id: "album", title: "The Player", artists: [artist], tracks: [albumTrack]),
        ]
        let found = SourceResolver(providers: [StubProvider(name: "p", results: [candidate("The Supermen Lovers - The Player (2001) [FLAC]")])],
                                   catalog: StubCatalog(releases: releases, containing: ["single", "album"]))
        let hasSource = try await found.hasSource(for: single)
        XCTAssertTrue(hasSource)
        let none = SourceResolver(providers: [StubProvider(name: "p", results: [])],
                                  catalog: StubCatalog(releases: releases, containing: ["single", "album"]))
        let noSource = try await none.hasSource(for: single)
        XCTAssertFalse(noSource)
        // No release in the catalog: unknown, not "no source".
        let orphan = Track(id: "x", title: "X", artists: [artist], releaseId: "gone")
        do { _ = try await none.hasSource(for: orphan); XCTFail("expected a throw") } catch {}
    }

    func testSlowProviderIsIgnored() async {
        let slow = StubProvider(name: "slow", results: [candidate("Daft Punk - Discovery [FLAC]")], delay: 2)
        let resolver = SourceResolver(providers: [slow], catalog: CatalogClient(transport: RoutedTransport([])), providerDeadline: 0.2)
        let r = makeRelease("Discovery", ["Daft Punk"])
        let first = await resolver.candidates(for: r)
        XCTAssertTrue(first.isEmpty)
    }
}

final class RankingRecallTests: XCTestCase {
    private func accepted(_ name: String, _ r: Release) -> Bool {
        !ReleaseMatching.rank([candidate(name)], for: r).isEmpty
    }

    func testArtistNameInAnyOrder() {
        XCTAssertTrue(accepted("Utada Hikaru - First Love (1999) [FLAC]", makeRelease("First Love", ["Hikaru Utada"], year: 1999)))
    }

    func testClassicalPerformerCounts() {
        let goldberg = makeRelease("Bach: The Goldberg Variations, BWV 988 (1981 Gould Remaster)", ["Johann Sebastian Bach", "Glenn Gould"])
        XCTAssertTrue(accepted("Glenn Gould - Bach: The Goldberg Variations - Remastered (2015) [FLAC 24-96]", goldberg))
        XCTAssertTrue(accepted("Johann Sebastian Bach - Goldberg Variations", goldberg))
    }

    func testTitleWordsAreWholeWordsOutsideTheArtist() {
        // "chris" is not "christine"; "NAKAMURA" in the artist name is not the album NAKAMURA.
        XCTAssertFalse(accepted("Christine and the Queens - Paranoïa, Angels, True Love (2023) [FLAC]",
                                makeRelease("Chris", ["Christine and the Queens"])))
        XCTAssertTrue(accepted("Christine and the Queens - Chris (2018)", makeRelease("Chris", ["Christine and the Queens"])))
        XCTAssertFalse(accepted("Aya Nakamura - Destinée (2025 R&B) [Flac 24-44]", makeRelease("NAKAMURA", ["Aya Nakamura"])))
        XCTAssertTrue(accepted("Aya Nakamura - NAKAMURA (2019) [24bits Hi-Res]", makeRelease("NAKAMURA", ["Aya Nakamura"])))
        // Self-titled albums still match.
        XCTAssertTrue(accepted("Rammstein - Rammstein (2019) [FLAC]", makeRelease("Rammstein", ["Rammstein"])))
    }

    func testGenericTitleWordsDoNotCarryTheMatch() {
        let currents = makeRelease("Currents B-Sides & Remixes", ["Tame Impala"], kind: .single)
        XCTAssertFalse(accepted("Tame Impala - The Slow Rush B-Sides & Remixes (2022) [FLAC]", currents))
        XCTAssertTrue(accepted("Tame Impala - Currents B-Sides & Remixes (2017) [FLAC]", currents))
    }

    func testPacksMustBeNamedAfterTheArtist() {
        let single = makeRelease("Jesus He Knows Me", ["Ghost"], kind: .single)
        XCTAssertFalse(accepted("[Nemuri] Kokaku Kidotai (GHOST IN THE SHELL) Discography / Collection [FLAC]", single))
        XCTAssertTrue(accepted("Ghost - Complete Discography 320Kbps", single))
        XCTAssertTrue(accepted("[ambient, classical] (2021) Nils Frahm - Discography [FLAC]", makeRelease("Graz", ["Nils Frahm"])))
    }
}

final class CatalogCoverageTests: XCTestCase {
    private func client() -> CatalogClient {
        CatalogClient(transport: RoutedTransport([
            ("/search/releases", "search-releases-daft-punk.json"),
            ("/search", "search-daft-punk.json"),
            ("/artists/", "artist-daft-punk.json"),
        ]))
    }

    func testArtistDiscographyIsCompletedFromReleaseSearch() async throws {
        let page = try JSONDecoder().decode(Artist.self, from: Fixture.data("artist-daft-punk.json"))
        let artist = try await client().artist(id: "153542153123926016")
        let pageCount = page.albums.count + page.singles.count + page.compilations.count
        let all = artist.albums + artist.singles + artist.compilations
        XCTAssertGreaterThan(all.count, pageCount)
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "no duplicates")
        // The page's own releases stay first.
        XCTAssertEqual(Array(artist.albums.prefix(page.albums.count)).map(\.id), page.albums.map(\.id))
        // Only releases crediting the artist are added.
        let added = all.filter { r in !(page.albums + page.singles + page.compilations).contains { $0.id == r.id } }
        XCTAssertTrue(added.allSatisfy { $0.artists.contains { $0.id == "153542153123926016" } })
    }

    func testSearchAddsMoreReleasesWithoutDuplicates() async throws {
        let unified = try JSONDecoder().decode(SearchResults.self, from: Fixture.data("search-daft-punk.json"))
        let r = try await client().search("daft punk")
        XCTAssertGreaterThan(r.releases.count, unified.releases.count)
        XCTAssertEqual(Array(r.releases.prefix(unified.releases.count)).map(\.id), unified.releases.map(\.id))
        XCTAssertEqual(Set(r.releases.map(\.id)).count, r.releases.count)
    }
}
