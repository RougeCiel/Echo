import XCTest
@testable import EchoKit

private func video(_ id: String, _ duration: TimeInterval?, channel: String = "Boiler Room") -> YouTubeSearch.Result {
    YouTubeSearch.Result(videoId: id, title: "Set \(id)", artists: [channel], album: nil, channel: channel,
                         duration: duration, kind: .upload,
                         thumbnail: URL(string: "https://i.ytimg.com/vi/\(id)/hq720.jpg"), views: 1000)
}

final class YouTubeSetTests: XCTestCase {
    func testSetsLastTwentyMinutesToSixHours() {
        let results = [
            video("short", 19 * 60 + 59),
            video("twenty", 20 * 60),
            video("live", nil),
            video("twoHours", 2 * 3600),
            video("twenty", 20 * 60),
            video("sixHours", 6 * 3600),
            video("loop", 10 * 3600),
        ]
        let sets = YouTubeSet.sets(from: results)
        XCTAssertEqual(sets.map(\.id), ["twenty", "twoHours", "sixHours"], "in YouTube's order, each once, no live stream")
        XCTAssertEqual(sets[1], YouTubeSet(id: "twoHours", title: "Set twoHours", channel: "Boiler Room", duration: 7200,
                                           views: 1000, artworkURL: URL(string: "https://i.ytimg.com/vi/twoHours/hq720.jpg")))
    }

    func testRecordedSearchGivesSets() throws {
        let page = try XCTUnwrap(YouTubeSearch.parseWeb(try YouTubeFixture.data("web-search-sets.json")))
        let sets = YouTubeSet.sets(from: page.results)
        XCTAssertEqual(sets.count, 20)
        let boilerRoom = try XCTUnwrap(sets.first { $0.channel == "Boiler Room" })
        XCTAssertEqual(boilerRoom.id, "EIQlDpgAY5Y")
        XCTAssertEqual(boilerRoom.duration, 3580)
        XCTAssertEqual(boilerRoom.views, 12_284_136)
    }

    func testTrackRoundTrip() {
        let set = YouTubeSet(id: "EIQlDpgAY5Y", title: "Amelie Lens | Boiler Room", channel: "Boiler Room",
                             duration: 3580, views: 12, artworkURL: nil)
        let track = set.track
        XCTAssertEqual(track.id, "ytset:EIQlDpgAY5Y")
        XCTAssertEqual(YouTubeSet.videoId(of: track), "EIQlDpgAY5Y")
        XCTAssertEqual(track.primaryArtist, "Boiler Room")
        XCTAssertEqual(track.artists.first?.id, "", "a channel, not a catalog artist")
        XCTAssertEqual(track.duration, 3580)
        XCTAssertEqual(track.releaseTitle, "YouTube")
        XCTAssertNil(track.releaseId)
        XCTAssertEqual(track.artworkURL?.absoluteString, "https://i.ytimg.com/vi/EIQlDpgAY5Y/mqdefault.jpg",
                       "without a thumbnail, YouTube's 16:9 one (no black bands)")
        XCTAssertEqual(set.pageURL.absoluteString, "https://www.youtube.com/watch?v=EIQlDpgAY5Y")
        XCTAssertTrue(track.isFromSite)
        XCTAssertTrue(track.isDJSet)
        XCTAssertNil(YouTubeSource.videoId(of: track), "not a song kept from YouTube")
        XCTAssertNil(YouTubeSet.videoId(of: Track(id: "youtube:EIQlDpgAY5Y", title: "x", artists: [], duration: 0)))
    }

    func testWhatIsASet() {
        let hearthis = DJSet(id: "dj/mix", title: "Mix", artist: "DJ", duration: 3600, artworkURL: nil, pageURL: nil,
                             genre: nil, plays: 0).track
        let soundcloud = Track(id: SoundCloudTrack.idPrefix + "1", title: "Song", artists: [], duration: 200)
        let catalog = mixTrack("1")
        XCTAssertTrue(hearthis.isDJSet)
        XCTAssertFalse(soundcloud.isDJSet)
        XCTAssertTrue(soundcloud.isFromSite)
        XCTAssertFalse(catalog.isDJSet)
        XCTAssertFalse(catalog.isFromSite)
    }

    // MARK: Taste

    func testSetsStayOutOfTheMixesAndTheTaste() {
        var world = MixWorld()
        let set = YouTubeSet(id: "EIQlDpgAY5Y", title: "Amelie Lens | Boiler Room", channel: "Boiler Room",
                             duration: 3580, views: nil, artworkURL: nil).track
        let song = mixTrack("s1", artist: "amelie")
        world.play(set, times: 5, ago: 40 * 24 * 3600)
        world.play(song, times: 5, ago: 40 * 24 * 3600)
        world.library.toggleLike(set, at: world.now.addingTimeInterval(-40 * 24 * 3600))
        let (songs, _) = MixEngine.gather(world.context, pool: [])
        XCTAssertEqual(songs.map(\.track.id), ["s1"], "a set is no song of a mix")
        XCTAssertFalse(TasteEngine.rediscover(world.library, now: world.now).contains { $0.isDJSet })
        XCTAssertTrue(TasteEngine.rediscover(world.library, now: world.now).contains { $0.id == "s1" })
        let artists = TasteEngine.signs(world.library, world.settings, now: world.now).map(\.artist.name)
        XCTAssertFalse(artists.contains("Boiler Room"))
        XCTAssertTrue(artists.contains("Artist amelie"))
        let profile = TasteEngine.profile(world.library, world.settings, now: world.now)
        XCTAssertNil(profile.namedScores["Boiler Room"], "a channel weighs nothing in the styles")
    }
}
