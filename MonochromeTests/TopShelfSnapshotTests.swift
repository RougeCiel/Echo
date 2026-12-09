import XCTest
@testable import MonochromeKit

final class TopShelfSnapshotTests: XCTestCase {
    func testRecentAlbumsOnceEachThenLikedThenSaved() {
        var lib = UserLibrary()
        let a1 = Track(id: "1", title: "One", artists: [ArtistRef(id: "9", name: "A")], releaseId: "100", releaseTitle: "Album")
        let a2 = Track(id: "2", title: "Two", artists: [ArtistRef(id: "9", name: "A")], releaseId: "100", releaseTitle: "Album")
        let single = Track(id: "3", title: "Single", artists: [ArtistRef(id: "9", name: "A")], releaseId: "200")
        let noRelease = Track(id: "4", title: "Loose", artists: [ArtistRef(id: "9", name: "A")])
        for t in [a1, a2, single, noRelease] { lib.recordPlay(t) }
        _ = lib.toggleLike(a1)

        let shelf = TopShelfSnapshot.make(from: lib)
        XCTAssertEqual(shelf.sections.map(\.title), ["Écoutés récemment", "Titres aimés"])
        XCTAssertEqual(Set(shelf.sections[0].items.map(\.id)), ["100", "200"])
        XCTAssertEqual(shelf.sections[0].items.first { $0.id == "100" }?.link, URL(string: "echo://album/100"))
        XCTAssertEqual(shelf.sections[1].items.first?.link, URL(string: "echo://track/1"))
    }

    func testEmptyLibraryHasNoSections() {
        XCTAssertTrue(TopShelfSnapshot.make(from: UserLibrary()).sections.isEmpty)
    }
}
