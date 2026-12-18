import XCTest
@testable import EchoKit

final class PlaylistDraftTests: XCTestCase {
    private let artist = ArtistRef(id: "27", name: "Daft Punk")

    private func track(_ n: Int, title: String? = nil, cover: Int? = nil) -> Track {
        Track(id: "t\(n)", title: title ?? "Track \(n)", artists: [artist],
              artworkURL: cover.map { URL(string: "https://e.com/\($0).jpg")! }, duration: 100)
    }

    func testToggleAddsThenRemoves() {
        var draft = PlaylistDraft()
        XCTAssertTrue(draft.toggle(track(1)))
        XCTAssertTrue(draft.toggle(track(2)))
        XCTAssertTrue(draft.toggle(track(3)))
        XCTAssertEqual(draft.tracks.map(\.id), ["t1", "t2", "t3"])
        XCTAssertFalse(draft.toggle(track(2)))
        XCTAssertEqual(draft.tracks.map(\.id), ["t1", "t3"])
        XCTAssertTrue(draft.contains(track(3)))
        XCTAssertFalse(draft.contains(track(2)))
        draft.move(from: [1], to: 0)
        XCTAssertEqual(draft.tracks.map(\.id), ["t3", "t1"])
        draft.remove(at: 0)
        draft.remove(at: 5)
        XCTAssertEqual(draft.tracks.map(\.id), ["t1"])
        XCTAssertEqual(draft.duration, 100)
    }

    func testArtworkURLsDistinctFirstFour() {
        var draft = PlaylistDraft()
        for (n, cover) in [(1, 1), (2, 1), (3, 2), (4, 3), (5, 4), (6, 5)] { draft.toggle(track(n, cover: cover)) }
        draft.toggle(track(7))
        XCTAssertEqual(draft.artworkURLs.map(\.lastPathComponent), ["1.jpg", "2.jpg", "3.jpg", "4.jpg"])
        XCTAssertEqual(Playlist(name: "P", tracks: draft.tracks).artworkURLs, draft.artworkURLs)
    }

    func testHasContent() {
        var draft = PlaylistDraft()
        XCTAssertFalse(draft.hasContent)
        draft.name = "   "
        draft.notes = "\n"
        XCTAssertFalse(draft.hasContent)
        draft.notes = "Été"
        XCTAssertTrue(draft.hasContent)
        XCTAssertTrue(PlaylistDraft(tracks: [track(1)]).hasContent)
        XCTAssertTrue(PlaylistDraft(name: "Route").hasContent)
    }

    func testDisplayNameFallsBackToDefault() {
        XCTAssertEqual(PlaylistDraft(name: "  ").displayName(default: "Playlist 3"), "Playlist 3")
        XCTAssertEqual(PlaylistDraft(name: " Route ").displayName(default: "Playlist 3"), "Route")
    }

    func testSuggestionsMergeInterleavesDedupesAndExcludes() {
        let mine = [track(1, title: "One More Time"), track(2), track(3)]
        // The same song from the single: counted once.
        let theirs = [track(11, title: "One More Time (Radio Edit)"), track(12), track(13), track(14)]
        let merged = PlaylistSuggestions.merge([mine, theirs], excluding: ["t2"], limit: 4)
        XCTAssertEqual(merged.map(\.id), ["t1", "t12", "t3", "t13"])
        XCTAssertEqual(PlaylistSuggestions.merge([mine, theirs], limit: 100).count, 6)
        XCTAssertTrue(PlaylistSuggestions.merge([], limit: 5).isEmpty)
    }
}
