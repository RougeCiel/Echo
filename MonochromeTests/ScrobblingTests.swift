import XCTest
@testable import MonochromeKit

/// Records POSTs and answers them with a fixed reply.
private final class PostRecorder: HTTPTransport, @unchecked Sendable {
    var reply: (Int, String)
    private(set) var posts: [(url: URL, body: String, headers: [String: String])] = []

    init(reply: (Int, String) = (200, #"{"status":"ok"}"#)) { self.reply = reply }

    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        (Data(reply.1.utf8), reply.0)
    }

    func post(_ url: URL, body: Data, headers: [String: String]) async throws -> (Data, Int) {
        posts.append((url, String(decoding: body, as: UTF8.self), headers))
        return (Data(reply.1.utf8), reply.0)
    }
}

final class ScrobblingTests: XCTestCase {
    private func scrobble(_ title: String = "Genesis", duration: TimeInterval = 234, at t: TimeInterval = 1_700_000_000) -> Scrobble {
        Scrobble(title: title, artist: "Justice", album: "Justice", duration: duration, trackNumber: 1, startedAt: Date(timeIntervalSince1970: t))
    }

    func testThresholdIsHalfOrFourMinutes() {
        XCTAssertNil(ListenTracker.threshold(for: 25))
        XCTAssertEqual(ListenTracker.threshold(for: 200), 100)
        XCTAssertEqual(ListenTracker.threshold(for: 600), 240)
    }

    func testTrackerReportsOnceAfterEnoughHeardTime() {
        var tracker = ListenTracker()
        tracker.start(scrobble(duration: 200))
        XCTAssertNil(tracker.heard(60))
        XCTAssertNil(tracker.heard(39))
        XCTAssertEqual(tracker.heard(1)?.title, "Genesis")
        XCTAssertNil(tracker.heard(100), "reported once")
        tracker.start(scrobble("Phantom", duration: 20))
        XCTAssertNil(tracker.heard(20), "too short to count")
    }

    func testListenBrainzBody() throws {
        let service = ListenBrainzService(token: "tok", transport: PostRecorder())
        let data = try service.body(type: "single", [scrobble()], timestamps: true)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["listen_type"] as? String, "single")
        let listen = try XCTUnwrap((json["payload"] as? [[String: Any]])?.first)
        XCTAssertEqual(listen["listened_at"] as? Int, 1_700_000_000)
        let meta = try XCTUnwrap(listen["track_metadata"] as? [String: Any])
        XCTAssertEqual(meta["artist_name"] as? String, "Justice")
        XCTAssertEqual(meta["release_name"] as? String, "Justice")
        XCTAssertEqual((meta["additional_info"] as? [String: Any])?["duration_ms"] as? Int, 234_000)
    }

    func testListenBrainzSendsTokenAndNowPlayingHasNoTimestamp() async throws {
        let recorder = PostRecorder()
        let service = ListenBrainzService(base: URL(string: "https://maloja.example/apis/listenbrainz")!, token: "tok", transport: recorder)
        try await service.nowPlaying(scrobble())
        let post = try XCTUnwrap(recorder.posts.first)
        XCTAssertEqual(post.url.absoluteString, "https://maloja.example/apis/listenbrainz/1/submit-listens")
        XCTAssertEqual(post.headers["Authorization"], "Token tok")
        XCTAssertTrue(post.body.contains("playing_now"))
        XCTAssertFalse(post.body.contains("listened_at"))
    }

    func testListenBrainzRefusedToken() async {
        let service = ListenBrainzService(token: "bad", transport: PostRecorder(reply: (401, #"{"error":"Invalid authorization token."}"#)))
        do {
            try await service.submit([scrobble()])
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ScrobbleError, .unauthorized("Jeton refusé par le serveur."))
        }
    }

    func testLastFMSignatureAndBody() async throws {
        // name+value pairs sorted by name, then the secret.
        XCTAssertEqual(LastFMService.signature(["method": "m", "api_key": "k"], secret: "s"), "5dd0ce30562248a4420bdd096e3e0060")
        let recorder = PostRecorder(reply: (200, #"{"scrobbles":{}}"#))
        let service = LastFMService(root: LastFMService.lastFM, apiKey: "key", secret: "sec", sessionKey: "sk", id: "lastfm", transport: recorder)
        try await service.submit([scrobble(), scrobble("Let There Be Light", at: 1_700_000_300)])
        let body = try XCTUnwrap(recorder.posts.first?.body)
        XCTAssertTrue(body.contains("method=track.scrobble"))
        XCTAssertTrue(body.contains("track%5B1%5D=Let%20There%20Be%20Light"))
        XCTAssertTrue(body.contains("timestamp%5B0%5D=1700000000"))
        XCTAssertTrue(body.contains("api_sig="))
        XCTAssertTrue(body.contains("format=json"))
    }

    func testLastFMErrorCodes() async {
        let service = LastFMService(root: LastFMService.lastFM, apiKey: "k", secret: "s", sessionKey: "x", id: "lastfm",
                                    transport: PostRecorder(reply: (403, #"{"error":9,"message":"Invalid session key"}"#)))
        do {
            try await service.nowPlaying(scrobble())
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ScrobbleError, .unauthorized("Session expirée : reconnecte-toi."))
        }
    }

    func testLastFMLogin() async throws {
        let recorder = PostRecorder(reply: (200, #"{"session":{"name":"rouge","key":"abc","subscriber":0}}"#))
        let session = try await LastFMService.login(root: LastFMService.libreFM, apiKey: "k", secret: "s",
                                                    username: "rouge", password: "pw", transport: recorder)
        XCTAssertEqual(session.key, "abc")
        XCTAssertEqual(session.name, "rouge")
        XCTAssertTrue(recorder.posts.first?.body.contains("method=auth.getMobileSession") ?? false)
    }

    func testQueueKeepsWhatFailedAndPersists() async throws {
        var queue = ScrobbleQueue()
        for i in 0..<60 { queue.add(scrobble("T\(i)", at: Double(i)), for: ["listenbrainz", "lastfm"]) }
        let failing = ListenBrainzService(token: "t", transport: PostRecorder(reply: (503, "")))
        do { try await queue.flush(to: failing); XCTFail("expected an error") } catch {}
        XCTAssertEqual(queue.count(for: "listenbrainz"), 60)

        let recorder = PostRecorder()
        try await queue.flush(to: ListenBrainzService(token: "t", transport: recorder))
        XCTAssertEqual(recorder.posts.count, 2, "50 then 10")
        XCTAssertEqual(queue.count(for: "listenbrainz"), 0)
        XCTAssertEqual(queue.count(for: "lastfm"), 60, "other services untouched")

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("scrobbles-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try queue.save(to: url)
        XCTAssertEqual(ScrobbleQueue.load(from: url), queue)
    }
}
