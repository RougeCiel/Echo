import XCTest
@testable import MonochromeKit

final class HearthisTests: XCTestCase {
    private func hits() throws -> [HearthisSource.APITrack] {
        try HearthisSource.parse(Fixture.data("hearthis-search.json"))
    }

    func testParsesNumbersSentAsStrings() throws {
        let all = try hits()
        XCTAssertEqual(all.count, 8)
        XCTAssertEqual(all[1].duration, 3805)
        XCTAssertEqual(all[1].plays, 180)
        XCTAssertNotNil(all[1].stream_url)
    }

    func testEmptySearchIsNoResults() throws {
        XCTAssertTrue(try HearthisSource.parse(Data(#"{"success":false,"message":"No results found"}"#.utf8)).isEmpty)
    }

    func testNamesakesAndShortTracksAreNotTheArtistsSets() throws {
        // Every hit is by a "Justice …" namesake, or shorter than a set.
        XCTAssertTrue(HearthisSource.sets(try hits(), about: "Justice").isEmpty)
    }

    func testSetsOfTheArtistUploadedByThemOrOthers() throws {
        let json = #"""
        [{"id":"1","permalink":"a","title":"Justice_-_Live_at_Glastonbury_2024","duration":"4517","user":{"permalink":"razor","username":"RazoratorCZ"},"playback_count":"439"},
         {"id":"2","permalink":"b","title":"Woman Worldwide tour","duration":"5400","user":{"permalink":"justice","username":"Justice"},"playback_count":"900"},
         {"id":"3","permalink":"c","title":"Justice - D.A.N.C.E.","duration":"242","user":{"permalink":"justice","username":"Justice"},"playback_count":"5000"}]
        """#
        let sets = HearthisSource.sets(try HearthisSource.parse(Data(json.utf8)), about: "Justice")
        XCTAssertEqual(sets.map(\.id), ["justice/b", "razor/a"])
        XCTAssertEqual(sets[1].title, "Justice - Live at Glastonbury 2024")
        XCTAssertEqual(DJSet.path(of: sets[1].track), "razor/a")
    }

    func testCatalogTrackMatchesTheArtistsUploadOfTheSameLength() throws {
        let json = #"""
        [{"id":"1","permalink":"x","title":"Petrunko","duration":"300","user":{"permalink":"someone","username":"Someone"},"playback_count":"1"},
         {"id":"2","permalink":"y","title":"Badgrub - Petrunko","duration":"212","user":{"permalink":"badgrub","username":"Badgrub"},"playback_count":"1"}]
        """#
        let listed = Track(id: "9", title: "Petrunko", artists: [ArtistRef(id: "1", name: "Badgrub")], duration: 210)
        let best = HearthisSource.best(try HearthisSource.parse(Data(json.utf8)), for: listed, artists: ["Badgrub"])
        XCTAssertEqual(best?.permalink, "y")
        let longer = Track(id: "9", title: "Petrunko", artists: [ArtistRef(id: "1", name: "Badgrub")], duration: 400)
        XCTAssertNil(HearthisSource.best(try HearthisSource.parse(Data(json.utf8)), for: longer, artists: ["Badgrub"]))
    }
}
