import XCTest
@testable import EchoKit

/// Answers InnerTube requests from the youtube fixtures (recorded live by
/// tools/youtube-fixtures.py), counts them and keeps their bodies.
private final class InnerTubeTransport: HTTPTransport, @unchecked Sendable {
    struct Call {
        let url: URL
        let headers: [String: String]
        let body: [String: Any]?
        var kind: String {
            if url.path.hasSuffix("/search") { return url.host == "music.youtube.com" ? "music" : "web" }
            if url.path.hasSuffix("/player") {
                return (((body?["context"] as? [String: Any])?["client"] as? [String: Any])?["clientName"] as? String) ?? "player"
            }
            return "get"
        }
        var query: String? { body?["query"] as? String }
    }

    /// Fixture name (or an inline m3u8 or JSON) and status per call; nil: 404.
    var route: (Call) -> (String, Int)?
    var delay: TimeInterval = 0
    /// The HLS master's URLs expire then (the recorded ones are past).
    let expire = Int(Date().timeIntervalSince1970) + 6 * 3600
    private let lock = NSLock()
    private var _calls: [Call] = []
    var calls: [Call] { lock.withLock { _calls } }
    func count(_ kind: String) -> Int { calls.filter { $0.kind == kind }.count }

    init(route: @escaping (Call) -> (String, Int)? = InnerTubeTransport.labrinth) {
        self.route = route
    }

    /// The Labrinth – Jealous recordings: ISRC searches answer another track's (Around the World),
    /// text searches find it.
    static func labrinth(_ call: Call) -> (String, Int)? {
        switch call.kind {
        case "music": return (call.query?.hasPrefix("GB") == true ? "music-search-isrc.json" : "music-search.json", 200)
        case "web": return ("web-search.json", 200)
        case "IOS_PRODUCER": return ("player-ios-producer.json", 200)
        case "VISIONOS": return ("player-visionos.json", 200)
        default: return call.url.host == "manifest.googlevideo.com" ? ("hls-master.m3u8", 200) : nil
        }
    }

    func get(_ url: URL, headers: [String: String]) async throws -> (Data, Int) {
        try await answer(Call(url: url, headers: headers, body: nil))
    }

    func post(_ url: URL, body: Data, headers: [String: String]) async throws -> (Data, Int) {
        try await answer(Call(url: url, headers: headers, body: try JSONSerialization.jsonObject(with: body) as? [String: Any]))
    }

    private func answer(_ call: Call) async throws -> (Data, Int) {
        lock.withLock { _calls.append(call) }
        if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        guard let (file, status) = route(call) else { return (Data(), 404) }
        if file.hasPrefix("#EXTM3U") || file.hasPrefix("{") { return (Data(file.utf8), status) }
        var data = try YouTubeFixture.data(file)
        if file.hasSuffix(".m3u8") {
            let text = String(decoding: data, as: UTF8.self)
                .replacingOccurrences(of: #"/expire/\d+/"#, with: "/expire/\(expire)/", options: .regularExpression)
            data = Data(text.utf8)
        }
        return (data, status)
    }
}

enum YouTubeFixture {
    static func data(_ name: String) throws -> Data {
        let url = Bundle(for: FixtureAnchor.self).url(forResource: name, withExtension: nil, subdirectory: "Fixtures/youtube")
        return try Data(contentsOf: XCTUnwrap(url, "fixture youtube/\(name)"))
    }

    static func text(_ name: String) throws -> String { String(decoding: try data(name), as: UTF8.self) }
}

private func track(_ title: String, _ artists: [String], _ duration: TimeInterval, isrc: String? = nil, id: String = "t1") -> Track {
    Track(id: id, title: title, artists: artists.enumerated().map { ArtistRef(id: "\($0.offset)", name: $0.element) },
          duration: duration, isrc: isrc)
}

private func result(_ title: String, _ artists: [String], _ duration: TimeInterval?, _ kind: YouTubeMatch.Kind,
                    channel: String? = nil) -> YouTubeSearch.Result {
    YouTubeSearch.Result(videoId: "v", title: title, artists: artists, album: nil,
                         channel: channel ?? artists.joined(separator: ", "), duration: duration, kind: kind)
}

private let jealous = track("Jealous", ["Labrinth"], 286, isrc: "GBHMU1400291")

final class YouTubeSearchTests: XCTestCase {
    func testMusicSearchParsesSongs() throws {
        let page = try XCTUnwrap(YouTubeSearch.parseMusic(try YouTubeFixture.data("music-search.json")))
        XCTAssertGreaterThanOrEqual(page.results.count, 10)
        XCTAssertNotNil(page.visitorData)
        let first = try XCTUnwrap(page.results.first)
        XCTAssertEqual(first, YouTubeSearch.Result(videoId: "0m3oEecqkLU", title: "Jealous", artists: ["Labrinth"],
                                                   album: "Jealous - EP", channel: "Labrinth", duration: 288, kind: .artTrack))
        let feat = try XCTUnwrap(page.results.first { $0.videoId == "LaSpIjnsqDE" })
        XCTAssertEqual(feat.title, "Jealous (feat. Ella Mai)")
        XCTAssertEqual(feat.artists, ["Kiana Ledé"])
        XCTAssertEqual(feat.duration, 226)
    }

    func testMusicSearchReadsUploadsWithoutArtistLinks() throws {
        let page = try XCTUnwrap(YouTubeSearch.parseMusic(try YouTubeFixture.data("music-search-isrc.json")))
        let first = try XCTUnwrap(page.results.first)
        XCTAssertEqual(first.videoId, "9xCGyIHjF1I")
        XCTAssertEqual(first.kind, .upload)
        XCTAssertEqual(first.channel, "Skyrock FM")
        XCTAssertEqual(first.duration, 256)
        XCTAssertEqual(page.results.first { $0.videoId == "HSOuYYF0qCA" }?.kind, .officialVideo)
    }

    func testWebSearchParsesVideosAndSkipsPlaylists() throws {
        let page = try XCTUnwrap(YouTubeSearch.parseWeb(try YouTubeFixture.data("web-search.json")))
        XCTAssertNotNil(page.visitorData)
        XCTAssertEqual(page.results.count, 18, "the two playlist lockups are skipped")
        XCTAssertEqual(page.results[0], YouTubeSearch.Result(videoId: "50VWOBi0VFs", title: "Labrinth - Jealous (Official Video)",
                                                             artists: ["Labrinth"], album: nil, channel: "Labrinth",
                                                             duration: 287, kind: .officialVideo))
        XCTAssertEqual(page.results[1].videoId, "v5nrZ5sHgxk")
        XCTAssertEqual(page.results[1].kind, .upload)
        XCTAssertEqual(page.results[2].kind, .upload, "a verified (not artist) channel is an upload")
    }

    func testWebSearchParsesVideoLockups() throws {
        let json = """
        {"responseContext":{"visitorData":"vd"},"contents":[
          {"lockupViewModel":{"contentType":"LOCKUP_CONTENT_TYPE_VIDEO","contentId":"abcdefghijk",
            "contentImage":{"thumbnailViewModel":{"overlays":[{"thumbnailBottomOverlayViewModel":{"badges":[
              {"thumbnailBadgeViewModel":{"text":"3:28"}}]}}]}},
            "metadata":{"lockupMetadataViewModel":{"title":{"content":"Alors on danse"},
              "metadata":{"contentMetadataViewModel":{"metadataRows":[{"metadataParts":[{"text":{"content":"Stromae - Topic"}}]}]}}}}}},
          {"lockupViewModel":{"contentType":"LOCKUP_CONTENT_TYPE_PLAYLIST","contentId":"PL1"}}]}
        """
        let page = try XCTUnwrap(YouTubeSearch.parseWeb(Data(json.utf8)))
        XCTAssertEqual(page.visitorData, "vd")
        XCTAssertEqual(page.results, [YouTubeSearch.Result(videoId: "abcdefghijk", title: "Alors on danse", artists: ["Stromae"],
                                                           album: nil, channel: "Stromae - Topic", duration: 208, kind: .artTrack)])
    }

