import XCTest
@testable import EchoKit

final class LibrarySearchTests: XCTestCase {
    private let daft = ArtistRef(id: "27", name: "Daft Punk")
    private let beyonce = ArtistRef(id: "145", name: "Beyoncé")

    private func track(_ id: String, _ title: String, _ artist: ArtistRef, album: String? = nil) -> Track {
        Track(id: id, title: title, artists: [artist], releaseTitle: album)
    }

    private func library() -> UserLibrary {
        var library = UserLibrary()
        library.toggleLike(track("1", "Around the World", daft, album: "Homework"))
        library.toggleLike(track("2", "Halo", beyonce))
        library.createPlaylist(named: "Soirée", tracks: [track("3", "One More Time", daft), track("1", "Around the World", daft)])
        library.recordPlay(track("4", "Crazy in Love", beyonce))
        library.toggleSave(Release(id: "300", title: "Discovery", artists: [daft]))
        library.toggleFollow(FollowedArtist(id: "27", name: "Daft Punk"))
        return library
    }

    func testEveryWordMustStartAWord() {
        let results = LibrarySearch.search("daft hom", in: library())
        XCTAssertEqual(results.tracks.map(\.id), ["1"])
        // "unk" does not start a word.
        XCTAssertTrue(LibrarySearch.search("unk", in: library()).tracks.isEmpty)
    }

    func testAccentsAndCaseAreIgnored() {
        XCTAssertEqual(LibrarySearch.search("BEYONCE", in: library()).tracks.map(\.id), ["2", "4"])
        XCTAssertEqual(LibrarySearch.search("soiree", in: library()).playlists.map(\.name), ["Soirée"])
    }

    func testTracksComeOnceLikedFirst() {
        let results = LibrarySearch.search("daft", in: library())
        XCTAssertEqual(results.tracks.map(\.id), ["1", "3"])
    }

    func testAlbumsAndArtists() {
        let results = LibrarySearch.search("daft", in: library())
        XCTAssertEqual(results.releases.map(\.id), ["300"])
        XCTAssertEqual(results.artists.map(\.id), ["27"])
        // An artist known only from tracks.
        XCTAssertEqual(LibrarySearch.search("beyo", in: library()).artists.map(\.name), ["Beyoncé"])
    }

    func testArtistsKnownFromTracksStopAtTheLimit() {
        var library = UserLibrary()
        let tracks = (1...10).map { track("\($0)", "Song \($0)", ArtistRef(id: "a\($0)", name: "Duo \($0)")) }
        library.createPlaylist(named: "Duos", tracks: tracks)
        XCTAssertEqual(LibrarySearch.search("duo", in: library, limit: 3).artists.map(\.id), ["a1", "a2", "a3"])
        XCTAssertEqual(LibrarySearch.search("duo", in: library).artists.count, 10)
    }

    func testEmptyQueryFindsNothing() {
        XCTAssertTrue(LibrarySearch.search("  ", in: library()).isEmpty)
        XCTAssertTrue(LibrarySearch.search("?!", in: library()).isEmpty)
    }

    func testFilter() {
        let names = ["Daft Punk", "Justice", "Beyoncé"]
        XCTAssertEqual(LibrarySearch.filter(names, query: "beyon") { [$0] }, ["Beyoncé"])
        XCTAssertEqual(LibrarySearch.filter(names, query: " ") { [$0] }, names)
    }

    func testSorting() {
        let items = [("b", "Zed"), ("a", "Zed"), ("c", "Abba")]
        let byTitle = LibrarySearch.sorted(items, by: .title, title: \.0, artist: \.1)
        XCTAssertEqual(byTitle.map(\.0), ["a", "b", "c"])
        let byArtist = LibrarySearch.sorted(items, by: .artist, title: \.0, artist: \.1)
        XCTAssertEqual(byArtist.map(\.0), ["c", "a", "b"])
        XCTAssertEqual(LibrarySearch.sorted(items, by: .recent, title: \.0, artist: \.1).map(\.0), ["b", "a", "c"])
    }
}

final class SearchHistoryTests: XCTestCase {
    func testNewestFirstEachOnce() {
        var history = SearchHistory()
        history.record("daft punk")
        history.record("Justice")
        history.record("  Daft Punk ")
        XCTAssertEqual(history.queries, ["Daft Punk", "Justice"])
    }

    func testBlankIsIgnored() {
        var history = SearchHistory()
        history.record("   ")
        history.record("…")
        XCTAssertTrue(history.queries.isEmpty)
    }

    func testKeepsTheLatest() {
        var history = SearchHistory()
        for i in 0..<20 { history.record("q\(i)") }
        XCTAssertEqual(history.queries.count, SearchHistory.limit)
        XCTAssertEqual(history.queries.first, "q19")
    }

    func testRemoveAndClear() {
        var history = SearchHistory(queries: ["a", "b"])
        history.remove("a")
        XCTAssertEqual(history.queries, ["b"])
        history.clear()
        XCTAssertTrue(history.queries.isEmpty)
    }
}
