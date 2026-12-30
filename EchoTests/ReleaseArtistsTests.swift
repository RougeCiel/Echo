import XCTest
@testable import EchoKit

final class ReleaseArtistsTests: XCTestCase {
    private let day: TimeInterval = 24 * 3600
    private let now = MixWorld.date(2026, 12, 13)

    private func follow(_ w: inout MixWorld, _ id: String, ago days: Double) {
        _ = w.library.toggleFollow(FollowedArtist(id: id, name: "Artist \(id)"), at: now.addingTimeInterval(-days * day))
    }

    private func pick(_ w: MixWorld) -> [String] {
        let c = w.context
        return ReleaseArtists.pick(c.library, stats: c.stats, settings: c.settings, profile: c.profile, related: c.related,
                                   now: now, calendar: MixWorld.calendar).map(\.id)
    }

    /// Ten artists played lately, "101" the most.
    private func world() -> MixWorld {
        var w = MixWorld(now: now)
        for i in 1...10 { w.play(mixTrack("t\(i)", artist: "\(100 + i)"), times: 12 - i, ago: 2 * day) }
        return w
    }

    func testAnArtistNoLongerPlayedIsLeftOut() {
        var w = world()
        follow(&w, "900", ago: 900)
        follow(&w, "901", ago: 20)
        _ = w.library.toggleLike(mixTrack("old", artist: "902"), at: now.addingTimeInterval(-700 * day))
        w.play(mixTrack("spring", artist: "903"), ago: 200 * day)
        let ids = pick(w)
        XCTAssertEqual(Set(ids), Set((101...110).map(String.init) + ["901"]))
        // Followed for years, but played again lately.
        w.play(mixTrack("back", artist: "900"), ago: day)
        XCTAssertTrue(pick(w).contains("900"))
    }

    func testSimilarArtistsFollowTheirOwn() {
        var w = world()
        w.related["101"] = ["201", "102", "202"].map { ArtistSummary(id: $0, name: $0) }
        w.related["102"] = ["202", "203", "soundcloud:1"].map { ArtistSummary(id: $0, name: $0) }
        // Similar to one they no longer play: not asked for.
        w.related["900"] = [ArtistSummary(id: "204", name: "204")]
        w.settings.hide(ArtistRef(id: "203", name: "203"))
        let ids = pick(w)
        XCTAssertEqual(ids.first, "101")
        XCTAssertEqual(ids.count, 12)
        XCTAssertEqual(Set(ids.suffix(2)), ["201", "202"], "neither known, hidden, nor from elsewhere")
    }

    /// An import just made and nothing played yet: its artists still serve.
    func testAnImportAloneStillGivesArtists() {
        var w = MixWorld(now: now)
        for i in 1...20 { follow(&w, "\(300 + i)", ago: 900) }
        XCTAssertEqual(pick(w).count, ReleaseArtists.minimum)
        XCTAssertEqual(pick(MixWorld(now: now)), [])
    }

    func testSimilarArtistsKeepAPlaceAmongTheReleases() {
        let w = world()
        func release(_ id: Int, of artist: String, ago: Double) -> Release {
            Release(id: "\(id)", title: "R\(id)", artists: [ArtistRef(id: artist, name: artist)], kind: .single,
                    releaseDate: now.addingTimeInterval(-ago * day), tracks: [])
        }
        let own = (0..<15).map { release($0, of: "\(101 + $0 % 10)", ago: 3) }
        let near = (20..<30).map { release($0, of: "2\($0)", ago: 10) }
        func similar(_ list: [Release]) -> Int {
            MixEngine.freshReleases(w.context, list, seed: 1).count { $0.artists[0].id.hasPrefix("2") }
        }
        XCTAssertEqual(MixEngine.freshReleases(w.context, own + near, seed: 1).count, 12)
        XCTAssertEqual(similar(own + near), 4)
        XCTAssertEqual(similar(Array(own.prefix(2)) + near), 10, "few of their own: similar ones fill in")
        XCTAssertEqual(similar(own), 0)
    }
}
