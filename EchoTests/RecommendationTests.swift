import XCTest
@testable import EchoKit

/// Recommendations follow what the listener loves now, and bring new artists.
final class RecommendationTests: XCTestCase {
    private let now = MixWorld.date(2026, 12, 22)
    private let day: TimeInterval = 24 * 3600

    private func imported(_ name: String, _ tracks: [Track], dates: [String: Date]? = nil) -> Playlist {
        var p = Playlist(name: name, tracks: tracks, createdAt: now)
        p.importedAt = now
        p.addedDates = dates
        return p
    }

    private func top(_ library: UserLibrary, _ n: Int = 1) -> [String] {
        TasteEngine.profile(library, TasteSettings(), now: now).topArtists(n).map(\.id)
    }

    // MARK: Dates

    func testYearInAPlaylistName() {
        func year(_ name: String) -> Int? { Playlist(name: name).year(now: now) }
        XCTAssertEqual(year("Replay 2026"), 2026)
        XCTAssertEqual(year("2024"), 2024)
        XCTAssertEqual(year("Été 2018-2019"), 2019)
        XCTAssertNil(year("Hits 1998"))
        XCTAssertNil(year("Cyberpunk 2077"))
        XCTAssertNil(year("Top 100"))
        XCTAssertNil(year("20265"))
    }

    func testThisYearsPlaylistOutweighsOlderOnesImportedTheSameDay() throws {
        var lib = UserLibrary()
        lib.merge(playlists: [imported("Replay 2023", (0..<100).map { mixTrack("o\($0)", artist: "old") }),
                         imported("Replay 2026", (0..<5).map { mixTrack("n\($0)", artist: "new") })])
        XCTAssertEqual(top(lib, 2), ["new", "old"])
        let old = try XCTUnwrap(TasteEngine.profile(lib, TasteSettings(), now: now).artists.first { $0.item.id == "old" })
        XCTAssertLessThan(old.share, 0.3)
    }

    func testAnImportedLibraryCountsOnItsSongsOwnDates() {
        var lib = UserLibrary()
        let old = (0..<3000).map { mixTrack("o\($0)", artist: "old") }, new = (0..<10).map { mixTrack("n\($0)", artist: "new") }
        var dates = Dictionary(uniqueKeysWithValues: old.map { ($0.id, now.addingTimeInterval(-3650 * day)) })
        for t in new { dates[t.id] = now.addingTimeInterval(-3 * day) }
        lib.merge(playlists: [imported("Autres titres d'Apple Music", old + new, dates: dates)])
        XCTAssertEqual(top(lib), ["new"])
        // The same song in two playlists is added once.
        let once = TasteEngine.profile(lib, TasteSettings(), now: now).artists.first?.score ?? 0
        lib.merge(playlists: [imported("Club", new, dates: dates)])
        XCTAssertEqual(TasteEngine.profile(lib, TasteSettings(), now: now).artists.first?.score ?? 0, once, accuracy: 0.001)
        // Without dates (an older import), thousands of songs weigh like twenty.
        lib = UserLibrary()
        lib.merge(playlists: [imported("Autres titres d'Apple Music", old)])
        XCTAssertEqual(TasteEngine.profile(lib, TasteSettings(), now: now).artists.first?.score ?? 0, 16, accuracy: 0.001)
    }

    func testTodaysListeningLeads() {
        var lib = UserLibrary()
        for i in 0..<12 { lib.recordPlay(mixTrack("w\(i)", artist: "week"), at: now.addingTimeInterval(-7 * day - Double(i))) }
        for i in 0..<6 { lib.recordPlay(mixTrack("t\(i)", artist: "today"), at: now.addingTimeInterval(-Double(i) * 600)) }
        XCTAssertEqual(top(lib, 2), ["today", "week"])
    }

    func testBasis() {
        var lib = UserLibrary()
        lib.recordPlay(mixTrack("q"), at: now.addingTimeInterval(-3 * day))
        lib.recordPlay(mixTrack("p"), at: now.addingTimeInterval(-3600))
        lib.toggleLike(mixTrack("p"), at: now)
        lib.merge(playlists: [imported("Replay 2025", []), imported("Replay 2026", []),
                         imported("Autres", ["p", "x", "y"].map { mixTrack($0) }, dates: ["gone": now, "p": now, "x": now.addingTimeInterval(-5 * day), "y": now.addingTimeInterval(-90 * day)])])
        XCTAssertEqual(TasteEngine.basis(lib, now: now), .init(playsToday: 1, addedLately: 2, yearPlaylist: "Replay 2026"))
    }

