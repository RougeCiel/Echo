import XCTest
@testable import MonochromeKit

final class DiscographyTests: XCTestCase {
    private let artist = ArtistRef(id: "1", name: "Jul")

    private func release(_ id: String, _ title: String, _ kind: Release.Kind, _ date: String?) -> Release {
        Release(id: id, title: title, artists: [artist], kind: kind, releaseDate: date.flatMap(CatalogDate.parse))
    }

    private var releases: [Release] {
        [release("1", "Rien à prouver", .album, "2025-11-28"),
         release("2", "Ma préférée", .single, "2025-10-03"),
         release("3", "Émotions", .album, "2023-05-12"),
         release("4", "2 Fois Plus", .ep, "2023-01-20"),
         release("5", "Best Of", .compilation, nil),
         release("6", "Album gratuit", .album, "2023-05-12")]
    }

    func testNewestFirstGroupedByYearUndatedLast() {
        let s = Discography.sections(releases)
        XCTAssertEqual(s.map(\.title), ["2025", "2023", "Date inconnue"])
        XCTAssertEqual(s[0].releases.map(\.id), ["1", "2"])
        XCTAssertEqual(s[1].releases.map(\.id), ["6", "3", "4"], "same day: by title")
    }

    func testOldestFirstStillPutsUndatedLast() {
        let s = Discography.sections(releases, sort: .oldest)
        XCTAssertEqual(s.map(\.title), ["2023", "2025", "Date inconnue"])
        XCTAssertEqual(s[0].releases.first?.id, "4")
    }

    func testTitleOrderGroupsByFoldedInitial() {
        let s = Discography.sections(releases, sort: .title)
        XCTAssertEqual(s.map(\.title), ["#", "A", "B", "E", "M", "R"])
        XCTAssertEqual(s.first { $0.title == "E" }?.releases.map(\.title), ["Émotions"])
    }

    func testFiltersByKind() {
        XCTAssertEqual(Discography.sections(releases, filter: .singles).flatMap(\.releases).map(\.id), ["2", "4"])
        XCTAssertEqual(Discography.sections(releases, filter: .compilations).flatMap(\.releases).map(\.id), ["5"])
        XCTAssertEqual(Discography.availableFilters(releases), [.all, .albums, .singles, .compilations])
        XCTAssertEqual(Discography.availableFilters(Array(releases.prefix(1))), [.all])
    }
}
