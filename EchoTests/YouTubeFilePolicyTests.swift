import EchoKit
import XCTest

final class YouTubeFilePolicyTests: XCTestCase {
    func testPreparedAfterSixSecondsOnceTheStreamIsFound() {
        XCTAssertFalse(YouTubeFilePolicy.shouldPrepare(loadingFor: 5.9, streamFound: true))
        XCTAssertTrue(YouTubeFilePolicy.shouldPrepare(loadingFor: 6, streamFound: true))
        XCTAssertFalse(YouTubeFilePolicy.shouldPrepare(loadingFor: 30, streamFound: false))
    }

    func testTheFileIsReadyBeforeTheArbitrationCanPickYouTube() {
        XCTAssertLessThan(YouTubeFilePolicy.prepareAfter + 5, SourceArbitration.stuckGrace)
        XCTAssertLessThan(YouTubeFilePolicy.prepareAfter + 5, SourceArbitration.noMetadataGrace)
    }

    func testCacheShareOfTheQuota() {
        let mb: Int64 = 1_048_576
        XCTAssertEqual(YouTubeFilePolicy.cacheLimit(quota: 2048 * mb), 2048 * mb / 10)
        // The smallest quota still holds about ten tracks of 5 MB.
        XCTAssertGreaterThanOrEqual(YouTubeFilePolicy.cacheLimit(quota: StreamCachePolicy.quotaChoices[0]), 50 * mb)
        XCTAssertEqual(YouTubeFilePolicy.cacheLimit(quota: -1), 0)
    }

    func testTorrentsGetWhatYouTubeLeaves() {
        XCTAssertEqual(YouTubeFilePolicy.torrentQuota(quota: 1000, youtubeBytes: 100), 900)
        XCTAssertEqual(YouTubeFilePolicy.torrentQuota(quota: 1000, youtubeBytes: 0), 1000)
        XCTAssertEqual(YouTubeFilePolicy.torrentQuota(quota: 100, youtubeBytes: 300), 0)
        XCTAssertEqual(YouTubeFilePolicy.torrentQuota(quota: 1000, youtubeBytes: -5), 1000)
    }

    func testNoTorrentOnlyWhenNoneWasFound() {
        XCTAssertTrue(YouTubeFilePolicy.foundNoTorrent(raced: false, error: SourceError.noTorrent("Album"), conclusive: true))
        XCTAssertTrue(YouTubeFilePolicy.foundNoTorrent(raced: false, error: SourceError.noRelease, conclusive: false))
        // Torrents found but stalled, dead or without the song.
        XCTAssertFalse(YouTubeFilePolicy.foundNoTorrent(raced: true, error: SourceError.noTorrent("Album"), conclusive: true))
        XCTAssertFalse(YouTubeFilePolicy.foundNoTorrent(raced: true, error: URLError(.timedOut), conclusive: true))
        // The search itself failed: nothing learnt.
        XCTAssertFalse(YouTubeFilePolicy.foundNoTorrent(raced: false, error: URLError(.notConnectedToInternet), conclusive: true))
        // The providers timed out or failed: their "nothing" says little.
        XCTAssertFalse(YouTubeFilePolicy.foundNoTorrent(raced: false, error: SourceError.noTorrent("Album"), conclusive: false))
    }

    func testFailedFileRetriedLater() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(YouTubeFilePolicy.mayRetryFile(failedAt: nil, now: t0))
        XCTAssertFalse(YouTubeFilePolicy.mayRetryFile(failedAt: t0, now: t0.addingTimeInterval(60)))
        XCTAssertTrue(YouTubeFilePolicy.mayRetryFile(failedAt: t0, now: t0.addingTimeInterval(YouTubeFilePolicy.failedFileMemory)))
    }
}

final class YouTubeOnlyTracksTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testRecordThenFind() {
        var tracks = YouTubeOnlyTracks()
        tracks.record(trackId: "t1", videoId: "0m3oEecqkLU", title: "Jealous", codec: "AAC 128 kbit/s", now: t0)
        let entry = tracks.entry(for: "t1", now: t0.addingTimeInterval(3600))
        XCTAssertEqual(entry?.videoId, "0m3oEecqkLU")
        XCTAssertEqual(entry?.title, "Jealous")
        XCTAssertEqual(entry?.codec, "AAC 128 kbit/s")
        XCTAssertNil(tracks.entry(for: "t2", now: t0))
    }

    func testExpiresAfterAWeek() {
        var tracks = YouTubeOnlyTracks()
        tracks.record(trackId: "t1", videoId: "v", title: "", codec: "", now: t0)
        XCTAssertNotNil(tracks.entry(for: "t1", now: t0.addingTimeInterval(YouTubeOnlyTracks.lifetime - 1)))
        XCTAssertNil(tracks.entry(for: "t1", now: t0.addingTimeInterval(YouTubeOnlyTracks.lifetime)))
    }

    func testRecordingAgainReplacesAndRestartsTheLifetime() {
        var tracks = YouTubeOnlyTracks()
        tracks.record(trackId: "t1", videoId: "old", title: "", codec: "", now: t0)
        let later = t0.addingTimeInterval(YouTubeOnlyTracks.lifetime - 10)
        tracks.record(trackId: "t1", videoId: "new", title: "", codec: "", now: later)
        XCTAssertEqual(tracks.entries.count, 1)
        XCTAssertEqual(tracks.entry(for: "t1", now: later.addingTimeInterval(100))?.videoId, "new")
    }

    func testForgetWhenATorrentPlays() {
        var tracks = YouTubeOnlyTracks()
        tracks.record(trackId: "t1", videoId: "v", title: "", codec: "", now: t0)
        XCTAssertTrue(tracks.forget(trackId: "t1"))
        XCTAssertFalse(tracks.forget(trackId: "t1"))
        XCTAssertNil(tracks.entry(for: "t1", now: t0))
    }

    func testCappedMostRecentFirst() {
        var tracks = YouTubeOnlyTracks()
        for n in 0...YouTubeOnlyTracks.limit {
            tracks.record(trackId: "t\(n)", videoId: "v\(n)", title: "", codec: "", now: t0)
        }
        XCTAssertEqual(tracks.entries.count, YouTubeOnlyTracks.limit)
        XCTAssertEqual(tracks.entries.first?.trackId, "t\(YouTubeOnlyTracks.limit)")
        XCTAssertNil(tracks.entry(for: "t0", now: t0))
    }

    func testCodableRoundTrip() throws {
        var tracks = YouTubeOnlyTracks()
        tracks.record(trackId: "t1", videoId: "v", title: "Titre", codec: "AAC 128 kbit/s", now: t0)
        let decoded = try JSONDecoder().decode(YouTubeOnlyTracks.self, from: JSONEncoder().encode(tracks))
        XCTAssertEqual(decoded, tracks)
    }
}