    func testAddedDatesReachPlaylistsAlreadyThereAndOtherDevices() {
        var lib = UserLibrary()
        let list = imported("Autres", [mixTrack("a")])
        lib.merge(playlists: [list])
        var again = list
        again.addedDates = ["a": now.addingTimeInterval(-day)]
        let before = lib
        lib.adoptAddedDates(from: [again])
        XCTAssertEqual(lib.playlists[0].addedDates, again.addedDates)
        XCTAssertEqual(lib.playlists[0].updatedAt, list.updatedAt, "not an edit")
        for order in [[before, lib], [lib, before]] {
            XCTAssertEqual(UserLibrary.synced(order, now: now).playlists.first?.addedDates, again.addedDates)
        }
    }

    private func score(_ library: UserLibrary, _ artist: String) -> Double {
        TasteEngine.profile(library, TasteSettings(), now: now).artists.first { $0.item.id == artist }?.score ?? 0
    }

    func testLikesImportedWithoutADateWeighLittle() {
        var lib = UserLibrary()
        lib.merge(likedTracks: (0..<2000).map { Saved(mixTrack("l\($0)", artist: "old"), addedAt: now) })
        XCTAssertEqual(score(lib, "old"), 60, accuracy: 0.01)
    }

    func testALikedSongAddedToAPlaylistTodayCountsToday() {
        let song = mixTrack("s", artist: "a")
        var lib = UserLibrary()
        lib.merge(likedTracks: [Saved(song, addedAt: now.addingTimeInterval(-3650 * day))])
        let list = Playlist(name: "Club", createdAt: now.addingTimeInterval(-100 * day))
        lib.merge(playlists: [list])
        lib.add([song], to: list.id, at: now)
        XCTAssertEqual(score(lib, "a"), 2, accuracy: 0.01)
        // The latest date counts, whichever playlist comes first; a like of today is enough.
        lib.merge(playlists: [imported("Vieux", [song], dates: ["s": now.addingTimeInterval(-3650 * day)])])
        XCTAssertEqual(score(lib, "a"), 2, accuracy: 0.01)
        var other = UserLibrary()
        other.merge(likedTracks: lib.likedTracks, playlists: lib.playlists.reversed())
        XCTAssertEqual(score(other, "a"), 2, accuracy: 0.01)
        var liked = UserLibrary()
        liked.merge(likedTracks: [Saved(song, addedAt: now)], playlists: lib.playlists)
        XCTAssertEqual(score(liked, "a"), 3, accuracy: 0.01)
    }

    func testAPlaylistNamedAfterAnOldYearButFilledToday() {
        var lib = UserLibrary()
        let mine = Playlist(name: "Années 2000", createdAt: now.addingTimeInterval(-day))
        let old = imported("Été 2019", [mixTrack("o", artist: "old")])
        lib.merge(playlists: [mine, old])
        lib.add([mixTrack("m", artist: "mine")], to: mine.id, at: now)
        lib.add([mixTrack("n", artist: "new")], to: old.id, at: now)
        XCTAssertEqual(score(lib, "mine"), 2, accuracy: 0.01)
        XCTAssertEqual(score(lib, "new"), 2, accuracy: 0.01)
        XCTAssertLessThan(score(lib, "old"), 0.05)
        let loved = TasteEngine.lastLoved(lib, now: now)
        XCTAssertEqual(loved["m"], now)
        XCTAssertEqual(loved["n"], now)
    }

    func testOneSongAddedDoesNotRefreshTheWholePlaylistsWeight() {
        var lib = UserLibrary()
        let list = Playlist(name: "Club", tracks: (0..<300).map { mixTrack("o\($0)", artist: "old") },
                            createdAt: now.addingTimeInterval(-2400 * day))
        lib.merge(playlists: [list])
        lib.add([mixTrack("n", artist: "new")], to: list.id, at: now)
        XCTAssertEqual(top(lib), ["new"])
    }

    // MARK: Mixes

