import XCTest
@testable import MonochromeKit

final class AudiomackTests: XCTestCase {
    /// RFC 5849 §1.2's example request and its signature.
    func testSignsLikeTheRFCExample() {
        let header = OAuth1.authorization(
            method: "GET", url: URL(string: "http://photos.example.net/photos")!,
            parameters: [("file", "vacation.jpg"), ("size", "original")],
            consumer: .init(key: "dpf43f3p2l4k3l03", secret: "kd94hf93k423kf44"),
            token: ("nnch734d00sl2jdk", "pfkkdhi9sl3r4s00"), nonce: "chapoH", timestamp: 137131202, includeVersion: false)
        XCTAssertTrue(header.contains("oauth_signature=\"MdpQcU8iPSUjWoN%2FUDMsK2sui9I%3D\""), header)
        XCTAssertTrue(header.hasPrefix("OAuth oauth_consumer_key=\"dpf43f3p2l4k3l03\""))
    }

    func testEncodesOnlyUnreservedCharactersAsIs() {
        XCTAssertEqual(OAuth1.encode("a b+c/é~_-."), "a%20b%2Bc%2F%C3%A9~_-.")
    }

    func testParsesSearchResultsLossily() {
        let json = """
        {"results":[
          {"id":"12345","title":"Petrunko","artist":"Badgrub","type":"song","duration":"214","url_slug":"petrunko",
           "image":"https://assets.audiomack.com/badgrub/petrunko-275-275.jpg","uploader":{"name":"Badgrub","url_slug":"badgrub"}},
          {"id":678,"title":"Some Album","artist":"X","type":"album","uploader":{"name":"X","url_slug":"x"}},
          {"id":"9","title":"Gone","artist":"Y","type":"song","status":"unplayable","uploader":{"name":"Y"}},
          {"id":"10","title":"No Length","artist":"Z","uploader":{"name":"Zed","url_slug":"zed"}}
        ],"count":4}
        """
        let songs = AudiomackSource.parseSongs(Data(json.utf8))
        XCTAssertEqual(songs.map(\.id), ["12345", "10"])
        XCTAssertEqual(songs[0].duration, 214)
        XCTAssertEqual(songs[0].pageURL?.absoluteString, "https://audiomack.com/badgrub/song/petrunko")
        XCTAssertEqual(songs[1].duration, 0)
        XCTAssertEqual(songs[0].track.id, "audiomack:12345")
        XCTAssertEqual(AudiomackSong.id(of: songs[0].track), "12345")
    }

    func testParsesTheStreamAnswer() {
        let quoted = Data(#""https:\/\/music.audiomack.com\/streaming\/a\/b.mp3?Expires=1&Signature=x""#.utf8)
        XCTAssertEqual(AudiomackSource.parseStream(quoted)?.host, "music.audiomack.com")
        XCTAssertEqual(AudiomackSource.parseStream(Data("https://a.b/c.mp3".utf8))?.absoluteString, "https://a.b/c.mp3")
        XCTAssertNil(AudiomackSource.parseStream(Data(#"{"errorcode":1005}"#.utf8)))
    }

    func testMatchesTheArtistsOwnUploadOnly() {
        let listed = Track(id: "dz1", title: "Petrunko", artists: [ArtistRef(id: "1", name: "Badgrub")], duration: 213)
        let songs = [
            AudiomackSong(id: "1", title: "Petrunko (Remix)", artist: "Someone", duration: 300, artworkURL: nil, pageURL: nil, uploader: "Someone"),
            AudiomackSong(id: "2", title: "Petrunko", artist: "DJ Other", duration: 213, artworkURL: nil, pageURL: nil, uploader: "DJ Other"),
            AudiomackSong(id: "3", title: "Petrunko", artist: "Badgrub", duration: 0, artworkURL: nil, pageURL: nil, uploader: "Badgrub"),
        ]
        XCTAssertEqual(AudiomackSource.best(songs, for: listed, artists: ["Badgrub"])?.id, "3")
        XCTAssertNil(AudiomackSource.best(Array(songs.prefix(2)), for: listed, artists: ["Badgrub"]))
    }
}
