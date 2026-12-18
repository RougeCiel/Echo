import XCTest
@testable import EchoKit

/// soundcloud.com, its script, and api-v2: answers by path; the client_id
/// "old" is refused (401) to test its rotation.
private final class SoundCloudTransport: HTTPTransport, @unchecked Sendable {
    let lock = NSLock()
    private(set) var requests: [URL] = []
    let newId = String(repeating: "b", count: 32)

    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        lock.withLock { requests.append(url) }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let clientId = query.first { $0.name == "client_id" }?.value
        switch (url.host ?? "", url.path) {
        case ("soundcloud.com", _):
            return (Data(#"<script crossorigin src="https://a-v2.sndcdn.com/assets/0-aaa.js"></script><script crossorigin src="https://a-v2.sndcdn.com/assets/55-bbb.js"></script>"#.utf8), 200)
        case (_, "/assets/55-bbb.js"):
            return (Data(#"…,{client_id:"\#(newId)",env:"production"}"#.utf8), 200)
        case (_, "/assets/0-aaa.js"):
            return (Data("var a=1".utf8), 200)
        case ("api-v2.soundcloud.com", _) where clientId != newId:
            return (Data(), 401)
        case ("api-v2.soundcloud.com", "/search/tracks"):
            return (try Fixture.data("soundcloud-search.json"), 200)
        case ("api-v2.soundcloud.com", "/tracks/2459364408"):
            let root = try JSONSerialization.jsonObject(with: Fixture.data("soundcloud-search.json")) as! [String: Any]
            let item = (root["collection"] as! [[String: Any]]).first { "\($0["id"]!)" == "2459364408" }!
            return (try JSONSerialization.data(withJSONObject: item), 200)
        case ("api-v2.soundcloud.com", let path) where path.hasPrefix("/media/"):
            XCTAssertEqual(query.first { $0.name == "track_authorization" }?.value, "AUTH2459364408")
            return (Data(#"{"url":"https://playback.media-streaming.soundcloud.cloud/x/aac_160k/y/playlist.m3u8?expires=1797616077&Policy=p"}"#.utf8), 200)
        default:
            return (Data(), 404)
        }
    }
}

final class SoundCloudTests: XCTestCase {
    private func source(_ transport: SoundCloudTransport, savedId: String? = "old") -> SoundCloudSource {
        let defaults = UserDefaults(suiteName: "SoundCloudTests-\(UUID().uuidString)")!
        if let savedId { defaults.set(savedId, forKey: SoundCloudSource.clientIdKey) }
        return SoundCloudSource(transport: transport, defaults: defaults)
    }

    func testFindsTheClientIdInTheSiteScripts() {
        let html = #"<script crossorigin src="https://a-v2.sndcdn.com/assets/57-13e95d26.js"></script>"#
        XCTAssertEqual(SoundCloudSource.scriptURLs(in: html).map(\.lastPathComponent), ["57-13e95d26.js"])
        XCTAssertEqual(SoundCloudSource.clientId(inScript: #"o={client_id:"wWpjnJprPZHR7iMxKjkXiVEcOEGPrC6t",x:1}"#),
                       "wWpjnJprPZHR7iMxKjkXiVEcOEGPrC6t")
        XCTAssertNil(SoundCloudSource.clientId(inScript: #"client_id:"short""#))
    }

    func testSearchKeepsOnlyWhatPlays() async {
        let transport = SoundCloudTransport()
        let found = await source(transport).search(tracks: "daft punk one more time")
        // The previews (SNIP) and the DRM upload are left out; AAC and MP3-only stay.
        XCTAssertEqual(found.map(\.id), ["199428706", "2459364408", "142798974"])
        let remix = found[1]
        XCTAssertEqual(remix.title, "Daft Punk - One More Time (MAYETRIX & cara Remix)")
        XCTAssertEqual(remix.artist, "MAYETRIX, cara")
        XCTAssertEqual(remix.uploader, "MAYETRIX")
        XCTAssertEqual(remix.duration, 178.332, accuracy: 0.001)
        XCTAssertEqual(remix.artworkURL?.lastPathComponent, "artworks-hBpV0iODgOINSwcV-arINUw-t500x500.jpg")
        XCTAssertEqual(remix.track.id, "soundcloud:2459364408")
        XCTAssertEqual(SoundCloudTrack.id(of: remix.track), "2459364408")
        XCTAssertTrue(remix.track.isFromSite)
        // The saved id was refused: a new one was read from the site, then the search ran again.
        let paths = transport.requests.map(\.path)
        XCTAssertEqual(paths.filter { $0 == "/search/tracks" }.count, 2)
        XCTAssertTrue(paths.contains("/assets/55-bbb.js"))
    }

    func testTranscodingChoice() {
        func entry(_ proto: String, _ mime: String, _ preset: String, snipped: Bool = false) -> [String: Any] {
            ["url": "https://api-v2.soundcloud.com/media/\(preset)/\(proto)", "preset": preset, "snipped": snipped,
             "format": ["protocol": proto, "mime_type": mime]]
        }
        let aac96 = entry("hls", "audio/mp4; codecs=\"mp4a.40.2\"", "aac_96k")
        let aac160 = entry("hls", "audio/mp4; codecs=\"mp4a.40.2\"", "aac_160k")
        let best = SoundCloudSource.bestTranscoding([aac96, aac160, entry("hls", "audio/mpegurl", "abr_sq")])
        XCTAssertEqual(best?.preset, "aac_160k")
        XCTAssertEqual(best?.isHLS, true)
        XCTAssertEqual(best?.label, "AAC 160 kbit/s")
        let mp3 = SoundCloudSource.bestTranscoding([entry("hls", "audio/mpeg", "mp3_0_0"), entry("progressive", "audio/mpeg", "mp3_0_0")])
        XCTAssertEqual(mp3?.isHLS, false)
        XCTAssertEqual(mp3?.label, "MP3 128 kbit/s")
        // Previews only, or DRM next to plain entries: nothing plays.
        XCTAssertNil(SoundCloudSource.bestTranscoding([entry("progressive", "audio/mpeg", "mp3_1_0", snipped: true)]))
        XCTAssertNil(SoundCloudSource.bestTranscoding([aac160, entry("ctr-encrypted-hls", "audio/mp4", "aac_160k")]))
    }

    func testStreamResolvesTheAACPlaylist() async {
        let transport = SoundCloudTransport()
        let sc = source(transport, savedId: transport.newId)
        guard case .hls(let stream)? = await sc.stream(id: "2459364408") else { return XCTFail("no HLS stream") }
        XCTAssertEqual(stream.url.lastPathComponent, "playlist.m3u8")
        XCTAssertEqual(stream.videoId, "soundcloud-2459364408")
        XCTAssertEqual(stream.codecLabel, "AAC 160 kbit/s")
        XCTAssertEqual(stream.expires, Date(timeIntervalSince1970: 1797616077))
        let resolve = transport.requests.first { $0.path.hasPrefix("/media/") }
        XCTAssertTrue(resolve?.path.hasSuffix("/stream/hls") == true)
        let missing = await sc.stream(id: "404")
        XCTAssertNil(missing)
    }

    func testMatchesOnlyTheArtistsOwnUpload() {
        func sc(_ id: String, _ title: String, artist: String, uploader: String? = nil, duration: TimeInterval) -> SoundCloudTrack {
            SoundCloudTrack(id: id, title: title, artist: artist, uploader: uploader ?? artist, duration: duration, artworkURL: nil, pageURL: nil)
        }
        let listed = Track(id: "1", title: "Midnight City", artists: [ArtistRef(id: "a", name: "M83")], duration: 244)
        let remix = sc("1", "M83 - Midnight City (Eric Prydz Remix)", artist: "fan", duration: 244)
        let longer = sc("2", "Midnight City", artist: "M83", duration: 300)
        let byFan = sc("3", "Midnight City", artist: "somebody", duration: 244)
        let dashed = sc("4", "M83 - Midnight City", artist: "label uploads", duration: 243)
        let own = sc("5", "Midnight City", artist: "M83", uploader: "M83 Official", duration: 245)
        XCTAssertEqual(SoundCloudSource.best([remix, longer, byFan, dashed], for: listed, artists: ["M83"])?.id, "4")
        XCTAssertEqual(SoundCloudSource.best([remix, own], for: listed, artists: ["M83"])?.id, "5")
        XCTAssertNil(SoundCloudSource.best([remix, longer, byFan], for: listed, artists: ["M83"]))
    }

    func testPlaceholder() {
        let url = SoundCloudSource.placeholder(id: "123")
        XCTAssertEqual(SoundCloudSource.id(ofPlaceholder: url), "123")
        XCTAssertNil(SoundCloudSource.id(ofPlaceholder: URL(string: "https://soundcloud.com/x")!))
    }
}