    func testWebSearchReadsThumbnailsAndViews() throws {
        let json = """
        {"contents":[
          {"videoRenderer":{"videoId":"aaaaaaaaaaa","title":{"runs":[{"text":"Amelie Lens | Boiler Room"}]},
            "ownerText":{"runs":[{"text":"Boiler Room"}]},"lengthText":{"simpleText":"1:01:00"},
            "viewCountText":{"simpleText":"3,606,602 views"},
            "thumbnail":{"thumbnails":[{"url":"https://i.ytimg.com/vi/aaaaaaaaaaa/hq720.jpg?sqp=small"},
                                       {"url":"https://i.ytimg.com/vi/aaaaaaaaaaa/hq720.jpg?sqp=large"}]}}},
          {"lockupViewModel":{"contentType":"LOCKUP_CONTENT_TYPE_VIDEO","contentId":"bbbbbbbbbbb",
            "contentImage":{"thumbnailViewModel":{"image":{"sources":[{"url":"//i.ytimg.com/vi/bbbbbbbbbbb/hqdefault.jpg"}]},
              "overlays":[{"thumbnailBottomOverlayViewModel":{"badges":[{"thumbnailBadgeViewModel":{"text":"2:04:51"}}]}}]}},
            "metadata":{"lockupMetadataViewModel":{"title":{"content":"Closing set"},
              "metadata":{"contentMetadataViewModel":{"metadataRows":[
                {"metadataParts":[{"text":{"content":"Cercle"}}]},
                {"metadataParts":[{"text":{"content":"1.2M views"}},{"text":{"content":"2 years ago"}}]}]}}}}}}]}
        """
        let page = try XCTUnwrap(YouTubeSearch.parseWeb(Data(json.utf8)))
        XCTAssertEqual(page.results.map(\.videoId), ["aaaaaaaaaaa", "bbbbbbbbbbb"])
        XCTAssertEqual(page.results[0].thumbnail?.absoluteString, "https://i.ytimg.com/vi/aaaaaaaaaaa/hq720.jpg?sqp=large")
        XCTAssertEqual(page.results[0].views, 3_606_602)
        XCTAssertEqual(page.results[0].duration, 3660)
        XCTAssertEqual(page.results[1].thumbnail?.absoluteString, "https://i.ytimg.com/vi/bbbbbbbbbbb/hqdefault.jpg")
        XCTAssertEqual(page.results[1].views, 1_200_000)
        XCTAssertEqual(page.results[1].channel, "Cercle")
        XCTAssertEqual(page.results[1].duration, 7491)
    }

    func testRecordedSetsSearchHasThumbnailsAndViews() throws {
        let page = try XCTUnwrap(YouTubeSearch.parseWeb(try YouTubeFixture.data("web-search-sets.json")))
        XCTAssertEqual(page.results.count, 20)
        let first = try XCTUnwrap(page.results.first)
        XCTAssertEqual(first.videoId, "q5Oz6Ja8iZs")
        XCTAssertEqual(first.channel, "Amelie Lens")
        XCTAssertEqual(first.duration, 3617)
        XCTAssertEqual(first.views, 3_159_398)
        XCTAssertEqual(first.thumbnail?.host, "i.ytimg.com")
        XCTAssertTrue(first.thumbnail?.path.hasSuffix("/hq720.jpg") == true)
        XCTAssertTrue(page.results.allSatisfy { $0.thumbnail != nil && $0.views != nil })
        XCTAssertTrue(page.results.allSatisfy { ($0.duration ?? 0) > 20 * 60 }, "the filter asks for videos over 20 minutes")
    }

    func testViewCounts() {
        XCTAssertEqual(YouTubeSearch.viewCount("1,234,567 views"), 1_234_567)
        XCTAssertEqual(YouTubeSearch.viewCount("1.2M views"), 1_200_000)
        XCTAssertEqual(YouTubeSearch.viewCount("870K views"), 870_000)
        XCTAssertEqual(YouTubeSearch.viewCount("2B views"), 2_000_000_000)
        XCTAssertEqual(YouTubeSearch.viewCount("1 view"), 1)
        XCTAssertEqual(YouTubeSearch.viewCount("No views"), 0)
        XCTAssertNil(YouTubeSearch.viewCount("1,234 watching"))
        XCTAssertNil(YouTubeSearch.viewCount("Cercle"))
        XCTAssertNil(YouTubeSearch.viewCount(""))
    }

    func testNotJSONIsNil() {
        XCTAssertNil(YouTubeSearch.parseMusic(Data("<html>".utf8)))
        XCTAssertNil(YouTubeSearch.parseWeb(Data()))
    }

    func testDurations() {
        XCTAssertEqual(YouTubeSearch.duration("4:48"), 288)
        XCTAssertEqual(YouTubeSearch.duration("1:02:03"), 3723)
        XCTAssertEqual(YouTubeSearch.duration(" 0:09 "), 9)
        XCTAssertNil(YouTubeSearch.duration("LIVE"))
        XCTAssertNil(YouTubeSearch.duration("4:6x"))
        XCTAssertNil(YouTubeSearch.duration("4:75"))
        XCTAssertNil(YouTubeSearch.duration("569M plays"))
    }