    func testFavoritesPutThisYearBeforeOldLikes() throws {
        var w = MixWorld(now: now)
        for i in 0..<120 { w.library.toggleLike(mixTrack("old\(i)", artist: "o\(i)"), at: now.addingTimeInterval(-3600 * day)) }
        w.library.merge(playlists: [imported("Replay 2026", (0..<60).map { mixTrack("new\($0)", artist: "n\($0)") })])
        for seed in UInt64(0)..<5 {
            let mix = try XCTUnwrap(MixEngine.make(.favorites, w.context, pool: [], seed: seed))
            let recent = mix.tracks.filter { $0.id.hasPrefix("new") }.count
            XCTAssertGreaterThan(Double(recent) / Double(mix.tracks.count), 0.6)
        }
    }

    func testDiscoverHoldsOnlyNewArtistsOnceEach() throws {
        var w = MixWorld(now: now)
        for i in 0..<10 { w.play(mixTrack("k\(i)", artist: "known\(i)"), ago: Double(i + 1) * 3600) }
        w.library.merge(playlists: [imported("Club", [mixTrack("z", artist: "listed")])])
        let pool = (0..<60).map { MixCandidate(track: mixTrack("n\($0)", artist: "new\($0 % 25)"), radioOf: "known0") }
            + (0..<10).map { MixCandidate(track: mixTrack("m\($0)", artist: "known\($0)"), radioOf: "known0") }
            + [MixCandidate(track: mixTrack("y", artist: "listed"), radioOf: "known0")]
        let mix = try XCTUnwrap(MixEngine.make(.discover, w.context, pool: pool, seed: 1))
        let artists = mix.tracks.map(\.primaryArtist)
        XCTAssertEqual(artists.count, Set(artists).count)
        XCTAssertTrue(mix.tracks.allSatisfy { $0.artists[0].id.hasPrefix("new") })
        XCTAssertEqual(mix.title, "Découvertes")
    }

    func testDiscoverStartsFromSeveralFavouritesAndUnknownArtists() {
        var w = MixWorld(now: now)
        for i in 0..<8 { w.play(mixTrack("k\(i)", artist: "known\(i)"), ago: Double(i + 1) * 3600) }
        w.related["known0"] = [ArtistSummary(id: "known1", name: "K")] + (0..<6).map { ArtistSummary(id: "r\($0)", name: "R") }
        var seeds = Set<String>()
        for seed in UInt64(0)..<12 {
            let plan = MixEngine.plan(.discover, w.context, newReleases: [], seed: seed)
            let ids = plan.sources.compactMap { if case .artistRadio(let a) = $0 { return a.id } else { return nil } }
            XCTAssertEqual(ids.count, 7)
            XCTAssertEqual(ids.prefix(4).filter { $0.hasPrefix("r") }.count, 4)
            seeds.formUnion(ids.dropFirst(4))
        }
        XCTAssertGreaterThan(seeds.count, 5)
    }

    func testOutdatedAfterASession() {
        let made = now.addingTimeInterval(-3 * 3600)
        let plays = (0..<8).map { HistoryEntry(track: mixTrack("\($0)"), playedAt: now.addingTimeInterval(-Double($0) * 300)) }
        XCTAssertTrue(PersonalMix.isOutdated(.energy, generatedAt: made, history: plays, now: now))
        XCTAssertFalse(PersonalMix.isOutdated(.energy, generatedAt: made, history: Array(plays.prefix(7)), now: now))
        XCTAssertFalse(PersonalMix.isOutdated(.energy, generatedAt: now.addingTimeInterval(-3600), history: plays, now: now))
        XCTAssertFalse(PersonalMix.isOutdated(.favorites, generatedAt: made, history: plays, now: now))
    }

    // MARK: Sub-styles

    func testSubStylesAreWellFormed() {
        XCTAssertEqual(Set(SubStyle.all.map(\.id)).count, SubStyle.all.count)
        for style in SubStyle.all {
            XCTAssertGreaterThanOrEqual(style.artists.count, 8, style.name)
            XCTAssertEqual(Set(style.artists.map(\.id)).count, style.artists.count, style.name)
            XCTAssertTrue(style.artists.allSatisfy { Int($0.id) != nil }, style.name)
        }
        XCTAssertNil(SubStyle.of("106"))
        XCTAssertEqual(SubStyle.of("106.schranz")?.name, "Schranz")
    }

