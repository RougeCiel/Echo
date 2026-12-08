import XCTest
@testable import MonochromeKit

/// Replays fixtures by URL path; fails any request it does not know (offline).
struct FixtureTransport: HTTPTransport {
    let routes: [String: String] // path prefix → fixture file
    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        guard let file = routes.first(where: { url.path.hasPrefix($0.key) })?.value else { return (Data(), 404) }
        return (try Fixture.data(file), 200)
    }
}

enum Fixture {
    static func data(_ name: String) throws -> Data {
        let bundle = Bundle(for: CatalogTests.self)
        let url = bundle.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")
            ?? bundle.url(forResource: name, withExtension: nil)
        return try Data(contentsOf: XCTUnwrap(url, "fixture \(name)"))
    }
}

final class CatalogTests: XCTestCase {
    private func client() -> CatalogClient {
        CatalogClient(transport: FixtureTransport(routes: [
            "/search": "search-daft-punk.json",
            "/releases/": "release-discovery.json",
            "/artists/": "artist-daft-punk.json",
        ]))
    }

    func testSearchDecodesTracksReleasesArtists() async throws {
        let r = try await client().search("daft punk discovery")
        XCTAssertFalse(r.tracks.isEmpty)
        XCTAssertFalse(r.releases.isEmpty)
        XCTAssertEqual(r.artists.first?.name, "Daft Punk")
        let digitalLove = try XCTUnwrap(r.tracks.first { $0.title == "Digital Love" })
        XCTAssertEqual(digitalLove.primaryArtist, "Daft Punk")
        XCTAssertEqual(digitalLove.releaseId, "155102851176075264")
        XCTAssertEqual(digitalLove.duration, 301.373, accuracy: 0.001) // ms → s
        XCTAssertEqual(digitalLove.isrc, "GBDUW0000058")
    }

    func testReleaseDecodesTrackList() async throws {
        let r = try await client().release(id: "155102851176075264")
        XCTAssertEqual(r.title, "Discovery")
        XCTAssertEqual(r.kind, .album)
        XCTAssertEqual(r.year, 2001)
        XCTAssertEqual(r.tracks.count, 14)
        XCTAssertEqual(r.tracks.first?.title, "One More Time")
        XCTAssertEqual(r.tracks.first?.trackNumber, 1)
        XCTAssertEqual(r.tracks.first?.releaseTitle, "Discovery")
        XCTAssertEqual(r.tracks.first?.artists.first?.name, "Daft Punk")
    }

    func testArtistDecodes() async throws {
        let a = try await client().artist(id: "153542153123926016")
        XCTAssertEqual(a.name, "Daft Punk")
        XCTAssertFalse(a.albums.isEmpty)
        XCTAssertFalse(a.topTracks.isEmpty)
    }

    func testEmptyQueryDoesNotHitNetwork() async throws {
        let r = try await CatalogClient(transport: FixtureTransport(routes: [:])).search("   ")
        XCTAssertTrue(r.tracks.isEmpty)
    }

    func testTrackRoundTripsThroughCodable() throws {
        let t = Track(id: "1", title: "T", artists: [ArtistRef(id: "a", name: "A")], releaseId: "r",
                      duration: 200, trackNumber: 3, releaseTitle: "R")
        let back = try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back, t)
    }
}
