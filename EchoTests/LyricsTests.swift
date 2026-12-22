import XCTest
@testable import EchoKit

/// Answers LRCLIB paths with inline JSON, and records the URLs asked for.
private final class LRCLIBStub: HTTPTransport, @unchecked Sendable {
    var get: (Int, String)
    var search: (Int, String)
    private(set) var urls: [URL] = []

    init(get: (Int, String), search: (Int, String) = (200, "[]")) {
        self.get = get
        self.search = search
    }

    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        urls.append(url)
        let (status, body) = url.path.hasSuffix("/get") ? get : search
        return (Data(body.utf8), status)
    }
}

final class LyricsTests: XCTestCase {
    private let track = Track(id: "t1", title: "Flower In A Hurricane (feat. Tame Impala) [From GTAVI: Original Score]",
                              artists: [ArtistRef(id: "1", name: "Justice")], duration: 221, releaseTitle: "Starting From Zero")

    func testParsesStampsOffsetsAndRepeatedLines() {
        let lrc = """
        [ar:Justice]
        [offset:+500]
        [00:12.50]Only love never hesitates
        [00:20.00][01:05.25]Like a flower in a hurricane
        [00:30]
        not a lyric line
        [xx:yy]Bad stamp kept out
        """
        let lines = Lyrics.parseLRC(lrc)
        XCTAssertEqual(lines.map(\.text), ["Only love never hesitates", "Like a flower in a hurricane", "", "Like a flower in a hurricane"])
        XCTAssertEqual(lines.map(\.time), [12.0, 19.5, 29.5, 64.75])
    }

    func testCurrentLine() {
        let lyrics = Lyrics(lines: [.init(time: 5, text: "a"), .init(time: 10, text: "b"), .init(time: 15, text: "c")])
        XCTAssertNil(lyrics.lineIndex(at: 2))
        XCTAssertEqual(lyrics.lineIndex(at: 5), 0)
        XCTAssertEqual(lyrics.lineIndex(at: 12), 1)
        XCTAssertEqual(lyrics.lineIndex(at: 999), 2)
    }

    func testCleanTitleDropsCreditsAndSoundtrackNotes() {
        XCTAssertEqual(LyricsClient.cleanTitle(track.title), "Flower In A Hurricane")
        XCTAssertEqual(LyricsClient.cleanTitle("Stress ft. Someone"), "Stress")
    }

    func testSiteTrackNamedArtistThenTitle() async throws {
        let song = Track(id: SoundCloudTrack.idPrefix + "42", title: "Stromae - Papaoutai", artists: [ArtistRef(id: "2", name: "Casablanca Records")], duration: 232)
        let named = try XCTUnwrap(LyricsClient.nameInTitle(of: song))
        XCTAssertEqual(named.artist, "Stromae")
        XCTAssertEqual(named.title, "Papaoutai")
        // A catalog track keeps its own title and artist.
        XCTAssertNil(LyricsClient.nameInTitle(of: Track(id: "3", title: "Alive - Live", artists: [ArtistRef(id: "4", name: "Daft Punk")], duration: 200)))

        let stub = LRCLIBStub(get: (200, #"{"duration":232,"instrumental":false,"plainLyrics":null,"syncedLyrics":"[00:01.00]Où t'es"}"#))
        let lyrics = try await LyricsClient(transport: stub, cacheDirectory: nil).lyrics(for: song)
        XCTAssertEqual(lyrics?.lines.first?.text, "Où t'es")
        let query = URLComponents(url: try XCTUnwrap(stub.urls.first), resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query.first { $0.name == "artist_name" }?.value, "Stromae")
        XCTAssertEqual(query.first { $0.name == "track_name" }?.value, "Papaoutai")
        XCTAssertEqual(stub.urls.count, 1)
    }

    func testExactLookupWithSyncedLyrics() async throws {
        let stub = LRCLIBStub(get: (200, #"{"duration":221,"instrumental":false,"plainLyrics":"Only love","syncedLyrics":"[00:01.00]Only love"}"#))
        let client = LyricsClient(transport: stub, cacheDirectory: nil)
        let lyrics = try await client.lyrics(for: track)
        XCTAssertEqual(lyrics?.lines, [.init(time: 1, text: "Only love")])
        let query = URLComponents(url: try XCTUnwrap(stub.urls.first), resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query.first { $0.name == "track_name" }?.value, "Flower In A Hurricane")
        XCTAssertEqual(query.first { $0.name == "duration" }?.value, "221")
        XCTAssertEqual(stub.urls.count, 1)
        // Cached in memory.
        _ = try await client.lyrics(for: track)
        XCTAssertEqual(stub.urls.count, 1)
    }

    func testFallsBackToSearchAndPicksSyncedWithinFiveSeconds() async throws {
        let stub = LRCLIBStub(get: (404, #"{"code":404}"#), search: (200, """
        [{"duration":300,"syncedLyrics":"[00:01.00]Live version"},
         {"duration":223,"plainLyrics":"Plain studio"},
         {"duration":219,"plainLyrics":"x","syncedLyrics":"[00:02.00]Studio"}]
        """))
        let lyrics = try await LyricsClient(transport: stub, cacheDirectory: nil).lyrics(for: track)
        XCTAssertEqual(lyrics?.lines.first?.text, "Studio")
    }

    func testInstrumentalAndMissing() async throws {
        let instrumental = LRCLIBStub(get: (200, #"{"duration":235,"instrumental":true,"plainLyrics":null,"syncedLyrics":null}"#))
        let a = try await LyricsClient(transport: instrumental, cacheDirectory: nil).lyrics(for: track)
        XCTAssertEqual(a?.instrumental, true)

        let missing = LRCLIBStub(get: (404, "{}"), search: (200, "[]"))
        let b = try await LyricsClient(transport: missing, cacheDirectory: nil).lyrics(for: track)
        XCTAssertNil(b)
    }

    func testServerErrorThrowsAndIsNotCached() async throws {
        let stub = LRCLIBStub(get: (503, ""))
        let client = LyricsClient(transport: stub, cacheDirectory: nil)
        do { _ = try await client.lyrics(for: track); XCTFail("expected an error") } catch {}
        stub.get = (200, #"{"duration":221,"syncedLyrics":"[00:01.00]Back"}"#)
        let lyrics = try await client.lyrics(for: track)
        XCTAssertEqual(lyrics?.lines.first?.text, "Back")
    }

    func testDiskCacheServesASecondClient() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrics-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = LRCLIBStub(get: (200, #"{"duration":221,"syncedLyrics":"[00:01.00]Saved"}"#))
        _ = try await LyricsClient(transport: first, cacheDirectory: dir).lyrics(for: track)
        let second = LRCLIBStub(get: (500, ""))
        let lyrics = try await LyricsClient(transport: second, cacheDirectory: dir).lyrics(for: track)
        XCTAssertEqual(lyrics?.lines.first?.text, "Saved")
        XCTAssertTrue(second.urls.isEmpty)
    }
}