    func testChannelArtistNames() {
        XCTAssertEqual(YouTubeSearch.artistName(ofChannel: "Labrinth - Topic"), "Labrinth")
        XCTAssertEqual(YouTubeSearch.artistName(ofChannel: "LabrinthVEVO"), "Labrinth")
        XCTAssertEqual(YouTubeSearch.artistName(ofChannel: "VEVO"), "VEVO")
    }
}

final class YouTubeMatchingTests: XCTestCase {
    func testAcceptsAndRejects() {
        let cases: [(String, YouTubeSearch.Result, Track, Bool, UInt)] = [
            ("art track", result("Jealous", ["Labrinth"], 288, .artTrack), jealous, true, #line),
            ("official video", result("Labrinth - Jealous (Official Video)", ["Labrinth"], 287, .officialVideo), jealous, true, #line),
            ("VEVO channel", result("Labrinth - Jealous", [], 290, .officialVideo, channel: "LabrinthVEVO"), jealous, true, #line),
            ("artist only in the title", result("Labrinth - Jealous", ["Some Uploader"], 286, .upload), jealous, true, #line),
            ("lyrics", result("Labrinth - Jealous (Lyrics)", ["Vibe Music"], 289, .upload), jealous, false, #line),
            ("lyrics by the artist", result("Labrinth - Jealous (Lyric Video)", ["Labrinth"], 286, .officialVideo), jealous, false, #line),
            ("paroles", result("Labrinth - Jealous (Paroles)", ["Labrinth"], 286, .upload), jealous, false, #line),
            ("live", result("LABRINTH - Jealous | T in the Park 2015 Live", ["BBC"], 286, .upload), jealous, false, #line),
            ("cover", result("Jealous - Labrinth (Cover)", ["Labrinth"], 286, .upload), jealous, false, #line),
            ("remix", result("Labrinth - Jealous (Bakermat Remix)", ["Labrinth"], 286, .artTrack), jealous, false, #line),
            ("sped up", result("Jealous (Sped Up)", ["Labrinth"], 286, .artTrack), jealous, false, #line),
            ("slowed reverb", result("jealous (slowed + reverb)", ["Labrinth"], 286, .upload), jealous, false, #line),
            ("nightcore", result("Nightcore - Jealous (Labrinth)", ["Nightcore"], 286, .upload), jealous, false, #line),
            ("karaoke", result("Labrinth - Jealous (Karaoke Version)", ["Sing King"], 286, .upload), jealous, false, #line),
            ("8D", result("Labrinth - Jealous (8D Audio)", ["8D Tunes"], 286, .upload), jealous, false, #line),
            ("1 hour", result("Labrinth - Jealous 1 Hour", ["Loops"], 286, .upload), jealous, false, #line),
            ("instrumental", result("Labrinth - Jealous (Instrumental)", ["Labrinth"], 286, .artTrack), jealous, false, #line),
            ("another artist", result("Jealous", ["Nick Jonas"], 286, .artTrack), jealous, false, #line),
            ("another song", result("Jealous Guy", ["Labrinth"], 286, .artTrack), jealous, false, #line),
            ("no length", result("Jealous", ["Labrinth"], nil, .artTrack), jealous, false, #line),
            // Tolerance: max(4 s, 3 % of 286 = 8.58 s).
            ("art track +8 s", result("Jealous", ["Labrinth"], 294, .artTrack), jealous, true, #line),
            ("art track +9 s", result("Jealous", ["Labrinth"], 295, .artTrack), jealous, false, #line),
            ("art track -9 s", result("Jealous", ["Labrinth"], 277, .artTrack), jealous, false, #line),
            ("upload +20 s", result("Labrinth - Jealous", ["Labrinth"], 306, .upload), jealous, false, #line),
            ("video +45 s", result("Labrinth - Jealous (Official Video)", ["Labrinth"], 331, .officialVideo), jealous, true, #line),
            ("video +60 s", result("Labrinth - Jealous (Official Video)", ["Labrinth"], 346, .officialVideo), jealous, false, #line),
            ("video -10 s", result("Labrinth - Jealous (Official Video)", ["Labrinth"], 276, .officialVideo), jealous, false, #line),
            ("4 s floor", result("Song", ["A"], 64, .artTrack), track("Song", ["A"], 60), true, #line),
            ("4 s floor, 5 s off", result("Song", ["A"], 65, .artTrack), track("Song", ["A"], 60), false, #line),
            ("unknown catalog length", result("Jealous", ["Labrinth"], 500, .artTrack), track("Jealous", ["Labrinth"], 0), true, #line),
            // A catalog title with the word keeps results with it, and only them.
            ("catalog remix", result("Jealous (Bakermat Remix)", ["Labrinth"], 251, .artTrack),
             track("Jealous (Bakermat Remix)", ["Labrinth"], 251), true, #line),
            ("catalog remix, original found", result("Jealous", ["Labrinth"], 251, .artTrack),
             track("Jealous (Bakermat Remix)", ["Labrinth"], 251), false, #line),
            ("catalog title with live", result("Oasis - Live Forever (Official HD Remastered Video)", ["Oasis"], 280, .officialVideo),
             track("Live Forever", ["Oasis"], 276), true, #line),
            // feat. and bracketed parts.
            ("feat. in the catalog", result("Daft Punk - Get Lucky (Official Audio) ft. Pharrell Williams, Nile Rodgers", ["Daft Punk"],
                                            369, .officialVideo),
             track("Get Lucky (feat. Pharrell Williams & Nile Rodgers)", ["Daft Punk", "Pharrell Williams", "Nile Rodgers"], 369), true, #line),
            ("feat. in the result", result("Get Lucky (feat. Pharrell Williams)", ["Daft Punk", "Pharrell Williams"], 368, .artTrack),
             track("Get Lucky", ["Daft Punk"], 369), true, #line),
            ("radio edit", result("Alors on danse (Radio Edit)", ["Stromae"], 208, .artTrack),
             track("Alors on danse (Radio Edit)", ["Stromae"], 208), true, #line),
            ("radio edit, video title", result("Stromae - Alors On Danse (Official Music Video)", ["Stromae"], 210, .officialVideo),
             track("Alors on danse (Radio Edit)", ["Stromae"], 208), true, #line),
            // Accents and case.
            ("accents in the result", result("Stromae - Tous Les Mêmes (Clip Officiel)", ["Stromae"], 215, .officialVideo),
             track("tous les memes", ["Stromae"], 213), true, #line),
            ("accents in the catalog", result("Beyonce - Halo", ["Beyonce"], 262, .officialVideo), track("Halo", ["Beyoncé"], 261), true, #line),
            ("self-titled song", result("Stromae - Stromae", ["Stromae"], 200, .officialVideo), track("Stromae", ["Stromae"], 200), true, #line),
            // Live recordings marked only in brackets.
            ("tour", result("Hikaru Utada 「First Love」(HIKARU UTADA SCIENCE FICTION TOUR 2024)", ["Hikaru Utada"], 258, .officialVideo),
             track("First Love", ["Hikaru Utada"], 258), false, #line),
            ("unplugged", result("Labrinth - Jealous (MTV Unplugged)", ["Labrinth"], 286, .officialVideo), jealous, false, #line),
            ("concert", result("Labrinth - Jealous (Concert at O2 Arena)", ["Labrinth"], 286, .officialVideo), jealous, false, #line),
            ("session", result("Labrinth - Jealous | Vevo Session", ["Labrinth"], 286, .officialVideo), jealous, false, #line),
            ("first take", result("Labrinth - Jealous / THE FIRST TAKE", ["THE FIRST TAKE"], 286, .upload), jealous, false, #line),
            ("catalog title with tour", result("Tour de France", ["Kraftwerk"], 200, .artTrack), track("Tour de France", ["Kraftwerk"], 200), true, #line),
            // Tribute and karaoke acts: the artist only in the title.
            ("made famous", result("Jealous (Made Famous by Labrinth)", ["Hit Masters"], 286, .artTrack), jealous, false, #line),
            ("in the style of", result("Jealous (In the Style of Labrinth)", ["Ameritz"], 286, .artTrack), jealous, false, #line),
            ("originally performed", result("Jealous (Originally Performed by Labrinth)", ["Party Hits"], 286, .artTrack), jealous, false, #line),
            ("tribute", result("Jealous (Labrinth Tribute)", ["Pop Hits"], 286, .upload), jealous, false, #line),
            ("art track, artist in the title only", result("Labrinth - Jealous", ["Piano Dreamers"], 286, .artTrack), jealous, false, #line),
            // Edition suffixes after " - ".
            ("radio edit suffix", result("Jealous - Radio Edit", ["Labrinth"], 286, .artTrack), jealous, true, #line),
            ("remastered suffix", result("Help! - Remastered 2009", ["The Beatles"], 140, .artTrack), track("Help!", ["The Beatles"], 137), true, #line),
        ]
        for (name, result, track, accepted, line) in cases {
            let score = YouTubeMatching.score(result, for: track)
            XCTAssertEqual(score != nil, accepted, "\(name): score \(score.map { "\($0)" } ?? "nil")", line: line)
        }
    }

    func testScoresPreferArtTracksAndCloseLengths() throws {
        func score(_ r: YouTubeSearch.Result) throws -> Double { try XCTUnwrap(YouTubeMatching.score(r, for: jealous)) }
        let art = try score(result("Jealous", ["Labrinth"], 288, .artTrack))
        let video = try score(result("Labrinth - Jealous (Official Video)", ["Labrinth"], 287, .officialVideo))
        let longVideo = try score(result("Labrinth - Jealous (Official Video)", ["Labrinth"], 320, .officialVideo))
        let upload = try score(result("Labrinth - Jealous", ["Some Uploader"], 286, .upload))
        XCTAssertGreaterThan(art, video)
        XCTAssertGreaterThan(video, longVideo)
        XCTAssertGreaterThan(longVideo, upload)
        XCTAssertLessThanOrEqual(art, 100)
    }

    func testBestOfRecordedSearches() throws {
        let music = try XCTUnwrap(YouTubeSearch.parseMusic(try YouTubeFixture.data("music-search.json")))
        let best = try XCTUnwrap(YouTubeMatching.best(music.results, for: jealous))
        XCTAssertEqual(best.videoId, "0m3oEecqkLU")
        XCTAssertEqual(best.kind, .artTrack)
        XCTAssertEqual(best.channel, "Labrinth")

        let web = try XCTUnwrap(YouTubeSearch.parseWeb(try YouTubeFixture.data("web-search.json")))
        XCTAssertEqual(YouTubeMatching.best(web.results, for: jealous)?.videoId, "50VWOBi0VFs")

        // The ISRC search of Around the World: popular uploads first, the art track 6th.
        let isrc = try XCTUnwrap(YouTubeSearch.parseMusic(try YouTubeFixture.data("music-search-isrc.json")))
        let around = try XCTUnwrap(YouTubeMatching.best(isrc.results, for: track("Around the World", ["Daft Punk"], 429)))
        XCTAssertEqual(around.videoId, "Jb6gcoR266U")
        XCTAssertEqual(around.kind, .artTrack)
        XCTAssertEqual(around.duration, 430)
        XCTAssertNil(YouTubeMatching.best(isrc.results, for: jealous))
    }

    func testEarlierResultWinsTies() {
        let a = YouTubeSearch.Result(videoId: "a", title: "Jealous", artists: ["Labrinth"], album: nil, channel: "Labrinth", duration: 286, kind: .artTrack)
        let b = YouTubeSearch.Result(videoId: "b", title: "Jealous", artists: ["Labrinth"], album: nil, channel: "Labrinth", duration: 286, kind: .artTrack)
        XCTAssertEqual(YouTubeMatching.best([a, b], for: jealous)?.videoId, "a")
    }

    func testRankedBestFirstThenByPosition() {
        func r(_ id: String, _ duration: TimeInterval, _ kind: YouTubeMatch.Kind) -> YouTubeSearch.Result {
            YouTubeSearch.Result(videoId: id, title: "Jealous", artists: ["Labrinth"], album: nil, channel: "Labrinth", duration: duration, kind: kind)
        }
        let ranked = YouTubeMatching.ranked([r("upload", 286, .upload), r("far", 293, .artTrack), r("lyrics", 999, .artTrack),
                                             r("close", 286, .artTrack), r("close2", 286, .artTrack)], for: jealous)
        XCTAssertEqual(ranked.map(\.videoId), ["close", "close2", "far", "upload"])
        XCTAssertEqual(YouTubeMatching.best([r("upload", 286, .upload), r("close", 286, .artTrack)], for: jealous)?.videoId, "close")
    }

    func testCleanedTitles() {
        XCTAssertEqual(YouTubeMatching.cleaned("Labrinth - Jealous (Official Video) [HD]").trimmingCharacters(in: .whitespaces), "Labrinth - Jealous")
        XCTAssertEqual(YouTubeMatching.cleaned("Get Lucky ft. Pharrell - Daft Punk"), "Get Lucky - Daft Punk")
        XCTAssertEqual(YouTubeMatching.cleaned("Song feat. Someone"), "Song")
        XCTAssertEqual(YouTubeMatching.cleaned("Help! - Remastered 2009"), "Help!")
        XCTAssertEqual(YouTubeMatching.cleaned("Song – 2011 Remaster"), "Song")
        XCTAssertEqual(YouTubeMatching.cleaned("Jealous - Radio Edit"), "Jealous")
        XCTAssertEqual(YouTubeMatching.cleaned("Song feat. X - Single Version"), "Song")
        XCTAssertEqual(YouTubeMatching.cleaned("Labrinth - Jealous"), "Labrinth - Jealous")
        XCTAssertEqual(YouTubeMatching.cleaned("Labrinth - Edit Me"), "Labrinth - Edit Me")
    }
}

final class YouTubePlayerTests: XCTestCase {
    func testPlayableResponses() throws {
        for file in ["player-ios-producer.json", "player-visionos.json"] {
            guard case let .playable(hls, duration) = YouTubePlayer.parse(try YouTubeFixture.data(file)) else {
                return XCTFail("\(file) is playable")
            }
            XCTAssertEqual(hls.host, "manifest.googlevideo.com", file)
            XCTAssertTrue(hls.path.contains("hls_variant"), file)
            XCTAssertEqual(duration, 288, file)
        }
    }

    func testRefusals() throws {
        XCTAssertEqual(YouTubePlayer.parse(try YouTubeFixture.data("player-login-required.json")),
                       .botCheck("Sign in to confirm you’re not a bot"))
        XCTAssertEqual(YouTubePlayer.parse(try YouTubeFixture.data("player-unavailable.json")), .unavailable("This video is unavailable"))
        func parse(_ json: String) -> YouTubePlayer.Outcome { YouTubePlayer.parse(Data(json.utf8)) }
        XCTAssertEqual(parse(#"{"playabilityStatus":{"status":"AGE_VERIFICATION_REQUIRED","reason":"Age-restricted"}}"#),
                       .signInRequired("Age-restricted"))
        XCTAssertEqual(parse(#"{"playabilityStatus":{"status":"LOGIN_REQUIRED","reason":"This video may be inappropriate for some users."}}"#),
                       .signInRequired("This video may be inappropriate for some users."))
        XCTAssertEqual(parse(#"{"playabilityStatus":{"status":"UNPLAYABLE","errorScreen":{"playerErrorMessageRenderer":{"subreason":{"runs":[{"text":"Your IP is blocked"}]}}}}}"#),
                       .botCheck("Your IP is blocked"))
        XCTAssertEqual(parse(#"{"playabilityStatus":{"status":"UNPLAYABLE"}}"#), .unavailable("UNPLAYABLE"))
        XCTAssertEqual(parse(#"{"playabilityStatus":{"status":"OK"},"streamingData":{"adaptiveFormats":[]}}"#), .noHLS)
        XCTAssertEqual(parse("not json"), .unreadable)
    }

    func testStreamingDataWinsOverTheStatus() {
        let json = #"{"playabilityStatus":{"status":"LIVE_STREAM_OFFLINE"},"streamingData":{"hlsManifestUrl":"https://example.com/m.m3u8"}}"#
        XCTAssertEqual(YouTubePlayer.parse(Data(json.utf8)), .playable(hls: URL(string: "https://example.com/m.m3u8")!, duration: nil))
    }
}

final class YouTubeHLSTests: XCTestCase {
    private let master = URL(string: "https://example.com/hls/master.m3u8")!

    func testRecordedMasterGivesTheAACRendition() throws {
        let manifest = try YouTubeFixture.text("hls-master.m3u8")
        let rendition = try XCTUnwrap(YouTubeHLS.audioRendition(in: manifest, masterURL: master))
        XCTAssertEqual(rendition.groupId, "234")
        XCTAssertTrue(rendition.url.path.contains("/itag/234/"))
        XCTAssertEqual(rendition.url.host, "manifest.googlevideo.com")
        XCTAssertEqual(rendition.codecLabel, "AAC 128 kbit/s")
    }

    func testWithout234TheBestVariantsGroup() throws {
        let manifest = """
        #EXTM3U
        #EXT-X-MEDIA:URI="low.m3u8",TYPE=AUDIO,GROUP-ID="lo",NAME="Default",DEFAULT=YES
        #EXT-X-MEDIA:URI="dub.m3u8",TYPE=AUDIO,GROUP-ID="hi",NAME="Dubbed",LANGUAGE="fr",DEFAULT=YES
        #EXT-X-MEDIA:URI="audio/hi.m3u8",TYPE=AUDIO,GROUP-ID="hi",NAME="English original",LANGUAGE="en"
        #EXT-X-STREAM-INF:BANDWIDTH=100000,AVERAGE-BANDWIDTH=900000,CODECS="avc1.4d400c,mp4a.40.5",AUDIO="lo"
        v1.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=500000,CODECS="avc1.4d401f,mp4a.40.2",AUDIO="hi"
        v2.m3u8
        """
        let rendition = try XCTUnwrap(YouTubeHLS.audioRendition(in: manifest, masterURL: master))
        XCTAssertEqual(rendition.groupId, "hi", "BANDWIDTH, not AVERAGE-BANDWIDTH")
        XCTAssertEqual(rendition.url.absoluteString, "https://example.com/hls/audio/hi.m3u8", "original language, relative URI resolved")
        XCTAssertEqual(rendition.codecLabel, "AAC")
    }

    func testDefaultRenditionThenFirst() throws {
        let manifest = """
        #EXTM3U
        #EXT-X-MEDIA:URI="/a.m3u8",TYPE=AUDIO,GROUP-ID="g",NAME="A"
        #EXT-X-MEDIA:URI="/b.m3u8",TYPE=AUDIO,GROUP-ID="g",NAME="B",DEFAULT=YES
        #EXT-X-MEDIA:URI="subs.m3u8",TYPE=SUBTITLES,GROUP-ID="s",NAME="S"
        #EXT-X-STREAM-INF:BANDWIDTH=1,CODECS="mp4a.40.5",AUDIO="g"
        v.m3u8
        """
        XCTAssertEqual(YouTubeHLS.audioRendition(in: manifest, masterURL: master)?.url.absoluteString, "https://example.com/b.m3u8")
        XCTAssertEqual(YouTubeHLS.audioRendition(in: manifest, masterURL: master)?.codecLabel, "HE-AAC")
        let noDefault = manifest.replacingOccurrences(of: ",DEFAULT=YES", with: "")
        XCTAssertEqual(YouTubeHLS.audioRendition(in: noDefault, masterURL: master)?.url.absoluteString, "https://example.com/a.m3u8")
    }

    func testPrefers234OverTheBestVariant() throws {
        let manifest = """
        #EXTM3U
        #EXT-X-MEDIA:URI="233.m3u8",TYPE=AUDIO,GROUP-ID="233",DEFAULT=YES
        #EXT-X-MEDIA:URI="234.m3u8",TYPE=AUDIO,GROUP-ID="234",DEFAULT=YES
        #EXT-X-STREAM-INF:BANDWIDTH=900000,CODECS="avc1,mp4a.40.5",AUDIO="233"
        v.m3u8
        """
        let rendition = try XCTUnwrap(YouTubeHLS.audioRendition(in: manifest, masterURL: master))
        XCTAssertEqual(rendition.groupId, "234")
        XCTAssertEqual(rendition.codecLabel, "AAC 128 kbit/s")
    }

    func testMasterWithoutAudioRenditions() {
        let manifest = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1,CODECS=\"avc1.4d401f,mp4a.40.2\"\nv.m3u8\n"
        XCTAssertNil(YouTubeHLS.audioRendition(in: manifest, masterURL: master))
        XCTAssertEqual(YouTubeHLS.masterCodecLabel(manifest), "AAC")
    }

    func testCodecLabels() {
        XCTAssertEqual(YouTubeHLS.codecLabel(group: "234", codecs: nil), "AAC 128 kbit/s")
        XCTAssertEqual(YouTubeHLS.codecLabel(group: "233", codecs: nil), "HE-AAC 48 kbit/s")
        XCTAssertEqual(YouTubeHLS.codecLabel(group: "x", codecs: "avc1,mp4a.40.5"), "HE-AAC")
        XCTAssertEqual(YouTubeHLS.codecLabel(group: "x", codecs: "opus"), "Opus")
        XCTAssertEqual(YouTubeHLS.codecLabel(group: nil, codecs: nil), "AAC")
    }

    func testAttributes() {
        let line = #"#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=9,BANDWIDTH=5,CODECS="a,b",AUDIO="234""#
        XCTAssertEqual(YouTubeHLS.attribute("BANDWIDTH", in: line), "5")
        XCTAssertEqual(YouTubeHLS.attribute("CODECS", in: line), "a,b")
        XCTAssertEqual(YouTubeHLS.attribute("AUDIO", in: line), "234")
        XCTAssertNil(YouTubeHLS.attribute("RESOLUTION", in: line))
    }

    func testExpiry() throws {
        let fetched = Date(timeIntervalSince1970: 1_000)
        let rendition = try XCTUnwrap(YouTubeHLS.audioRendition(in: try YouTubeFixture.text("hls-master.m3u8"), masterURL: master))
        XCTAssertEqual(YouTubeHLS.expiry(of: rendition.url, fetchedAt: fetched), Date(timeIntervalSince1970: 1_797_603_645))
        let query = URL(string: "https://rr1.googlevideo.com/videoplayback?expire=1700000000&ei=x")!
        XCTAssertEqual(YouTubeHLS.expiry(of: query, fetchedAt: fetched), Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(YouTubeHLS.expiry(of: master, fetchedAt: fetched), fetched.addingTimeInterval(5 * 3600))
    }
}

final class YouTubeSourceTests: XCTestCase {
    func testStreamResolvesTheArtTrack() async throws {
        let transport = InnerTubeTransport()
        let source = YouTubeSource(transport: transport)
        let stream = try await XCTUnwrapAsync(await source.stream(for: jealous))
        XCTAssertEqual(stream.videoId, "0m3oEecqkLU")
        XCTAssertEqual(stream.kind, .artTrack)
        XCTAssertEqual(stream.title, "Jealous")
        XCTAssertEqual(stream.channel, "Labrinth")
        XCTAssertEqual(stream.duration, 288)
        XCTAssertEqual(stream.codecLabel, "AAC 128 kbit/s")
        XCTAssertEqual(stream.loudness, -11.010)
        XCTAssertTrue(stream.url.path.contains("/itag/234/"))
        XCTAssertEqual(stream.headers, ["User-Agent": YouTubeClient.iOSProducer.userAgent])
        XCTAssertEqual(stream.expires, Date(timeIntervalSince1970: TimeInterval(transport.expire)))
        // ISRC (misses), then "artist title"; IOS_PRODUCER answers; the master is read with its user agent.
        XCTAssertEqual(transport.calls.map(\.kind), ["music", "music", "IOS_PRODUCER", "get"])
        XCTAssertEqual(transport.calls[0].query, "GBHMU1400291")
        XCTAssertEqual(transport.calls[1].query, "Labrinth Jealous")
        XCTAssertEqual(transport.calls[3].headers["User-Agent"], YouTubeClient.iOSProducer.userAgent)
    }

    func testRequestsCarryTheClients() async throws {
        let transport = InnerTubeTransport()
        _ = await YouTubeSource(transport: transport).stream(for: jealous)
        let music = try XCTUnwrap(transport.calls.first)
        XCTAssertEqual(music.url.absoluteString,
                       "https://music.youtube.com/youtubei/v1/search?key=AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8&prettyPrint=false")
        XCTAssertEqual(music.body?["params"] as? String, YouTubeClient.songsFilter)
        XCTAssertEqual(music.headers["Origin"], "https://music.youtube.com")
        XCTAssertEqual(((music.body?["context"] as? [String: Any])?["client"] as? [String: Any])?["clientName"] as? String, "WEB_REMIX")
        let player = try XCTUnwrap(transport.calls.first { $0.kind == "IOS_PRODUCER" })
        XCTAssertEqual(player.url.absoluteString,
                       "https://www.youtube.com/youtubei/v1/player?key=AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8&prettyPrint=false")
        XCTAssertEqual(player.headers["X-YouTube-Client-Name"], "92")
        XCTAssertEqual(player.headers["X-YouTube-Client-Version"], "0.147.945")
        XCTAssertEqual(player.body?["videoId"] as? String, "0m3oEecqkLU")
        XCTAssertEqual(player.body?["racyCheckOk"] as? Bool, true)
        let playback = (player.body?["playbackContext"] as? [String: Any])?["contentPlaybackContext"] as? [String: Any]
        XCTAssertEqual(playback?["html5Preference"] as? String, "HTML5_PREF_WANTS")
        let client = (player.body?["context"] as? [String: Any])?["client"] as? [String: Any]
        XCTAssertEqual(client?["osVersion"] as? String, "18.3.2.22D82")
        XCTAssertNotNil(client?["visitorData"], "the search's visitor data, as GlassTube sends it")
    }

    func testFallsBackToVisionOSWithTheSearchVisitorData() async throws {
        let transport = InnerTubeTransport { call in
            call.kind == "IOS_PRODUCER" ? ("player-unavailable.json", 200) : InnerTubeTransport.labrinth(call)
        }
        let source = YouTubeSource(transport: transport)
        let stream = try await XCTUnwrapAsync(await source.stream(for: jealous))
        XCTAssertEqual(stream.headers["User-Agent"], YouTubeClient.visionOS.userAgent)
        XCTAssertEqual(transport.calls.map(\.kind), ["music", "music", "IOS_PRODUCER", "VISIONOS", "get"])
        let visitor = try XCTUnwrap(YouTubeSearch.parseMusic(try YouTubeFixture.data("music-search.json"))?.visitorData)
        let vision = try XCTUnwrap(transport.calls.first { $0.kind == "VISIONOS" })
        XCTAssertEqual(vision.headers["X-Goog-Visitor-Id"], visitor)
        XCTAssertEqual(((vision.body?["context"] as? [String: Any])?["client"] as? [String: Any])?["visitorData"] as? String, visitor)
        XCTAssertEqual(vision.headers["X-YouTube-Client-Name"], "101")
    }

    func testNoStreamWhenEveryClientRefuses() async {
        let transport = InnerTubeTransport { call in
            call.url.path.hasSuffix("/player") ? ("player-login-required.json", 200) : InnerTubeTransport.labrinth(call)
        }
        let source = YouTubeSource(transport: transport)
        let stream = await source.stream(for: jealous)
        XCTAssertNil(stream)
        XCTAssertEqual(transport.count("get"), 0)
        let none = await source.knowsNoVideo(of: jealous)
        XCTAssertFalse(none, "a bot check: maybe not next time")
    }

    /// "No video" only when every match is unavailable; a player that fails (HTTP 500,
    /// the network) is not: a download says YouTube does not answer.
    func testKnowsNoVideoOnlyWhenEveryMatchIsRefused() async {
        let unavailable = YouTubeSource(transport: InnerTubeTransport { call in
            call.url.path.hasSuffix("/player") ? ("player-unavailable.json", 200) : InnerTubeTransport.labrinth(call)
        })
        let before = await unavailable.knowsNoVideo(of: jealous)
        XCTAssertFalse(before, "not searched yet")
        let none = await unavailable.stream(for: jealous)
        XCTAssertNil(none)
        let knows = await unavailable.knowsNoVideo(of: jealous)
        XCTAssertTrue(knows)

        let failing = YouTubeSource(transport: InnerTubeTransport { call in
            call.url.path.hasSuffix("/player") ? ("player-unavailable.json", 500) : InnerTubeTransport.labrinth(call)
        })
        let failed = await failing.stream(for: jealous)
        XCTAssertNil(failed)
        let unknown = await failing.knowsNoVideo(of: jealous)
        XCTAssertFalse(unknown)
    }

    func testAnUnreadableMasterTriesTheNextClient() async throws {
        var masters = 0
        let transport = InnerTubeTransport { call in
            guard call.kind == "get" else { return InnerTubeTransport.labrinth(call) }
            masters += 1
            return masters == 1 ? ("hls-master.m3u8", 403) : ("hls-master.m3u8", 200)
        }
        let stream = try await XCTUnwrapAsync(await YouTubeSource(transport: transport).stream(for: jealous))
        XCTAssertEqual(stream.headers["User-Agent"], YouTubeClient.visionOS.userAgent)
    }

    func testMasterWithoutAudioRenditionIsPlayedAsIs() async throws {
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1,CODECS=\"avc1.4d401f,mp4a.40.2\"\nv.m3u8\n"
        let transport = InnerTubeTransport { call in call.kind == "get" ? (master, 200) : InnerTubeTransport.labrinth(call) }
        let stream = try await XCTUnwrapAsync(await YouTubeSource(transport: transport).stream(for: jealous))
        XCTAssertEqual(stream.url.host, "manifest.googlevideo.com")
        XCTAssertTrue(stream.url.path.contains("hls_variant"))
        XCTAssertEqual(stream.codecLabel, "AAC")
    }

    func testWebSearchWhenYouTubeMusicHasNothing() async throws {
        let transport = InnerTubeTransport { call in
            call.kind == "music" ? ("music-search-isrc.json", 200) : InnerTubeTransport.labrinth(call)
        }
        let source = YouTubeSource(transport: transport)
        let match = try await XCTUnwrapAsync(await source.match(for: jealous))
        XCTAssertEqual(match.videoId, "50VWOBi0VFs")
        XCTAssertEqual(match.kind, .officialVideo)
        XCTAssertEqual(transport.calls.map(\.kind), ["music", "music", "web"])
    }

    func testWithoutISRCTheTextSearchComesFirst() async {
        let transport = InnerTubeTransport()
        _ = await YouTubeSource(transport: transport).match(for: track("Jealous", ["Labrinth"], 286))
        XCTAssertEqual(transport.calls.map(\.query), ["Labrinth Jealous"])
    }

    func testConcurrentCallsShareOneLookupThenTheCache() async throws {
        let transport = InnerTubeTransport()
        transport.delay = 0.05
        let source = YouTubeSource(transport: transport)
        async let a = source.stream(for: jealous)
        async let b = source.stream(for: jealous)
        async let c = source.match(for: jealous)
        let (sa, sb, mc) = await (a, b, c)
        XCTAssertNotNil(sa)
        XCTAssertEqual(sa, sb)
        XCTAssertEqual(mc?.videoId, sa?.videoId)
        XCTAssertEqual(transport.count("music"), 2)
        XCTAssertEqual(transport.count("IOS_PRODUCER"), 1)
        XCTAssertEqual(transport.count("get"), 1)

        let again = await source.stream(for: jealous)
        XCTAssertEqual(again, sa)
        XCTAssertEqual(transport.calls.count, 4, "cached: no request")

        let fresh = await source.refreshedStream(for: jealous)
        XCTAssertEqual(fresh?.videoId, sa?.videoId)
        XCTAssertEqual(transport.count("music"), 2, "the match stays cached")
        XCTAssertEqual(transport.count("IOS_PRODUCER"), 2)
        XCTAssertEqual(transport.count("get"), 2)
    }

    func testAnotherTrackOfTheSameVideoUsesTheCachedStream() async {
        let transport = InnerTubeTransport()
        let source = YouTubeSource(transport: transport)
        _ = await source.stream(for: jealous)
        let other = await source.stream(for: track("Jealous", ["Labrinth"], 286, id: "t2"))
        XCTAssertEqual(other?.videoId, "0m3oEecqkLU")
        XCTAssertEqual(transport.count("IOS_PRODUCER"), 1)
    }

    func testAStreamCloseToExpiryIsFetchedAgain() async {
        let transport = InnerTubeTransport { call in
            guard call.kind == "get" else { return InnerTubeTransport.labrinth(call) }
            // Expires in 5 min: inside the 10 min margin.
            let soon = Int(Date().timeIntervalSince1970) + 300
            let text = (try? YouTubeFixture.text("hls-master.m3u8")) ?? ""
            return (text.replacingOccurrences(of: #"/expire/\d+/"#, with: "/expire/\(soon)/", options: .regularExpression), 200)
        }
        let source = YouTubeSource(transport: transport)
        _ = await source.stream(for: jealous)
        _ = await source.stream(for: jealous)
        XCTAssertEqual(transport.count("IOS_PRODUCER"), 2)
    }

    func testARefusedVideoGivesWayToTheNextMatch() async throws {
        // YouTube Music has nothing; the WEB search two acceptable videos, the best one blocked.
        func video(_ id: String, _ channel: String) -> String {
            #"{"videoRenderer": {"videoId": "\#(id)", "title": {"runs": [{"text": "Labrinth - Jealous"}]}, "#
                + #""ownerText": {"runs": [{"text": "\#(channel)"}]}, "lengthText": {"simpleText": "4:46"}}}"#
        }
        let web = #"{"contents": [\#(video("deadArtTrk1", "Labrinth - Topic")), \#(video("fineVideo01", "LabrinthVEVO"))]}"#
        let transport = InnerTubeTransport { call in
            switch call.kind {
            case "music": return ("music-search-isrc.json", 200)
            case "web": return (web, 200)
            default: return call.body?["videoId"] as? String == "deadArtTrk1" ? ("player-unavailable.json", 200) : InnerTubeTransport.labrinth(call)
            }
        }
        let source = YouTubeSource(transport: transport)
        let before = await source.match(for: jealous)
        XCTAssertEqual(before?.videoId, "deadArtTrk1")
        let stream = try await XCTUnwrapAsync(await source.stream(for: jealous))
        XCTAssertEqual(stream.videoId, "fineVideo01")
        XCTAssertEqual(stream.kind, .officialVideo)
        XCTAssertEqual(transport.calls.map(\.kind), ["music", "music", "web", "IOS_PRODUCER", "VISIONOS", "IOS_PRODUCER", "get"])
        let match = await source.match(for: jealous)
        XCTAssertEqual(match?.videoId, "fineVideo01", "the refused video is passed over")
        _ = await source.refreshedStream(for: jealous)
        XCTAssertEqual(transport.calls.filter { $0.body?["videoId"] as? String == "deadArtTrk1" }.count, 2, "not asked again")
    }

    func testABotCheckedVideoGivesWayToTheNextMatchForNow() async throws {
        // YouTube asks some videos only to confirm « not a bot »: the next match plays.
        func video(_ id: String, _ channel: String) -> String {
            #"{"videoRenderer": {"videoId": "\#(id)", "title": {"runs": [{"text": "Labrinth - Jealous"}]}, "#
                + #""ownerText": {"runs": [{"text": "\#(channel)"}]}, "lengthText": {"simpleText": "4:46"}}}"#
        }
        let web = #"{"contents": [\#(video("botChecked1", "Labrinth - Topic")), \#(video("fineVideo01", "LabrinthVEVO"))]}"#
        let transport = InnerTubeTransport { call in
            switch call.kind {
            case "music": return ("music-search-isrc.json", 200)
            case "web": return (web, 200)
            default: return call.body?["videoId"] as? String == "botChecked1" ? ("player-login-required.json", 200) : InnerTubeTransport.labrinth(call)
            }
        }
        let source = YouTubeSource(transport: transport)
        let stream = try await XCTUnwrapAsync(await source.stream(for: jealous))
        XCTAssertEqual(stream.videoId, "fineVideo01")
        let match = await source.match(for: jealous)
        XCTAssertEqual(match?.videoId, "botChecked1", "not passed over for good: it may play another time")
    }

    func testABotCheckOfEveryVideoStopsAfterTwoMatchesForAWhile() async {
        // The whole IP is asked to confirm « not a bot »: two matches are enough to tell.
        func video(_ id: String, _ channel: String) -> String {
            #"{"videoRenderer": {"videoId": "\#(id)", "title": {"runs": [{"text": "Labrinth - Jealous"}]}, "#
                + #""ownerText": {"runs": [{"text": "\#(channel)"}]}, "lengthText": {"simpleText": "4:46"}}}"#
        }
        let web = #"{"contents": [\#(video("botChecked1", "Labrinth - Topic")), \#(video("botChecked2", "LabrinthVEVO")), "#
            + #"\#(video("botChecked3", "Labrinth"))]}"#
        let transport = InnerTubeTransport { call in
            switch call.kind {
            case "music": return ("music-search-isrc.json", 200)
            case "web": return (web, 200)
            default: return call.url.path.hasSuffix("/player") ? ("player-login-required.json", 200) : InnerTubeTransport.labrinth(call)
            }
        }
        let source = YouTubeSource(transport: transport)
        let stream = await source.stream(for: jealous)
        XCTAssertNil(stream)
        XCTAssertEqual(transport.calls.map(\.kind), ["music", "music", "web", "IOS_PRODUCER", "VISIONOS", "IOS_PRODUCER", "VISIONOS"],
                       "the third match is not asked")
        let again = await source.refreshedStream(for: jealous)
        XCTAssertNil(again)
        XCTAssertEqual(transport.calls.count, 7, "the player is not asked again for a while")
        let none = await source.knowsNoVideo(of: jealous)
        XCTAssertFalse(none, "maybe later: YouTube does not answer")
    }

    func testBotChecksApartStillTryTheNextMatch() async throws {
        // A bot-checked video, a refused one, a bot-checked one: not two in a row.
        func video(_ id: String, _ channel: String) -> String {
            #"{"videoRenderer": {"videoId": "\#(id)", "title": {"runs": [{"text": "Labrinth - Jealous"}]}, "#
                + #""ownerText": {"runs": [{"text": "\#(channel)"}]}, "lengthText": {"simpleText": "4:46"}}}"#
        }
        let web = #"{"contents": [\#(video("botChecked1", "Labrinth - Topic")), \#(video("deadVideo01", "LabrinthVEVO")), "#
            + #"\#(video("botChecked2", "Labrinth")), \#(video("fineVideo01", "Labrinth"))]}"#
        let transport = InnerTubeTransport { call in
            switch call.kind {
            case "music": return ("music-search-isrc.json", 200)
            case "web": return (web, 200)
            default:
                switch call.body?["videoId"] as? String {
                case "botChecked1", "botChecked2": return ("player-login-required.json", 200)
                case "deadVideo01": return ("player-unavailable.json", 200)
                default: return InnerTubeTransport.labrinth(call)
                }
            }
        }
        let source = YouTubeSource(transport: transport)
        let all = YouTubeMatching.ranked(try XCTUnwrap(YouTubeSearch.parseWeb(Data(web.utf8))).results, for: jealous)
        XCTAssertEqual(all.map(\.videoId), ["botChecked1", "deadVideo01", "botChecked2", "fineVideo01"])
        let stream = try await XCTUnwrapAsync(await source.stream(for: jealous))
        XCTAssertEqual(stream.videoId, "fineVideo01")
    }

    func testAFailedPlayerRequestKeepsTheMatch() async {
        var failing = true
        let transport = InnerTubeTransport { call in
            call.url.path.hasSuffix("/player") && failing ? ("player-ios-producer.json", 500) : InnerTubeTransport.labrinth(call)
        }
        let source = YouTubeSource(transport: transport)
        let first = await source.stream(for: jealous)
        XCTAssertNil(first)
        XCTAssertEqual(transport.calls.map(\.kind), ["music", "music", "IOS_PRODUCER", "VISIONOS"], "no other match tried")
        failing = false
        let second = await source.stream(for: jealous)
        XCTAssertEqual(second?.videoId, "0m3oEecqkLU", "tried again")
    }

    func testARefreshDuringALookupFetchesNewURLs() async {
        for _ in 0..<20 {
            let transport = InnerTubeTransport()
            transport.delay = 0.01
            let source = YouTubeSource(transport: transport)
            async let first = source.stream(for: jealous)
            try? await Task.sleep(nanoseconds: 20_000_000)
            async let refreshed = source.refreshedStream(for: jealous)
            _ = await (first, refreshed)
            XCTAssertEqual(transport.count("IOS_PRODUCER"), 2, "the refresh does not answer the lookup it waited for")
        }
    }

    // MARK: Sets

    private static let set = YouTubeSet(id: "0m3oEecqkLU", title: "Amelie Lens | Boiler Room", channel: "Boiler Room",
                                        duration: 3660, views: nil, artworkURL: nil).track

    func testSearchSetsSendsTheLongFilterOnce() async throws {
        let transport = InnerTubeTransport { $0.kind == "web" ? ("web-search-sets.json", 200) : nil }
        let sets = await YouTubeSource(transport: transport).searchSets("amelie lens boiler room")
        XCTAssertEqual(sets.count, 20)
        XCTAssertEqual(sets.first?.id, "q5Oz6Ja8iZs")
        XCTAssertEqual(transport.calls.map(\.kind), ["web"])
        let call = try XCTUnwrap(transport.calls.first)
        XCTAssertEqual(call.query, "amelie lens boiler room")
        XCTAssertEqual(call.body?["params"] as? String, YouTubeClient.longVideosFilter)
        XCTAssertEqual(call.body?["params"] as? String, "EgIYAg%3D%3D")
    }

    func testAFailedSetsSearchIsEmpty() async {
        let transport = InnerTubeTransport { _ in ("web-search-sets.json", 500) }
        let sets = await YouTubeSource(transport: transport).searchSets("amelie lens")
        XCTAssertEqual(sets, [])
    }

    func testASetPlaysItsOwnVideoWithoutASearch() async throws {
        let transport = InnerTubeTransport()
        let stream = try await XCTUnwrapAsync(await YouTubeSource(transport: transport).stream(for: Self.set))
        XCTAssertEqual(stream.videoId, "0m3oEecqkLU")
        XCTAssertEqual(transport.calls.map(\.kind), ["IOS_PRODUCER", "get"])
        XCTAssertEqual(transport.calls.first?.body?["videoId"] as? String, "0m3oEecqkLU")
    }

    func testARefusedSetIsNotSearchedFor() async {
        let transport = InnerTubeTransport { call in
            call.url.path.hasSuffix("/player") ? ("player-unavailable.json", 200) : InnerTubeTransport.labrinth(call)
        }
        let source = YouTubeSource(transport: transport)
        let first = await source.stream(for: Self.set)
        XCTAssertNil(first)
        let again = await source.refreshedStream(for: Self.set)
        XCTAssertNil(again)
        XCTAssertEqual(transport.calls.map(\.kind), ["IOS_PRODUCER", "VISIONOS"], "no search by its title, not asked again")
    }

    func testASetGetsFreshURLs() async {
        let transport = InnerTubeTransport()
        let source = YouTubeSource(transport: transport)
        _ = await source.stream(for: Self.set)
        let fresh = await source.refreshedStream(for: Self.set)
        XCTAssertEqual(fresh?.videoId, "0m3oEecqkLU")
        XCTAssertEqual(transport.count("IOS_PRODUCER"), 2, "a site's track, but YouTube's own: refreshed")
    }

    func testACachedStreamOutlivedByTheSetIsFetchedAgain() async {
        // The URLs expire in 2 h: enough for a 1 h set, not for a 3 h one.
        let transport = InnerTubeTransport { call in
            guard call.kind == "get" else { return InnerTubeTransport.labrinth(call) }
            let later = Int(Date().timeIntervalSince1970) + 2 * 3600
            let text = (try? YouTubeFixture.text("hls-master.m3u8")) ?? ""
            return (text.replacingOccurrences(of: #"/expire/\d+/"#, with: "/expire/\(later)/", options: .regularExpression), 200)
        }
        let source = YouTubeSource(transport: transport)
        _ = await source.stream(for: Self.set)
        _ = await source.stream(for: Self.set)
        XCTAssertEqual(transport.count("IOS_PRODUCER"), 1, "1 h set: the cached URLs last")
        let long = YouTubeSet(id: "0m3oEecqkLU", title: "Long", channel: "Cercle", duration: 3 * 3600, views: nil, artworkURL: nil).track
        _ = await source.stream(for: long)
        XCTAssertEqual(transport.count("IOS_PRODUCER"), 2, "3 h set: fresh URLs")
    }

    func testNoMatchIsCached() async {
        let transport = InnerTubeTransport()
        let source = YouTubeSource(transport: transport)
        let unknown = track("Nothing Like It", ["Nobody Known"], 200, isrc: "XX0000000000")
        let first = await source.stream(for: unknown)
        XCTAssertNil(first)
        XCTAssertEqual(transport.calls.map(\.kind), ["music", "music", "web"])
        let second = await source.match(for: unknown)
        XCTAssertNil(second)
        XCTAssertEqual(transport.calls.count, 3)
    }

    func testAFailedSearchIsNotCached() async {
        let transport = InnerTubeTransport { call in call.url.path.hasSuffix("/search") ? ("music-search.json", 500) : nil }
        let source = YouTubeSource(transport: transport)
        let first = await source.match(for: jealous)
        XCTAssertNil(first)
        let second = await source.match(for: jealous)
        XCTAssertNil(second)
        XCTAssertEqual(transport.calls.count, 6, "searched again")
    }
}

/// `XCTUnwrap` of an async value.
private func XCTUnwrapAsync<T>(_ value: @autoclosure () async throws -> T?, _ message: String = "",
                               file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    let v = try await value()
    return try XCTUnwrap(v, message, file: file, line: line)
}

/// Live, against YouTube: skipped unless ECHO_LIVE_YOUTUBE=1
/// (`TEST_RUNNER_ECHO_LIVE_YOUTUBE=1 xcodebuild test …`).
final class YouTubeLiveTests: XCTestCase {
    func testResolvesRealTracks() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ECHO_LIVE_YOUTUBE"] == "1", "set ECHO_LIVE_YOUTUBE=1")
        let tracks = [
            track("Jealous", ["Labrinth"], 286, isrc: "GBHMU1400291", id: "live1"),
            track("Around the World", ["Daft Punk"], 429, isrc: "GBDUW0600009", id: "live2"),
            track("Alors on danse (Radio Edit)", ["Stromae"], 208, isrc: "FRUM70902424", id: "live3"),
        ]
        let transport = URLSessionTransport(timeout: 10)
        let source = YouTubeSource(transport: transport)
        for track in tracks {
            let start = Date()
            let stream = try await XCTUnwrapAsync(await source.stream(for: track), "\(track.artistLine) – \(track.title)")
            let elapsed = Date().timeIntervalSince(start)
            XCTAssertTrue(stream.url.path.hasSuffix(".m3u8"), stream.url.absoluteString)
            let (data, status) = try await transport.get(stream.url, headers: stream.headers)
            XCTAssertEqual(status, 200)
            XCTAssertTrue(String(decoding: data, as: UTF8.self).hasPrefix("#EXTM3U"))
            // What YouTubeAudioFiles downloads: packed audio, ADTS once the ID3 tag is stripped.
            let playlist = try HLSMediaPlaylist.parse(String(decoding: data, as: UTF8.self), url: stream.url)
            XCTAssertFalse(playlist.isFragmentedMP4)
            XCTAssertEqual(playlist.duration, track.duration, accuracy: 10)
            let (segment, segmentStatus) = try await transport.get(playlist.segments[0].url, headers: stream.headers)
            XCTAssertEqual(segmentStatus, 200)
            XCTAssertTrue(PackedAudio.isADTS(PackedAudio.strippingID3(segment)))
            XCTAssertNotNil(stream.loudness)
            print("ECHO-LIVE \(track.artistLine) – \(track.title): \(stream.videoId) \(stream.kind.rawValue) "
                  + "\(stream.duration.map { "\(Int($0)) s" } ?? "?") (catalog \(Int(track.duration)) s) \(stream.codecLabel) "
                  + "“\(stream.title)” by \(stream.channel), \(String(format: "%.2f", elapsed)) s, "
                  + "expires \(stream.expires), playlist HTTP \(status) \(data.count) B, \(playlist.segments.count) segments "
                  + "\(String(format: "%.1f", playlist.duration)) s, loudness \(stream.loudness.map { String($0) } ?? "?")")
        }
    }
}
