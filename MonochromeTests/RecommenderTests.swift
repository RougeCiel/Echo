import XCTest
@testable import MonochromeKit

final class RecommenderTests: XCTestCase {
    private func track(_ id: String, artist: String) -> Track {
        Track(id: id, title: "T\(id)", artists: [ArtistRef(id: artist, name: "A\(artist)")])
    }

    func testSeedsWeighFollowsLikesAndPlays() {
        var lib = UserLibrary()
        for i in 0..<5 { lib.recordPlay(track("p\(i)", artist: "played")) }
        _ = lib.toggleLike(track("l1", artist: "liked"))
        _ = lib.toggleLike(track("l2", artist: "liked"))
        _ = lib.toggleFollow(FollowedArtist(id: "followed", name: "F"))
        // played 5, liked 6, followed 4.
        XCTAssertEqual(Recommender.seeds(lib).map(\.id), ["liked", "played", "followed"])
    }

    func testArtistsSharedBySeedsComeFirstAndKnownOnesAreLeftOut() {
        let a = ArtistSummary(id: "a", name: "A"), b = ArtistSummary(id: "b", name: "B")
        let c = ArtistSummary(id: "c", name: "C"), known = ArtistSummary(id: "k", name: "K")
        let result = Recommender.artists(related: [[known, a, b], [c, b]], known: ["k"])
        XCTAssertEqual(result.map(\.id), ["b", "c", "a"])
    }

    func testNoLibraryNoSeeds() {
        XCTAssertTrue(Recommender.seeds(UserLibrary()).isEmpty)
    }
}