    func testSubStylePlanStaysInBudgetAndNeverAsksForItsChart() {
        let c = MixWorld(now: now).context
        for mood in [nil] + MixRequest.Mood.allCases.map(Optional.some) {
            for genres in [["106.schranz"], ["106.schranz", "106.raw"], ["106.schranz", "106.raw", "106.acid"], ["106", "106.raw", "132"]] {
                for artist in [nil, ArtistRef(id: "x", name: "X")] {
                    let plan = MixEngine.plan(MixRequest(mood: mood, genres: genres, artist: artist), c, recommended: [], seed: 3)
                    XCTAssertLessThanOrEqual(plan.requestCount, 7)
                    for g in genres where g.contains(".") {
                        XCTAssertFalse(plan.sources.contains(.genreChart(g)))
                        XCTAssertTrue(plan.sources.contains {
                            switch $0 { case .styleArtist(_, let s), .styleRadio(_, let s): return s == g; default: return false }
                        }, g)
                    }
                }
            }
        }
    }

    func testSubStyleMixHoldsOnlyThatStyle() throws {
        var w = MixWorld(now: now)
        w.play(mixTrack("mine", artist: "179006"))       // O.B.I., a schranz artist
        w.play(mixTrack("pop", artist: "p"))
        w.settings.learn(release: "r-mine", genre: "106")
        w.settings.learn(release: "r-pop", genre: "132")
        let hint = MoodHint(energy: 0.95, confidence: 0.5)
        let pool = (0..<30).map { MixCandidate(track: mixTrack("s\($0)", artist: "s\($0)", duration: 960), genre: "106.schranz", mood: hint) }
        for mood in [nil, MixRequest.Mood.energy] {
            let mix = try XCTUnwrap(MixEngine.make(MixRequest(mood: mood, genres: ["106.schranz"], minutes: 120), w.context, pool: pool, seed: 2))
            XCTAssertTrue(mix.tracks.contains { $0.id == "mine" })
            XCTAssertFalse(mix.tracks.contains { $0.id == "pop" })
        }
    }

    func testSongAddedToAnImportedPlaylistCountsAsRecent() {
        var lib = UserLibrary()
        let list = imported("Techno", (0..<100).map { mixTrack("o\($0)", artist: "old") })
        lib.merge(playlists: [list])
        lib.add([mixTrack("fresh", artist: "new")], to: list.id, at: now)
        let loved = TasteEngine.lastLoved(lib, now: now)
        XCTAssertEqual(loved["fresh"], now)
        XCTAssertNil(loved["o1"])
        XCTAssertEqual(TasteEngine.basis(lib, now: now).addedLately, 1)
    }

    func testAddingOneSongDoesNotMakeAPlaylistRecent() {
        var lib = UserLibrary()
        let made = now.addingTimeInterval(-400 * day)
        let list = Playlist(name: "Club", tracks: [mixTrack("a")], createdAt: made)
        lib.merge(playlists: [list])
        lib.add([mixTrack("b")], to: list.id, at: now)
        XCTAssertEqual(TasteEngine.lastLoved(lib, now: now), ["a": made, "b": now])
    }

    func testLikesImportedWithoutADateAreNotRecent() {
        var lib = UserLibrary()
        lib.merge(likedTracks: (0..<30).map { Saved(mixTrack("l\($0)"), addedAt: now) }
            + [Saved(mixTrack("mine"), addedAt: now.addingTimeInterval(-day))])
        XCTAssertEqual(TasteEngine.lastLoved(lib, now: now), ["mine": now.addingTimeInterval(-day)])
        XCTAssertEqual(TasteEngine.basis(lib, now: now).addedLately, 1)
    }

    func testMixAroundAnArtistWithASubStyleOrTooShort() throws {
        let w = MixWorld(now: now)
        let x = ArtistRef(id: "x", name: "Avicii")
        let pool = (0..<8).map { MixCandidate(track: mixTrack("s\($0)", artist: "s\($0)"), genre: "106", radioOf: "x") }
        let r = MixRequest(genres: ["106.schranz"], minutes: 120, artist: x)
        let mix = try XCTUnwrap(MixEngine.make(r, w.context, pool: pool, seed: 1))
        XCTAssertEqual(mix.tracks.count, 8)
        XCTAssertEqual(Set(mix.notes), [.widenedStyles, .fewerKnown, .shorter])
        XCTAssertEqual(MixRequest(artist: x).title { _ in nil }, "Autour d'Avicii")
        XCTAssertEqual(MixRequest(artist: ArtistRef(id: "e", name: "Étienne Daho")).title { _ in nil }, "Autour d'Étienne Daho")
    }

