import XCTest
@testable import EchoKit

/// The mixes sound like what the listener plays now: what an import says
/// counts less once they play in Echo, their sub-styles feed Énergie and
/// Détente, and Découvertes keeps to their genres.
final class ListenerStyleTests: XCTestCase {
    private let now = MixWorld.date(2026, 12, 22)
    private let day: TimeInterval = 24 * 3600

    // Catalog ids the sub-style lists name.
    private let holyPriest = "4139900", nicoMoreno = "10201844", iHateModels = "11199104", basicChannel = "180051"

    private func imported(_ name: String, _ tracks: [Track], added: Date) -> Playlist {
        var p = Playlist(name: name, tracks: tracks, createdAt: now.addingTimeInterval(-3 * day))
        p.importedAt = now.addingTimeInterval(-3 * day)
        p.addedDates = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, added) })
        return p
    }

    private func score(_ p: TasteProfile, _ id: String) -> Double { p.artists.first { $0.item.id == id }?.score ?? 0 }

    /// Last year's « Replay » of another service: pop never played here,
    /// and an artist they play here too; 80 plays of techno in Echo.
    private func importerWorld() -> MixWorld {
        var w = MixWorld(now: now)
        let replay = (0..<40).map { mixTrack("p\($0)", artist: "pop") } + (0..<8).map { mixTrack("b\($0)", artist: "both") }
        w.library.merge(playlists: [imported("Replay 2026", replay, added: MixWorld.date(2025, 3, 1))])
        for i in 0..<20 { w.play(mixTrack("t\(i)", artist: "techno\(i % 4)"), times: 4, ago: Double(i + 1) * 3 * 3600) }
        w.play(mixTrack("b0", artist: "both"), times: 3, ago: 2 * day)
        return w
    }

    // MARK: Imports

    func testWhatAnImportBroughtFadesOnceTheListenerPlaysHere() throws {
        let w = importerWorld()
        let before = TasteEngine.profile(w.library, w.settings, now: now)
        let after = TasteEngine.profile(w.library, w.settings, stats: w.stats, now: now)
        XCTAssertEqual(before.topArtists(1)[0].id, "pop", "the import alone says pop")
        XCTAssertTrue(after.topArtists(1)[0].id.hasPrefix("techno"), "what is played here leads")
        XCTAssertLessThanOrEqual(score(after, "pop"), 0.3 * score(before, "pop"))
        // An artist played here keeps what the import said of them.
        XCTAssertEqual(score(after, "both"), score(before, "both"), accuracy: 1e-9)

        // Before any play in Echo, the import is all there is to go on.
        var fresh = MixWorld(now: now)
        fresh.library.merge(playlists: w.library.playlists)
        let alone = TasteEngine.profile(fresh.library, fresh.settings, stats: ListeningStats(), now: now)
        XCTAssertEqual(score(alone, "pop"), score(before, "pop"), accuracy: 1e-9)
    }

    func testFavoritesLeaveOutImportedSongsOfArtistsNeverPlayedHere() throws {
        let mix = try XCTUnwrap(MixEngine.make(.favorites, importerWorld().context, pool: [], seed: 1))
        XCTAssertFalse(mix.tracks.contains { $0.id.hasPrefix("p") }, "\(mix.tracks.map(\.id))")
        XCTAssertTrue(mix.tracks.contains { $0.id.hasPrefix("b") && $0.id != "b0" }, "their Replay songs of an artist they play here")
        XCTAssertTrue(mix.tracks.contains { $0.id.hasPrefix("t") })
    }

    // MARK: Styles

    /// Hard techno (by catalog id and, for SoundCloud, by name), some dub,
    /// and an artist the lists do not name whose similar artists they do.
    private func technoWorld() -> MixWorld {
        var w = MixWorld(now: now)
        for i in 0..<12 { w.play(mixTrack("hp\(i)", artist: holyPriest), times: 2, ago: Double(i + 1) * 3600) }
        for i in 0..<8 { w.play(mixTrack("nm\(i)", artist: nicoMoreno), times: 2, ago: Double(i + 1) * 5400) }
        for i in 0..<6 { w.play(mixTrack("ih\(i)", artist: iHateModels), ago: Double(i + 1) * 7200) }
        for i in 0..<10 { w.play(mixTrack("u\(i)", artist: "unlisted"), times: 2, ago: Double(i + 1) * 4000) }
        for i in 0..<3 { w.play(mixTrack("bc\(i)", artist: basicChannel), ago: Double(i + 2) * day) }
        let sc = Track(id: "soundcloud:1", title: "Warehouse", artists: [ArtistRef(id: "", name: "Sara Landry")], duration: 240)
        w.play(sc, times: 5, ago: 2 * 3600)
        for i in 0..<40 { w.settings.learn(release: "r-hp\(i)", genre: "106"); w.settings.learn(release: "r-nm\(i)", genre: "106") }
        w.related["unlisted"] = [ArtistSummary(id: "14105097", name: "Sara Landry"), ArtistSummary(id: "4219770", name: "Trym"),
                                 ArtistSummary(id: "5593232", name: "Kobosil"), ArtistSummary(id: "nearby", name: "Nearby")]
        w.related[holyPriest] = [ArtistSummary(id: "aroundHP", name: "Around HP")]
        return w
    }

    func testTheProfileKnowsTheListenersSubStyles() throws {
        let w = technoWorld()
        let profile = w.context.profile
        XCTAssertEqual(profile.styles.first?.item, "106.hard-techno")
        XCTAssertTrue(profile.styles.contains { $0.item == "106.dub" })
        XCTAssertGreaterThan(profile.share(ofStyle: "106.hard-techno"), profile.share(ofStyle: "106.dub"))

        // By name: a SoundCloud artist the lists name.
        let index = StyleIndex(related: w.related, names: ["unlisted": "Unlisted Crew"])
        XCTAssertEqual(index.styles(of: ArtistRef(id: "", name: "Sara Landry & Friend"))?.parts["106.hard-techno"], 1)
        // By their similar artists, less surely, and around a placed one.
        let unlisted = try XCTUnwrap(index.styles(of: ArtistRef(id: "unlisted", name: "")))
        XCTAssertEqual(unlisted.parts.max { $0.value < $1.value }?.key, "106.hard-techno")
        XCTAssertLessThan(unlisted.trust, 1)
        XCTAssertNotNil(index.styles(of: ArtistRef(id: "aroundHP", name: "")))
        XCTAssertNotNil(index.styles(of: ArtistRef(id: "", name: "Unlisted Crew")), "another source's copy")
        XCTAssertNil(StyleIndex().styles(of: ArtistRef(id: "unlisted", name: "")))
        // The engine's profile counts them: the styles explain more of it.
        let styled = MixEngine.styled(w.context).profile
        XCTAssertGreaterThan(styled.styleCoverage, profile.styleCoverage)
        XCTAssertGreaterThanOrEqual(styled.styleCoverage, MixEngine.clearStyles)
    }

    func testEnergyAndDetenteDrawOnTheListenersStyles() {
        let c = technoWorld().context
        func styles(_ plan: MixFetchPlan) -> [String] {
            plan.sources.compactMap { source -> String? in
                switch source {
                case .styleArtist(_, let style), .styleRadio(_, let style): return style
                default: return nil
                }
            }
        }
        func isGeneric(_ source: MixFetchPlan.Source) -> Bool {
            switch source {
            case .moodRadio, .genreChart: return true
            default: return false
            }
        }
        for seed in UInt64(0)..<6 {
            let energy = MixEngine.plan(.energy, c, newReleases: [], seed: seed)
            XCTAssertFalse(energy.sources.contains(where: isGeneric), "no Sport radio, no Electro chart")
            XCTAssertTrue(styles(energy).contains("106.hard-techno"))
            XCTAssertTrue(styles(energy).allSatisfy { SubStyle.of($0)!.energy >= MixEngine.intenseStyle })
            XCTAssertEqual(energy.sources.filter { if case .artistRadio = $0 { return true } else { return false } }.count, 2)
            XCTAssertEqual(energy.requestCount, 7)

            let chill = MixEngine.plan(.chill, c, newReleases: [], seed: seed)
            XCTAssertFalse(chill.sources.contains(where: isGeneric), "no acoustic or lounge radio")
            XCTAssertTrue(styles(chill).contains("106.dub"))
            XCTAssertTrue(styles(chill).allSatisfy { SubStyle.of($0)!.energy <= MixEngine.calmStyle })
            // Only favourites who play calm lend their radio to Détente.
            XCTAssertFalse(chill.sources.contains { if case .artistRadio(let a) = $0 { return a.id != basicChannel } else { return false } })
            XCTAssertLessThanOrEqual(chill.requestCount + MixEngine.genreLookupLimit, MixEngine.requestBudget)
        }
    }

    func testDetenteForATechnoListenerIsTheCalmSideOfTheirStyles() throws {
        let c = technoWorld().context
        let dub = (0..<30).map { MixCandidate(track: mixTrack("dub\($0)", artist: "d\($0)"), genre: "106.dub",
                                              mood: MoodHint(energy: 0.32, confidence: 0.5)) }
        let hypnotic = (0..<30).map { MixCandidate(track: mixTrack("hyp\($0)", artist: "h\($0)"), genre: "106.hypnotic",
                                                   mood: MoodHint(energy: 0.5, confidence: 0.5)) }
        // Were a lounge radio still in the pool, its pop would not lead.
        let lounge = (0..<40).map { MixCandidate(track: mixTrack("pop\($0)", artist: "p\($0)"), mood: MoodHint(energy: 0.25, confidence: 0.5)) }
        let mix = try XCTUnwrap(MixEngine.make(.chill, c, pool: dub + hypnotic + lounge, seed: 1))
        let new = mix.tracks.filter { !$0.id.hasPrefix("bc") }
        let styled = new.filter { $0.id.hasPrefix("dub") || $0.id.hasPrefix("hyp") }.count
        XCTAssertGreaterThanOrEqual(Double(styled), 0.7 * Double(new.count), "\(mix.tracks.map(\.id))")
        XCTAssertTrue(mix.tracks.contains { $0.id.hasPrefix("hyp") }, "the style's own energy does not turn it away")
        XCTAssertFalse(mix.tracks.contains { $0.id.hasPrefix("hp") || $0.id.hasPrefix("nm") }, "no hard techno")

        // Calm songs of an imported library, by artists never played here,
        // do not fill the known half.
        var w = technoWorld()
        let ballads = (0..<30).map { mixTrack("ballad\($0)", artist: "singer\($0 % 10)", release: "ballads") }
        w.settings.learn(release: "ballads", genre: "52")
        w.library.merge(playlists: [imported("Chill", ballads, added: MixWorld.date(2019, 5, 1))])
        let imported = try XCTUnwrap(MixEngine.make(.chill, w.context, pool: dub + hypnotic, seed: 1))
        XCTAssertFalse(imported.tracks.contains { $0.id.hasPrefix("ballad") }, "\(imported.tracks.map(\.id))")
    }

    func testEnergyTakesTechnoAroundAFavouriteOverMoodHits() throws {
        var w = technoWorld()
        // Their favourite's radio: artists no list names, Electro.
        for i in 0..<20 { w.settings.learn(release: "near\(i)", genre: "106") }
        let near = (0..<20).map { MixCandidate(track: mixTrack("near\($0)", artist: "n\($0)", release: "near\($0)"), radioOf: holyPriest) }
        let hits = (0..<40).map { MixCandidate(track: mixTrack("hit\($0)", artist: "x\($0)"), mood: MoodHint(energy: 0.88, confidence: 0.5)) }
        let c = w.context
        var nearIn = 0, hitsIn = 0
        for seed in UInt64(1)...8 {
            let mix = try XCTUnwrap(MixEngine.make(.energy, c, pool: near + hits, seed: seed))
            nearIn += mix.tracks.filter { $0.id.hasPrefix("near") }.count
            hitsIn += mix.tracks.filter { $0.id.hasPrefix("hit") }.count
            // Their own SoundCloud track, known by its artist's name.
            XCTAssertTrue(mix.tracks.contains { $0.id == "soundcloud:1" }, "seed \(seed)")
        }
        XCTAssertGreaterThan(Double(nearIn) / 20, 2 * Double(hitsIn) / 40, "\(nearIn) near, \(hitsIn) hits")
    }

    func testStylesSayNothingWhenTooFewArtistsPlayThem() {
        var w = MixWorld(now: now)
        for i in 0..<20 { w.play(mixTrack("pop\(i)", artist: "pop\(i % 5)"), times: 2, ago: Double(i + 1) * 3600) }
        w.play(mixTrack("hp", artist: holyPriest), ago: day)
        let c = w.context
        XCTAssertLessThan(c.profile.styleCoverage, MixEngine.clearStyles)
        XCTAssertTrue(MixEngine.ownStyles(.energy, c.profile).isEmpty)
        let plan = MixEngine.plan(.energy, c, newReleases: [], seed: 1)
        XCTAssertTrue(plan.sources.contains { if case .moodRadio = $0 { return true } else { return false } })
    }

    // MARK: Découvertes

    func testDiscoverKeepsToTheListenersGenresAndDropsSpedUpCopies() throws {
        var w = MixWorld(now: now)
        for i in 0..<10 {
            w.settings.learn(release: "own\(i)", genre: "106")
            w.play(mixTrack("k\(i)", artist: "known\(i)", release: "own\(i)"), times: 2, ago: Double(i + 1) * 3600)
        }
        for i in 0..<105 { w.settings.learn(release: "e\(i)", genre: "106") }
        for i in 0..<10 { w.settings.learn(release: "pop\(i)", genre: "132") }
        let electro = (0..<100).map { MixCandidate(track: mixTrack("e\($0)", artist: "new\($0)", release: "e\($0)"), radioOf: "known0") }
        let pop = (0..<10).map { MixCandidate(track: mixTrack("pop\($0)", artist: "pop\($0)", release: "pop\($0)"), radioOf: "known0") }
        let edits = (100..<105).map { MixCandidate(track: mixTrack("e\($0)", artist: "new\($0)", title: "Hit \($0) (Sped Up)", release: "e\($0)"),
                                                   radioOf: "known0") }
        // Someone who plays such copies gets them.
        var fan = w
        for i in 0..<6 { fan.play(mixTrack("s\(i)", artist: "known\(i)", title: "Song \(i) (Sped Up)"), ago: Double(i + 1) * 600) }
        XCTAssertTrue(TrackMood.playsEdits(fan.library))
        XCTAssertFalse(TrackMood.playsEdits(w.library))
        var editsIn = 0, theirEditsIn = 0
        for seed in UInt64(1)...6 {
            let mix = try XCTUnwrap(MixEngine.make(.discover, w.context, pool: electro + pop + edits, seed: seed))
            XCTAssertFalse(mix.tracks.contains { $0.id.hasPrefix("pop") }, "Pop drifted to by the radio")
            editsIn += mix.tracks.filter(TrackMood.isEdit).count
            let theirs = try XCTUnwrap(MixEngine.make(.discover, fan.context, pool: electro + pop + edits, seed: seed))
            theirEditsIn += theirs.tracks.filter(TrackMood.isEdit).count
        }
        // The same draws: half as many at most, under their share of the pool.
        XCTAssertLessThanOrEqual(2 * editsIn, theirEditsIn, "\(editsIn) against \(theirEditsIn)")
        XCTAssertLessThan(Double(editsIn) / (6 * 30), 0.5 * 5 / 105)
        XCTAssertTrue(TrackMood.isEdit(mixTrack("x", title: "Maneater - Nightcore")))
        XCTAssertFalse(TrackMood.isEdit(mixTrack("y", title: "Speed (Original Mix)")))
    }

    func testDiscoverSpreadsOverTheRadios() throws {
        var w = MixWorld(now: now)
        w.play(mixTrack("k0", artist: "known0"), times: 10, ago: 3600)
        for i in 1..<4 { w.play(mixTrack("k\(i)", artist: "known\(i)"), ago: Double(i + 1) * 3600) }
        let favourite = (0..<40).map { MixCandidate(track: mixTrack("f\($0)", artist: "f\($0)"), radioOf: "known0") }
        let others = (0..<30).map { MixCandidate(track: mixTrack("o\($0)", artist: "o\($0)"), radioOf: "known\(1 + $0 % 3)") }
        let mix = try XCTUnwrap(MixEngine.make(.discover, w.context, pool: favourite + others, seed: 1))
        XCTAssertEqual(mix.tracks.filter { $0.id.hasPrefix("f") }.count, 8, "a quarter from the favourite's radio")
        XCTAssertGreaterThanOrEqual(mix.tracks.count, 20)
        // With one radio only, the mix is still made.
        let alone = try XCTUnwrap(MixEngine.make(.discover, w.context, pool: favourite, seed: 1))
        XCTAssertGreaterThan(alone.tracks.count, 8)
    }

    func testRecommendedArtistsAreCloseRatherThanEverywhere() {
        let near = ArtistSummary(id: "near", name: "Near"), hub = ArtistSummary(id: "hub", name: "Hub")
        let filler = (0..<10).map { ArtistSummary(id: "f\($0)", name: "F") }
        let lists = [[near] + filler + [hub], filler + [hub], filler + [hub]]
        let ranked = Recommender.artists(related: lists, known: [], limit: 20)
        XCTAssertLessThan(try XCTUnwrap(ranked.firstIndex(of: near)), try XCTUnwrap(ranked.firstIndex(of: hub)))
        // A seed liked little weighs little.
        let weighted = Recommender.artists(related: [[hub], [near]], known: [], weights: [0.2, 1])
        XCTAssertEqual(weighted.map(\.id), ["near", "hub"])
    }

    // MARK: Sets

    func testOnRepeatAndFavoritesHoldTwoLongPiecesAtMost() throws {
        var w = MixWorld(now: now)
        for i in 0..<3 { w.play(mixTrack("set\(i)", artist: "dj\(i)", duration: 3600), times: 6 - i, ago: Double(i + 1) * 3 * 3600) }
        for i in 0..<14 { w.play(mixTrack("t\(i)", artist: "a\(i)"), times: 3, ago: Double(i + 1) * 3600) }
        for kind in [PersonalMix.Kind.onRepeat, .favorites] {
            let mix = try XCTUnwrap(MixEngine.make(kind, w.context, pool: [], seed: 1))
            let sets = mix.tracks.filter { $0.duration > TrackMood.longPiece }.map(\.id)
            XCTAssertEqual(sets.count, MixEngine.maxSets, "\(kind)")
            XCTAssertTrue(sets.contains("set0"), "the set played most, \(kind)")
            XCTAssertGreaterThanOrEqual(mix.tracks.count - sets.count, 12, "sets leave room for tracks, \(kind)")
        }
        // Mood mixes still hold none.
        let energy = MixEngine.make(MixRequest(mood: .energy, familiarity: .known), w.context, pool: [], seed: 1)
        XCTAssertFalse(energy?.tracks.contains { $0.duration > TrackMood.longPiece } ?? false)
    }
}
