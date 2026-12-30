import XCTest
@testable import EchoKit

final class NamedArtistsTests: XCTestCase {
    private let now = MixWorld.date(2026, 12, 13)

    private func set(_ title: String, channel: String) -> Track {
        YouTubeSet(id: "v\(title.hashValue)", title: title, channel: channel, duration: 3600, views: nil, artworkURL: nil).track
    }

    private func song(_ artist: String) -> Track {
        Track(id: "soundcloud:\(artist.hashValue)", title: "T", artists: [ArtistRef(id: "", name: artist)], duration: 200)
    }

    func testNamesOfASet() {
        XCTAssertEqual(NamedArtists.names(of: set("A.N.I. | FERRA FESTIVAL | 2026", channel: "A.N.I. and HIVE Festival")),
                       ["A.N.I.", "HIVE Festival"])
        XCTAssertEqual(NamedArtists.names(of: set("Azyr b2b Trym live at Verknipt", channel: "Boiler Room")),
                       ["Boiler Room", "Azyr", "Trym", "Verknipt"])
        XCTAssertEqual(NamedArtists.names(of: set("SAMUEL MORIERO | MIA MAO 2025 | FULL SET", channel: "Samuel Moriero")), ["Samuel Moriero"])
    }

    func testNamesOfASong() {
        XCTAssertEqual(NamedArtists.names(of: song("Restricted, Nik Sitz")), ["Restricted", "Nik Sitz"])
        XCTAssertEqual(NamedArtists.names(of: song("NIKOLINA (DE)")), ["NIKOLINA"])
        XCTAssertEqual(NamedArtists.names(of: song("ID")), [])
        // A catalog track has its own artist.
        XCTAssertEqual(NamedArtists.names(of: mixTrack("1", artist: "27")), [])
    }

    private struct Homonyms: MusicCatalog {
        func search(_ query: String) async throws -> SearchResults { .empty }
        func artist(id: String) async throws -> Artist { throw URLError(.badURL) }
        func release(id: String) async throws -> Release { throw URLError(.badURL) }
        func artists(named name: String) async throws -> [ArtistSummary] {
            switch name {
            case "A.N.I.": return [ArtistSummary(id: "1", name: "A.N.I"), ArtistSummary(id: "2", name: "A.N.I.")]
            case "Boiler Room": return [ArtistSummary(id: "3", name: "Boiler Room")]
            default: return []
            }
        }
        func relatedArtists(of id: String) async throws -> [ArtistSummary] {
            id == "2" ? ["70", "71"].map { ArtistSummary(id: $0, name: $0) } : [ArtistSummary(id: "80", name: "80")]
        }
    }

    /// The homonym whose similar artists they play; a channel is nobody.
    func testTheRightHomonym() async throws {
        let circle: Set<String> = ["70", "90"]
        let ani = try await NamedArtists.find("A.N.I.", circle: circle, catalog: Homonyms(), now: now)
        XCTAssertEqual(ani.artist?.id, "2")
        XCTAssertEqual(ani.related.map(\.id), ["70", "71"])
        let channel = try await NamedArtists.find("Boiler Room", circle: circle, catalog: Homonyms(), now: now)
        XCTAssertNil(channel.artist)
    }

    func testASetsArtistWeighsAndGivesReleases() throws {
        var w = MixWorld(now: now)
        for i in 1...10 { w.play(mixTrack("t\(i)", artist: "\(100 + i)"), times: 2, ago: 2 * 24 * 3600) }
        let live = set("A.N.I. | FERRA FESTIVAL | 2026", channel: "HIVE Festival")
        w.play(live)
        _ = w.library.toggleLike(live, at: now.addingTimeInterval(-3600))
        let c = w.context
        XCTAssertEqual(Set(NamedArtists.toFind(c.library, known: [:], now: now)), ["A.N.I.", "HIVE Festival"])
        let named = [
            NamedArtists.key("A.N.I."): NamedArtists.Entry(artist: ArtistRef(id: "2", name: "A.N.I."), related: [ArtistRef(id: "71", name: "71")], at: now),
            NamedArtists.key("HIVE Festival"): NamedArtists.Entry(artist: nil, at: now),
        ]
        XCTAssertEqual(NamedArtists.toFind(c.library, known: named, now: now), [])
        XCTAssertEqual(NamedArtists.toFind(c.library, known: named, now: now.addingTimeInterval(8 * 24 * 3600)), ["HIVE Festival"])

        let profile = c.profile.adding(named, from: c.library, settings: c.settings, now: now)
        XCTAssertEqual(profile.artists.first?.item.name, "A.N.I.")
        let picked = ReleaseArtists.pick(c.library, stats: c.stats, settings: c.settings, profile: profile,
                                         related: ["2": [ArtistSummary(id: "71", name: "71")]], named: named,
                                         now: now, calendar: MixWorld.calendar).map(\.id)
        XCTAssertEqual(picked.first, "2")
        XCTAssertEqual(picked.last, "71", "then an artist similar to them")
        // Hidden: out, even by name.
        var hiding = c.settings
        hiding.hide(ArtistRef(id: "2", name: "A.N.I."))
        XCTAssertFalse(c.profile.adding(named, from: c.library, settings: hiding, now: now).artists.contains { $0.item.id == "2" })
    }
}