    func testAMoodNeverTurnsAWholeSubStyleAway() throws {
        for (mood, id) in [(MixRequest.Mood.chill, "106.melodic"), (.focus, "106.melodic"), (.energy, "106.deephouse"), (.chill, "106.minimal")] {
            guard let style = SubStyle.all.first(where: { $0.id == id }) ?? SubStyle.all.first(where: { $0.id.hasPrefix(String(id.prefix(8))) }) else {
                XCTFail("no style like \(id)"); continue
            }
            let hint = MoodHint(energy: style.energy, confidence: 0.5)
            let pool = (0..<40).map { MixCandidate(track: mixTrack("s\($0)", artist: "s\($0)"), genre: style.id, mood: hint) }
            let mix = MixEngine.make(MixRequest(mood: mood, genres: [style.id], minutes: 60), MixWorld(now: now).context, pool: pool, seed: 3)
            XCTAssertGreaterThanOrEqual(mix?.tracks.count ?? 0, 10, "\(mood) \(style.id)")
        }
    }

    // MARK: Radio

    func testAnExtendedMixIsTheSameSong() {
        func key(_ title: String) -> String { TextNormalizer.listeningKey(title: title, artist: "A") }
        for title in ["Song (Extended)", "Song (Extended Mix)", "Song - Extended Mix", "Song (Extended Version)", "Song (Radio Edit)"] {
            XCTAssertEqual(key(title), key("Song"), title)
        }
        XCTAssertNotEqual(key("Song (X Remix)"), key("Song"))
        XCTAssertNotEqual(key("Extended"), key(""))
    }

    func testRadioLeavesHiddenArtistsOut() {
        let pool = (0..<20).map { mixTrack("a\($0)", artist: "n\($0)") } + [mixTrack("s", artist: "seed")]
        let batch = Autoplay.discover(pool, excluding: [], seed: "seed", known: [], hidden: ["n0", "n1", "seed"])
        let artists = Set(batch.map { $0.artists[0].id })
        XCTAssertTrue(artists.isDisjoint(with: ["n0", "n1"]))
        XCTAssertTrue(artists.contains("seed"), "asked for")
    }

    func testRadioBringsNewArtistsOnceEach() {
        let known = Set((0..<5).map { "k\($0)" })
        let pool = (0..<40).map { mixTrack("a\($0)", artist: $0 % 2 == 0 ? "k\($0 % 5)" : "n\($0)") }
            + (0..<10).map { mixTrack("s\($0)", artist: "seed") }
        let first = mixTrack("first", artist: "seed")
        let batch = Autoplay.discover(pool, excluding: [first], seed: "seed", known: known)
        let artists = batch.map { $0.artists[0].id }
        XCTAssertEqual(batch.count, 15)
        XCTAssertEqual(Set(artists).count, 15)
        XCTAssertFalse(artists.contains("seed"), "just heard")
        XCTAssertGreaterThanOrEqual(artists.filter { $0.hasPrefix("n") }.count, 10)
        // A radio of an artist opens with them.
        XCTAssertEqual(Autoplay.discover(pool, excluding: [], seed: "seed", known: known).first?.artists[0].id, "seed")
        // The next batch keeps clear of the artists just played.
        let next = Autoplay.discover(pool, excluding: [first] + batch, seed: "seed", known: known)
        XCTAssertTrue(Set(next.prefix(5).map { $0.artists[0].id }).isDisjoint(with: artists.suffix(12)))
    }

    func testRadioWithOneArtistStillPlays() {
        let pool = (0..<10).map { mixTrack("s\($0)", artist: "seed") }
        XCTAssertGreaterThanOrEqual(Autoplay.discover(pool, excluding: [mixTrack("f", artist: "seed")], known: []).count, 3)
        XCTAssertTrue(Autoplay.discover([], excluding: [], known: []).isEmpty)
    }
}
