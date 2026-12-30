import XCTest
@testable import EchoKit

final class MixEngineTests: XCTestCase {
    private let now = MixWorld.date(2026, 12, 13)
    private let day: TimeInterval = 24 * 3600

    private func ids(_ mix: GeneratedMix?) -> [String] { mix?.tracks.map(\.id) ?? [] }

    // MARK: Seeds and periods

    func testStableSeedGolden() {
        // FNV-1a 64 reference vectors.
        XCTAssertEqual(stableSeed(""), 0xcbf2_9ce4_8422_2325)
        XCTAssertEqual(stableSeed("a"), 0xaf63_dc4c_8601_ec8c)
        XCTAssertEqual(stableSeed("energy", "2026-12-13", "0"), 0x3f60_100b_acf2_805a)
        XCTAssertEqual(stableSeed("energy|2026-12-13|0"), stableSeed("energy", "2026-12-13", "0"))
        XCTAssertEqual(PersonalMix.seed(.energy, period: "2026-12-13", reroll: 0), 0x3f60_100b_acf2_805a)
        XCTAssertNotEqual(PersonalMix.seed(.energy, period: "2026-12-13", reroll: 1),
                          PersonalMix.seed(.energy, period: "2026-12-13", reroll: 0))

        // Draws strictly inside (0, 1): the Gumbel key is always finite.
        for i in 0..<20_000 {
            let u = unitDraw(seed: UInt64(i) &* 0x9E37_79B9_7F4A_7C15, key: "k\(i)")
            XCTAssertTrue(u > 0 && u < 1)
            XCTAssertTrue((-log(-log(u))).isFinite)
        }
        XCTAssertLessThan((Double(UInt64.max >> 12) + 0.5) / 4_503_599_627_370_496, 1)
        XCTAssertGreaterThan(0.5 / 4_503_599_627_370_496, 0)

        // A request's seed: its canonical JSON, then the reroll.
        let r = MixRequest(mood: .chill, genres: ["129"])
        XCTAssertEqual(r.canonicalJSON, #"{"familiarity":"mixed","genres":["129"],"minutes":60,"mood":"chill","noExplicit":false}"#)
        XCTAssertEqual(r.seed(reroll: 0), stableSeed(r.canonicalJSON, "0"))
        XCTAssertNotEqual(r.seed(reroll: 0), r.seed(reroll: 1))
    }

    func testPeriodIsTheListenersDay() {
        let paris = MixWorld.calendar
        for kind in PersonalMix.Kind.allCases {
            XCTAssertEqual(PersonalMix.period(kind, now: MixWorld.date(2026, 12, 14), calendar: paris), "2026-12-14")
        }
        XCTAssertEqual(PersonalMix.period(.onRepeat, now: MixWorld.date(2027, 1, 1), calendar: paris), "2027-01-01")
        XCTAssertEqual(PersonalMix.period(.energy, now: MixWorld.date(2026, 12, 13), calendar: paris), "2026-12-13")
        // Sunday 23:30 in Paris is Monday in Tokyo.
        let late = MixWorld.date(2026, 12, 13, hour: 23).addingTimeInterval(30 * 60)
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertEqual(PersonalMix.period(.chill, now: late, calendar: paris), "2026-12-13")
        XCTAssertEqual(PersonalMix.period(.chill, now: late, calendar: tokyo), "2026-12-14")
        XCTAssertEqual(PersonalMix.Kind.allCases.map(\.minimumTracks), [8, 12, 12, 12, 12, 6])
    }

    // MARK: Determinism

    func testSameInputsSameMix() {
        for seed in UInt64(1)...4 {
            let (world, pool, _) = randomWorld(seed)
            let c = world.context
            for kind in PersonalMix.Kind.allCases {
                XCTAssertEqual(MixEngine.make(kind, c, pool: pool, seed: 7), MixEngine.make(kind, c, pool: pool, seed: 7))
            }
            for r in requests {
                XCTAssertEqual(MixEngine.make(r, c, pool: pool, seed: 7), MixEngine.make(r, c, pool: pool, seed: 7))
            }
        }
    }

    func testInputOrderDoesNotMatter() {
        var made = 0
        for seed in UInt64(1)...6 {
            let (world, pool, releases) = randomWorld(seed)
            var rng = SeededGenerator(seed: seed + 100)
            let shuffled = pool.shuffled(using: &rng)
            let c = world.context
            for kind in PersonalMix.Kind.allCases {
                let a = MixEngine.make(kind, c, pool: pool, seed: 3)
                XCTAssertEqual(a, MixEngine.make(kind, c, pool: shuffled, seed: 3), "\(kind) seed \(seed)")
                if a != nil { made += 1 }
                XCTAssertEqual(MixEngine.plan(kind, c, newReleases: releases, seed: 3),
                               MixEngine.plan(kind, c, newReleases: releases.shuffled(using: &rng), seed: 3))
            }
            for r in requests {
                let a = MixEngine.make(r, c, pool: pool, seed: 3)
                XCTAssertEqual(a, MixEngine.make(r, c, pool: shuffled, seed: 3), "\(r) seed \(seed)")
                if a != nil { made += 1 }
            }
            XCTAssertEqual(MixEngine.genreLookups(pool, c), MixEngine.genreLookups(shuffled, c))
        }
        XCTAssertGreaterThan(made, 20, "the fixtures make mixes")
    }

    func testRerollChangesMix() {
        var world = MixWorld(now: now)
        for i in 0..<80 { world.library.toggleLike(mixTrack("l\(i)", artist: "a\(i % 20)"), at: now.addingTimeInterval(-90 * day)) }
        let c = world.context
        let period = PersonalMix.period(.favorites, now: now, calendar: MixWorld.calendar)
        let first = MixEngine.make(.favorites, c, pool: [], seed: PersonalMix.seed(.favorites, period: period, reroll: 0))
        let second = MixEngine.make(.favorites, c, pool: [], seed: PersonalMix.seed(.favorites, period: period, reroll: 1))
        XCTAssertNotNil(first)
        XCTAssertNotEqual(Set(ids(first)), Set(ids(second)))

        let pool = (0..<60).map { MixCandidate(track: mixTrack("c\($0)", artist: "n\($0)")) }
        let r = MixRequest(familiarity: .discover)
        XCTAssertNotEqual(ids(MixEngine.make(r, c, pool: pool, seed: r.seed(reroll: 0))),
                          ids(MixEngine.make(r, c, pool: pool, seed: r.seed(reroll: 1))))
    }

    // MARK: Invariants

    /// Hidden artists, last-action skips, removed and unavailable songs,
    /// caps and length hold on random libraries, for every mix.
    func testInvariants() {
        var checked = 0
        for seed in UInt64(1)...30 {
            let (world, pool, releases) = randomWorld(seed)
            let c = world.context
            for kind in PersonalMix.Kind.allCases {
                let mixSeed = PersonalMix.seed(kind, period: PersonalMix.period(kind, now: now, calendar: MixWorld.calendar), reroll: 0)
                let plan = MixEngine.plan(kind, c, newReleases: releases, seed: mixSeed)
                XCTAssertLessThanOrEqual(plan.requestCount + (kind == .fresh ? 0 : MixEngine.genreLookupLimit), MixEngine.requestBudget)
                guard let mix = MixEngine.make(kind, c, pool: pool, seed: mixSeed) else { continue }
                checked += 1
                let limits: (target: Double, artist: Int, release: Int) = {
                    switch kind {
                    case .onRepeat: return (110 * 60, 4, 3)
                    case .favorites: return (180 * 60, 4, 2)
                    case .discover: return (100 * 60, 1, 1)
                    case .energy, .chill: return (100 * 60, 3, 2)
                    case .fresh: return (110 * 60, 3, 2)
                    }
                }()
                XCTAssertEqual(mix.id, kind.rawValue)
                XCTAssertEqual(mix.kind, kind)
                XCTAssertGreaterThanOrEqual(mix.tracks.count, kind.minimumTracks)
                checkInvariants(mix, world, target: limits.target, perArtist: limits.artist, perRelease: limits.release,
                                noExplicit: false, maxLong: [.onRepeat, .favorites].contains(kind) ? MixEngine.maxSets : 0,
                                seed: seed)
            }
            for r in requests {
                guard let mix = MixEngine.make(r, c, pool: pool, seed: r.seed(reroll: 0)) else { continue }
                checked += 1
                XCTAssertEqual(mix.id, "wish")
                XCTAssertEqual(mix.period, "")
                XCTAssertGreaterThanOrEqual(mix.tracks.count, 6)
                XCTAssertLessThanOrEqual(mix.tracks.count, r.minutes / 2)
                let cap = (r.minutes >= 120 ? 3 : 2) + 1
                let xCap = r.artist.map { _ in max(2, Int(0.15 * Double(r.minutes / 2))) + 1 }
                checkInvariants(mix, world, target: Double(r.minutes) * 60, perArtist: cap, perRelease: 2,
                                noExplicit: r.noExplicit, maxLong: r.mood == .focus ? .max : 0, seed: seed,
                                artistCap: r.artist.map { ($0.id, xCap ?? cap) })
                if let x = r.artist {
                    let related = Set((world.related[x.id] ?? []).map(\.id))
                    // From X's radio or a similar artist's, under any id of the song.
                    let near = Set(pool.filter { $0.radioOf == x.id || ($0.radioOf.map(related.contains) ?? false) }
                        .map { songKey($0.track) })
                    for t in mix.tracks {
                        XCTAssertTrue(t.artists.contains { $0.id == x.id } || related.contains(t.artists.first?.id ?? "")
                                      || near.contains(songKey(t)), "unrelated to \(x.name): \(t.id)")
                    }
                }
            }
        }
        XCTAssertGreaterThan(checked, 60, "the fixtures make mixes")
    }

    private func checkInvariants(_ mix: GeneratedMix, _ w: MixWorld, target: TimeInterval, perArtist: Int, perRelease: Int,
                                 noExplicit: Bool, maxLong: Int, seed: UInt64, artistCap: (String, Int)? = nil,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let where_ = "\(mix.title) seed \(seed)"
        let tracks = mix.tracks
        XCTAssertEqual(Set(tracks.map(\.id)).count, tracks.count, "duplicate id, \(where_)", file: file, line: line)
        XCTAssertEqual(Set(tracks.map(songKey)).count, tracks.count, "duplicate song, \(where_)", file: file, line: line)
        let hidden = Set(w.settings.hiddenArtists.map(\.id))
        for t in tracks {
            XCTAssertFalse(t.artists.contains { hidden.contains($0.id) }, "hidden artist, \(where_)", file: file, line: line)
            XCTAssertFalse(w.unavailable.contains(t.id), "unavailable, \(where_)", file: file, line: line)
            XCTAssertFalse(w.removed.contains(songKey(t)), "removed, \(where_)", file: file, line: line)
            XCTAssertFalse(t.duration > 0 && t.duration < 90, "filler, \(where_)", file: file, line: line)
            XCTAssertFalse(t.title.hasPrefix("Intro"), "filler, \(where_)", file: file, line: line)
            if maxLong == 0 { XCTAssertLessThanOrEqual(t.duration, 900, "too long, \(where_)", file: file, line: line) }
            if noExplicit { XCTAssertFalse(t.explicit, "explicit, \(where_)", file: file, line: line) }
        }
        // The last thing done with a song was a skip: not in any mix.
        let keys = Set(tracks.map(songKey))
        for skip in w.settings.skips where now.timeIntervalSince(skip.at) <= 90 * day {
            guard let skipped = w.library.history.first(where: { $0.track.id == skip.trackId })?.track else { continue }
            let key = songKey(skipped)
            let replayed = w.library.history.contains { songKey($0.track) == key && $0.playedAt > skip.at }
            if !replayed { XCTAssertFalse(keys.contains(key), "skipped \(key), \(where_)", file: file, line: line) }
        }
        var byArtist: [String: Int] = [:], byRelease: [String: Int] = [:]
        for t in tracks {
            byArtist[t.artists.first?.id ?? "", default: 0] += 1
            if let r = t.releaseId { byRelease[r, default: 0] += 1 }
        }
        for (artist, n) in byArtist {
            let cap = artist == artistCap?.0 ? artistCap!.1 : perArtist
            XCTAssertLessThanOrEqual(n, cap, "artist \(artist), \(where_)", file: file, line: line)
        }
        XCTAssertLessThanOrEqual(byRelease.values.max() ?? 0, perRelease, "release cap, \(where_)", file: file, line: line)
        XCTAssertLessThanOrEqual(tracks.filter { $0.duration > 900 }.count, maxLong, "sets, \(where_)", file: file, line: line)
        // Where sets are capped, one counts 10 minutes toward the length.
        let lengths = tracks.map { t -> TimeInterval in
            let d = t.duration > 0 ? t.duration : 210
            return maxLong < .max && d > 900 ? min(d, MixEngine.setLength) : d
        }
        XCTAssertLessThan(lengths.reduce(0, +) - (lengths.max() ?? 0), target - 120, "too long, \(where_)", file: file, line: line)
        XCTAssertLessThanOrEqual(mix.leadArtists.count, 3)
    }

    private let requests: [MixRequest] = [
        MixRequest(),
        MixRequest(mood: .energy),
        MixRequest(mood: .chill, genres: ["129"]),
        MixRequest(genres: ["464", "152"], familiarity: .known, minutes: 120),
        MixRequest(mood: .party, familiarity: .discover, minutes: 30),
        MixRequest(familiarity: .discover, artist: ArtistRef(id: "ar1", name: "Artist ar1")),
        MixRequest(mood: .focus, noExplicit: true),
        MixRequest(mood: .goodMood, familiarity: .known, minutes: 120),
    ]

    /// A random listener: plays, likes, playlists, skips (some replayed
    /// since), a hidden artist, unavailable and removed songs; and a pool of
    /// catalog tracks from every kind of source.
    private func randomWorld(_ seed: UInt64) -> (MixWorld, [MixCandidate], [Release]) {
        var rng = SeededGenerator(seed: seed)
        var w = MixWorld(now: now)
        let artists = (0..<14).map { "ar\($0)" }
        w.settings.hide(ArtistRef(id: "ar13", name: "Artist ar13"))
        let genres = ["464", "98", "132", "129", "152", "113", "116", "106"]
        for r in 0..<40 where Int.random(in: 0..<3, using: &rng) > 0 {
            w.settings.learn(release: "rel\(r)", genre: genres.randomElement(using: &rng)!)
        }
        w.related["ar1"] = [ArtistSummary(id: "ar2", name: "Artist ar2"), ArtistSummary(id: "ar3", name: "Artist ar3")]
        w.related["ar0"] = [ArtistSummary(id: "ar5", name: "Artist ar5")]
        let titles = ["Song", "Intro", "Love (Acoustic)", "Run (Club Mix)", "Last Christmas", "Night", "Piano Rain"]
        let durations: [TimeInterval] = [0, 45, 150, 200, 240, 320, 1200]
        func randomTrack(_ id: String, release: String? = nil, number: Int? = nil) -> Track {
            let artist = artists.randomElement(using: &rng)!
            let guests = Int.random(in: 0..<6, using: &rng) == 0 ? [artists.randomElement(using: &rng)!] : []
            let title = "\(titles.randomElement(using: &rng)!) \(Int.random(in: 0..<30, using: &rng))"
            return mixTrack(id, artist: artist, title: title, release: release ?? "rel\(Int.random(in: 0..<40, using: &rng))",
                            duration: durations.randomElement(using: &rng)!, explicit: Int.random(in: 0..<4, using: &rng) == 0,
                            number: number, guests: guests)
        }
        let personal = (0..<70).map { randomTrack("p\($0)") }
        for t in personal {
            let times = Int.random(in: 0...6, using: &rng)
            if times > 0 { w.play(t, times: times, ago: Double.random(in: 0...80, using: &rng) * day) }
        }
        for t in personal.shuffled(using: &rng).prefix(18) {
            w.library.toggleLike(t, at: now.addingTimeInterval(-Double.random(in: 0...200, using: &rng) * day))
        }
        w.library.createPlaylist(named: "Sport", tracks: Array(personal.shuffled(using: &rng).prefix(12)))
        w.library.createPlaylist(named: "Chill", tracks: Array(personal.shuffled(using: &rng).prefix(20)))
        w.library.createPlaylist(named: "Deezer", tracks: Array(personal.shuffled(using: &rng).prefix(30)),
                                 source: PlaylistSource(catalogId: "9"))
        // Skips of played tracks, some heard again since.
        for entry in w.library.history.shuffled(using: &rng).prefix(10) {
            w.settings.recordSkip(entry.track, at: entry.playedAt.addingTimeInterval(20))
        }
        for t in personal.shuffled(using: &rng).prefix(4) { w.unavailable.insert(t.id) }
        for t in personal.shuffled(using: &rng).prefix(3) { w.removed.insert(songKey(t)) }

        var pool: [MixCandidate] = []
        let radios = MixRequest.Mood.allCases.flatMap { MoodSources.radios(for: $0) }
        for i in 0..<160 {
            // Some catalog tracks are the listener's own.
            let t = i % 8 == 0 ? personal.randomElement(using: &rng)! : randomTrack("c\(i)")
            switch Int.random(in: 0..<3, using: &rng) {
            case 0:
                let radio = radios.randomElement(using: &rng)!
                pool.append(MixCandidate(track: t, mood: MoodHint(energy: radio.energy, confidence: 0.5)))
            case 1: pool.append(MixCandidate(track: t, genre: genres.randomElement(using: &rng)!))
            default: pool.append(MixCandidate(track: t, radioOf: artists.randomElement(using: &rng)!))
            }
        }
        var releases: [Release] = []
        for r in 0..<14 {
            let kind = [Release.Kind.single, .ep, .album, .compilation].randomElement(using: &rng)!
            let date = now.addingTimeInterval(-Double.random(in: 0...100, using: &rng) * day)
            let tracks = (1...Int.random(in: 1...8, using: &rng)).map { randomTrack("n\(r)-\($0)", release: "new\(r)", number: $0) }
            let release = Release(id: "new\(r)", title: "New \(r)", artists: Array(tracks[0].artists.prefix(1)), kind: kind,
                                  releaseDate: date, tracks: tracks)
            releases.append(release)
            pool += tracks.map { MixCandidate(track: $0, releaseDate: date, releaseKind: kind) }
        }
        return (w, pool, releases)
    }

    // MARK: En boucle

    func testOnRepeatMonthWeighting() {
        let last = mixTrack("last", artist: "x")
        func onRepeat(_ date: Date) -> GeneratedMix? {
            var w = MixWorld(now: date)
            for i in 0..<8 { w.play(mixTrack("bg\(i)", artist: "b\(i)"), times: 3) }
            // 10 plays last month, none this month, none in the history.
            for i in 0..<10 {
                w.stats.countPlay(last, at: MixWorld.date(2026, 11, 10).addingTimeInterval(Double(i) * 3600),
                                  calendar: MixWorld.calendar)
            }
            return MixEngine.make(.onRepeat, w.context, pool: [], seed: 1)
        }
        // On the 1st, last month still counts for 29/30; on the 28th for 2/30.
        XCTAssertTrue(ids(onRepeat(MixWorld.date(2026, 12, 1))).contains("last"))
        let late = onRepeat(MixWorld.date(2026, 12, 28))
        XCTAssertNotNil(late)
        XCTAssertFalse(ids(late).contains("last"))
    }

    func testOnRepeatRecencyAndMerge() {
        var w = MixWorld(now: now)
        for i in 0..<8 { w.play(mixTrack("bg\(i)", artist: "b\(i)"), times: 3) }
        // The same song under two ids (the single, the album): 1 play each.
        w.play(mixTrack("single", artist: "m", title: "Merge Me (Radio Edit)", release: "s1"), ago: 12 * day)
        w.play(mixTrack("album", artist: "m", title: "Merge Me", release: "a1"), ago: 10 * day)
        // As many plays, at different times.
        w.play(mixTrack("old", artist: "o"), times: 4, ago: 10 * day)
        w.play(mixTrack("recent", artist: "r"), times: 4, ago: day)
        // Only in the history (no counted listen), twice this week.
        let history = mixTrack("hist", artist: "h")
        w.library.recordPlay(history, at: now.addingTimeInterval(-3 * day))
        w.library.recordPlay(history, at: now.addingTimeInterval(-2 * day))
        // Once, long ago: not on repeat.
        w.play(mixTrack("once", artist: "z"), ago: 5 * day)

        let mix = ids(MixEngine.make(.onRepeat, w.context, pool: [], seed: 1))
        XCTAssertTrue(mix.contains("album"))
        XCTAssertFalse(mix.contains("single"), "one version per song")
        XCTAssertTrue(mix.contains("hist"))
        XCTAssertFalse(mix.contains("once"))
        let recent = try? XCTUnwrap(mix.firstIndex(of: "recent")), old = try? XCTUnwrap(mix.firstIndex(of: "old"))
        XCTAssertLessThan(recent ?? .max, old ?? -1)
    }

    func testOnRepeatBelowMinimumIsNil() {
        var w = MixWorld(now: now)
        for i in 0..<7 { w.play(mixTrack("t\(i)", artist: "a\(i)"), times: 3) }
        XCTAssertNil(MixEngine.make(.onRepeat, w.context, pool: [], seed: 1))
        w.play(mixTrack("t7", artist: "a7"), times: 3)
        XCTAssertEqual(MixEngine.make(.onRepeat, w.context, pool: [], seed: 1)?.tracks.count, 8)

        // An empty library makes nothing, and does not crash.
        let empty = MixWorld(now: now).context
        for kind in PersonalMix.Kind.allCases { XCTAssertNil(MixEngine.make(kind, empty, pool: [], seed: 1)) }
        XCTAssertNil(MixEngine.make(MixRequest(), empty, pool: [], seed: 1))
        XCTAssertNil(MixEngine.make(MixRequest(mood: .focus, genres: ["98"], artist: ArtistRef(id: "1", name: "X")),
                                    empty, pool: [], seed: 1))
    }

    // MARK: Favoris

    /// Twelve liked songs by other artists (score 0.40 each), for a full mix.
    private func favoritesWorld() -> MixWorld {
        var w = MixWorld(now: now)
        for i in 0..<12 { w.library.toggleLike(mixTrack("f\(i)", artist: "o\(i)"), at: now.addingTimeInterval(-300 * day)) }
        return w
    }

    func testFavoritesRanking() {
        var w = favoritesWorld()
        let a = mixTrack("A", artist: "fa"), b = mixTrack("B", artist: "fb")
        w.play(a, times: 5, ago: 30 * day)
        w.play(b, times: 5, ago: 30 * day)
        w.library.toggleLike(a, at: now.addingTimeInterval(-60 * day))
        w.library.createPlaylist(named: "Un", tracks: [a])
        w.library.createPlaylist(named: "Deux", tracks: [a])
        let mix = ids(MixEngine.make(.favorites, w.context, pool: [], seed: 1))
        // Heard and loved lately: both before the likes of ten months ago.
        XCTAssertEqual(mix.prefix(2), ["A", "B"])
    }

    func testFavoritesMonthsHeardBonus() {
        var w = favoritesWorld()
        let spread = mixTrack("spread", artist: "s"), bunched = mixTrack("bunched", artist: "b")
        for month in (1...6).reversed() { w.play(spread, ago: Double(month) * 31 * day) }
        w.play(bunched, times: 6, ago: 40 * day)
        let mix = ids(MixEngine.make(.favorites, w.context, pool: [], seed: 1))
        XCTAssertLessThan(try XCTUnwrap(mix.firstIndex(of: "spread")), try XCTUnwrap(mix.firstIndex(of: "bunched")))
    }

    func testFavoritesIgnoresSourcedPlaylists() {
        var w = favoritesWorld()
        let mine = mixTrack("mine", artist: "m"), deezer = mixTrack("deezer", artist: "d")
        w.play(mine, ago: 40 * day)
        w.play(deezer, ago: 40 * day)
        w.library.createPlaylist(named: "À moi", tracks: [mine])
        w.library.save(CatalogPlaylist(id: "1", title: "Top", curator: nil, trackCount: 1, pictureURL: nil), tracks: [deezer])
        let mix = ids(MixEngine.make(.favorites, w.context, pool: [], seed: 1))
        XCTAssertTrue(mix.contains("mine"))
        XCTAssertFalse(mix.contains("deezer"))
    }

    func testFavoritesPenalisesLastWeek() {
        var w = favoritesWorld()
        let thisWeek = mixTrack("week", artist: "w"), notLately = mixTrack("lately", artist: "l")
        w.play(thisWeek, times: 4, ago: 60 * day)
        w.play(thisWeek, ago: 2 * day)
        w.play(notLately, times: 5, ago: 60 * day)
        w.library.toggleLike(thisWeek, at: now.addingTimeInterval(-100 * day))
        w.library.toggleLike(notLately, at: now.addingTimeInterval(-100 * day))
        let mix = ids(MixEngine.make(.favorites, w.context, pool: [], seed: 1))
        XCTAssertLessThan(try XCTUnwrap(mix.firstIndex(of: "lately")), try XCTUnwrap(mix.firstIndex(of: "week")))
    }

    // MARK: Nouveautés

    private func release(_ id: String, _ kind: Release.Kind, artist: String, tracks count: Int, daysAgo: Double,
                         first: (title: String, duration: TimeInterval)? = nil) -> [MixCandidate] {
        let date = now.addingTimeInterval(-daysAgo * day)
        return (1...count).map { n in
            let special = n == 1 ? first : nil
            let t = mixTrack("\(id)-\(n)", artist: artist, title: special?.title ?? "\(id) song \(n)", release: id,
                             duration: special?.duration ?? 200, number: n)
            return MixCandidate(track: t, releaseDate: date, releaseKind: kind)
        }
    }

    func testFreshPicksPerReleaseKind() throws {
        let w = MixWorld(now: now)
        var rng = SeededGenerator(seed: 5)
        let pool = (release("S1", .single, artist: "sa", tracks: 2, daysAgo: 2)
            + release("E1", .ep, artist: "ea", tracks: 4, daysAgo: 5)
            + release("A1", .album, artist: "aa", tracks: 10, daysAgo: 10, first: ("Intro", 60))
            + release("A2", .compilation, artist: "ab", tracks: 8, daysAgo: 20)).shuffled(using: &rng)
        let mix = try XCTUnwrap(MixEngine.make(.fresh, w.context, pool: pool, seed: 1))
        XCTAssertEqual(mix.tracks.map(\.id), ["S1-1", "E1-1", "E1-2", "A1-2", "A1-3", "A2-1", "A2-2"])
        XCTAssertEqual(mix.inputKey, "A1,A2,E1,S1")
        XCTAssertEqual(mix.title, "Nouveautés")
    }

    func testFreshExcludesThreePlays() throws {
        var w = MixWorld(now: now)
        var pool: [MixCandidate] = []
        for i in 0..<6 { pool += release("S\(i)", .single, artist: "a\(i)", tracks: 1, daysAgo: 3) }
        let heard = release("H", .single, artist: "h", tracks: 1, daysAgo: 3)
        let twice = release("T", .single, artist: "t", tracks: 1, daysAgo: 3)
        w.play(heard[0].track, times: 3)
        w.play(twice[0].track, times: 2)
        let mix = try XCTUnwrap(MixEngine.make(.fresh, w.context, pool: pool + heard + twice, seed: 1))
        XCTAssertFalse(mix.tracks.contains { $0.id == "H-1" })
        XCTAssertTrue(mix.tracks.contains { $0.id == "T-1" })
    }

    func testFreshWidensTo90Days() {
        func dated(_ id: String, _ days: Double, artist: String = "x") -> Release {
            Release(id: id, title: id, artists: [ArtistRef(id: artist, name: artist)], kind: .album,
                    releaseDate: now.addingTimeInterval(-days * day))
        }
        var w = MixWorld(now: now)
        w.settings.hide(ArtistRef(id: "hidden", name: "H"))
        let extra = [dated("hid", 1, artist: "hidden"), Release(id: "nodate", title: "N", artists: []),
                     dated("dir:1", 1), dated("old", 120)]
        func planned(_ releases: [Release]) -> [String] {
            MixEngine.plan(.fresh, w.context, newReleases: releases + extra, seed: 1).sources.compactMap {
                if case .release(let id) = $0 { return id } else { return nil }
            }
        }
        // 3 of the last 45 days: the window widens to 90.
        XCTAssertEqual(Set(planned([dated("a", 5), dated("b", 20), dated("c", 40), dated("d", 60), dated("e", 85)])),
                       ["a", "b", "c", "d", "e"])
        // 4: it does not.
        XCTAssertEqual(Set(planned([dated("a", 5), dated("b", 20), dated("c", 40), dated("f", 44), dated("d", 60)])),
                       ["a", "b", "c", "f"])
        // 12 at most, a followed artist's first.
        w.library.toggleFollow(FollowedArtist(id: "fan", name: "Fan"))
        let many = (0..<20).map { dated("m\($0)", 10) } + [dated("followed", 30, artist: "fan")]
        let plan = MixEngine.plan(.fresh, w.context, newReleases: many, seed: 1)
        XCTAssertEqual(plan.sources.count, 12)
        XCTAssertEqual(plan.requestCount, 24)
        XCTAssertEqual(plan.sources.first, .release("followed"))
        XCTAssertEqual(plan.inputKey.split(separator: ",").count, 12)
    }

    // MARK: Moods

    func testEnergyHasNoCalmAndChillHasNoMetal() throws {
        var w = MixWorld(now: now)
        w.settings.learn(release: "metal", genre: "464")
        w.settings.learn(release: "classic", genre: "98")
        for i in 0..<10 {
            w.play(mixTrack("metal\(i)", artist: "m\(i)", release: "metal"), times: 2, ago: Double(i + 1) * day)
            w.play(mixTrack("classic\(i)", artist: "c\(i)", release: "classic"), times: 2, ago: Double(i + 1) * day)
        }
        for i in 0..<6 { w.play(mixTrack("acoustic\(i)", artist: "u\(i)", title: "Song \(i) (Acoustic)"), ago: Double(i + 1) * day) }
        var pool: [MixCandidate] = []
        for i in 0..<30 {
            pool.append(MixCandidate(track: mixTrack("sport\(i)", artist: "s\(i)"), mood: MoodHint(energy: 0.88, confidence: 0.5)))
            pool.append(MixCandidate(track: mixTrack("calm\(i)", artist: "d\(i)"), mood: MoodHint(energy: 0.25, confidence: 0.5)))
        }
        let c = w.context
        let energy = try XCTUnwrap(MixEngine.make(.energy, c, pool: pool, seed: 1))
        XCTAssertEqual(energy.title, "Énergie")
        XCTAssertEqual(energy.request, PersonalMix.Kind.energy.request)
        XCTAssertFalse(energy.tracks.contains { $0.releaseId == "classic" || $0.title.contains("Acoustic") || $0.id.hasPrefix("calm") })
        XCTAssertTrue(energy.tracks.contains { $0.releaseId == "metal" }, "the listener's own intense tracks first")
        let chill = try XCTUnwrap(MixEngine.make(.chill, c, pool: pool, seed: 1))
        XCTAssertFalse(chill.tracks.contains { $0.releaseId == "metal" || $0.id.hasPrefix("sport") })
        XCTAssertTrue(chill.tracks.contains { $0.title.contains("Acoustic") })
    }

    /// The automatic mood mixes: half known tracks, half discoveries; more
    /// discoveries when too few known tracks fit.
    func testAutomaticMoodMixesAreHalfKnown() throws {
        var w = MixWorld(now: now)
        w.settings.learn(release: "dance", genre: "113")
        for i in 0..<30 { w.play(mixTrack("k\(i)", artist: "k\(i)", release: "dance\(i)"), ago: Double(i + 1) * 3600) }
        for i in 0..<30 { w.settings.learn(release: "dance\(i)", genre: "113") }
        let pool = (0..<40).map { MixCandidate(track: mixTrack("n\($0)", artist: "n\($0)"), mood: MoodHint(energy: 0.88, confidence: 0.5)) }
        let mix = try XCTUnwrap(MixEngine.make(.energy, w.context, pool: pool, seed: 1))
        let known = mix.tracks.filter { $0.id.hasPrefix("k") }.count
        XCTAssertEqual(Double(known) / Double(mix.tracks.count), 0.5, accuracy: 0.1)
        XCTAssertFalse(mix.notes.contains(.fewerKnown))
        // Few known tracks fit: discoveries fill the mix, and say so.
        let few = MixWorld(now: now)
        let filled = try XCTUnwrap(MixEngine.make(.energy, few.context, pool: pool, seed: 1))
        XCTAssertGreaterThanOrEqual(filled.tracks.count, 12)
        XCTAssertTrue(filled.notes.contains(.fewerKnown))
    }

    /// Most listeners' tracks say little more than their genre, and Pop,
    /// Rap or Rock alone fit no mood's window: among their own, the more
    /// intense still make Énergie and the calmer Détente.
    func testMoodMixesUseKnownTracksOfCommonGenres() throws {
        var w = MixWorld(now: now)
        for (name, genre) in [("pop", "132"), ("rap", "116"), ("rock", "152")] {
            for i in 0..<30 {
                w.settings.learn(release: "\(name)\(i)", genre: genre)
                w.play(mixTrack("\(name)-\(i)", artist: "\(name)\(i)", release: "\(name)\(i)"), times: 1 + i % 4,
                       ago: Double(i + 1) * day)
            }
        }
        let upbeat = (0..<40).map { MixCandidate(track: mixTrack("up\($0)", artist: "up\($0)"), mood: MoodHint(energy: 0.88, confidence: 0.5)) }
        let calm = (0..<40).map { MixCandidate(track: mixTrack("calm\($0)", artist: "calm\($0)"), mood: MoodHint(energy: 0.25, confidence: 0.5)) }
        let c = w.context
        let energy = try XCTUnwrap(MixEngine.make(.energy, c, pool: upbeat, seed: 1))
        let chill = try XCTUnwrap(MixEngine.make(.chill, c, pool: calm, seed: 1))
        for mix in [energy, chill] {
            let known = mix.tracks.filter { $0.id.contains("-") }.count
            XCTAssertEqual(Double(known) / Double(mix.tracks.count), 0.5, accuracy: 0.1, mix.title)
            XCTAssertFalse(mix.notes.contains(.fewerKnown), mix.title)
        }
        XCTAssertTrue(energy.tracks.contains { $0.id.hasPrefix("rock-") })
        XCTAssertFalse(energy.tracks.contains { $0.id.hasPrefix("pop-") }, "the calmer of their own stay out of Énergie")
        XCTAssertTrue(chill.tracks.contains { $0.id.hasPrefix("pop-") })
        XCTAssertFalse(chill.tracks.contains { $0.id.hasPrefix("rock-") }, "the more intense stay out of Détente")

        // A library all of one genre has nothing to rank by…
        var pop = MixWorld(now: now)
        for i in 0..<30 {
            pop.settings.learn(release: "pop\(i)", genre: "132")
            pop.play(mixTrack("pop-\(i)", artist: "pop\(i)", release: "pop\(i)"), ago: Double(i + 1) * day)
        }
        let flat = try XCTUnwrap(MixEngine.make(.energy, pop.context, pool: upbeat, seed: 1))
        XCTAssertFalse(flat.tracks.contains { $0.id.hasPrefix("pop-") })
        XCTAssertTrue(flat.notes.contains(.fewerKnown))
        // …but an artist the energy radio plays lends it their other tracks.
        let played = (0..<5).map { MixCandidate(track: mixTrack("hit\($0)", artist: "pop\($0)", title: "Hit \($0)"),
                                                mood: MoodHint(energy: 0.88, confidence: 0.5)) }
        let lent = try XCTUnwrap(MixEngine.make(.energy, pop.context, pool: upbeat + played, seed: 1))
        let known = Set(lent.tracks.map(\.id).filter { $0.hasPrefix("pop-") })
        XCTAssertEqual(known, Set((0..<5).map { "pop-\($0)" }))
    }

    /// The calmer half of what someone plays is not calm when it is all
    /// upbeat: an Electro and Rap listener's Electro ranks below their Rap,
    /// yet stays out of Détente.
    func testDetenteKeepsUpbeatGenresOut() throws {
        var w = MixWorld(now: now)
        for (name, genre) in [("electro", "106"), ("rap", "116")] {
            for i in 0..<20 {
                w.settings.learn(release: "\(name)\(i)", genre: genre)
                w.play(mixTrack("\(name)-\(i)", artist: "\(name)\(i)", release: "\(name)\(i)"), times: 1 + i % 3,
                       ago: Double(i + 1) * day)
            }
        }
        let calm = (0..<40).map { MixCandidate(track: mixTrack("calm\($0)", artist: "calm\($0)"), mood: MoodHint(energy: 0.25, confidence: 0.5)) }
        let chill = try XCTUnwrap(MixEngine.make(.chill, w.context, pool: calm, seed: 1))
        XCTAssertFalse(chill.tracks.contains { $0.id.contains("-") }, "Electro leans up, even below Rap")
        XCTAssertTrue(chill.notes.contains(.fewerKnown))
        XCTAssertGreaterThanOrEqual(chill.tracks.count, 12)
        // Énergie, the other way, still takes their Rap.
        let upbeat = (0..<40).map { MixCandidate(track: mixTrack("up\($0)", artist: "up\($0)"), mood: MoodHint(energy: 0.88, confidence: 0.5)) }
        let energy = try XCTUnwrap(MixEngine.make(.energy, w.context, pool: upbeat, seed: 1))
        XCTAssertTrue(energy.tracks.contains { $0.id.hasPrefix("rap-") })
    }

    func testOpenMoodMixesLeanToTheListenersTaste() throws {
        var w = MixWorld(now: now)
        // Someone who plays one Electro artist.
        w.settings.learn(release: "own", genre: "106")
        for i in 0..<12 { w.play(mixTrack("own\(i)", artist: "top", release: "own"), times: 2, ago: Double(i + 1) * day) }
        let upbeat = MoodHint(energy: 0.88, confidence: 0.5)
        // Mood radios: hits nothing ties to them, and one track each of ten
        // artists their artist's radio also plays.
        let hits = (0..<40).map { MixCandidate(track: mixTrack("hit\($0)", artist: "h\($0)"), mood: upbeat) }
        let lent = (0..<10).map { MixCandidate(track: mixTrack("lent\($0)", artist: "n\($0)"), mood: upbeat) }
        let calm = (0..<40).map { MixCandidate(track: mixTrack("calm\($0)", artist: "c\($0)"), mood: MoodHint(energy: 0.25, confidence: 0.5)) }
        // Their artist's radio: similar artists, Electro, nothing said about the mood.
        for i in 0..<20 { w.settings.learn(release: "near\(i)", genre: "106") }
        let near = (0..<20).map { MixCandidate(track: mixTrack("near\($0)", artist: "n\($0)", release: "near\($0)"), radioOf: "top") }
        let c = w.context

        let plan = MixEngine.plan(.energy, c, newReleases: [], seed: 1)
        XCTAssertTrue(plan.sources.contains(.genreChart("106")), "their usual style")
        XCTAssertTrue(plan.sources.contains { if case .artistRadio(let a) = $0 { return a.id == "top" } else { return false } })
        XCTAssertLessThanOrEqual(plan.requestCount + MixEngine.genreLookupLimit, MixEngine.requestBudget)

        let energy = try XCTUnwrap(MixEngine.make(.energy, c, pool: hits + lent + near, seed: 1))
        XCTAssertTrue(energy.tracks.contains { $0.id.hasPrefix("own") }, "their own Electro, though all they play is Electro")
        // A genre alone never lets a new track in: Deezer files trip-hop under Electro.
        XCTAssertFalse(energy.tracks.contains { t in (10..<20).contains { t.id == "near\($0)" } })

        // Lent the mood by their artist, tracks near their taste are far
        // likelier to make it (a short mix, so that not most of all gets in).
        var nearIn = 0, hitsIn = 0
        let short = MixRequest(mood: .energy, familiarity: .discover, minutes: 30)
        for seed in UInt64(1)...12 {
            let mix = try XCTUnwrap(MixEngine.make(short, c, pool: hits + lent + near, seed: seed))
            XCTAssertFalse(mix.tracks.contains { t in (10..<20).contains { t.id == "near\($0)" } })
            nearIn += mix.tracks.filter { t in (0..<10).contains { t.id == "near\($0)" } }.count
            hitsIn += mix.tracks.filter { $0.id.hasPrefix("hit") }.count
        }
        XCTAssertGreaterThan(Double(nearIn) / 10, 1.5 * Double(hitsIn) / 40, "\(nearIn) near, \(hitsIn) hits")

        let chill = try XCTUnwrap(MixEngine.make(.chill, c, pool: calm + near, seed: 1))
        XCTAssertFalse(chill.tracks.contains { $0.id.hasPrefix("near") || $0.id.hasPrefix("own") }, "Electro leans up")
        // Names come trimmed.
        let spaced = Track(id: "s", title: "S", artists: [ArtistRef(id: "l", name: "L2B ")], duration: 200)
        XCTAssertEqual(MixEngine.leadArtists([spaced, spaced]), ["L2B"])
    }

    func testFamiliarityQuotas() throws {
        var w = MixWorld(now: now)
        for i in 0..<40 { w.play(mixTrack("k\(i)", artist: "k\(i)"), ago: Double(i + 1) * day) }
        let pool = (0..<40).map { MixCandidate(track: mixTrack("n\($0)", artist: "n\($0)")) }
        let c = w.context
        func share(_ f: MixRequest.Familiarity) throws -> Double {
            let mix = try XCTUnwrap(MixEngine.make(MixRequest(familiarity: f), c, pool: pool, seed: 9))
            return Double(mix.tracks.filter { $0.id.hasPrefix("k") }.count) / Double(mix.tracks.count)
        }
        XCTAssertGreaterThanOrEqual(try share(.known), 0.8)
        XCTAssertLessThanOrEqual(try share(.discover), 0.25)
        let mixed = try share(.mixed)
        XCTAssertTrue((0.4...0.6).contains(mixed), "\(mixed)")
    }

    func testStyleFilterAndWidenedNote() throws {
        var w = MixWorld(now: now)
        w.settings.learn(release: "pop", genre: "132")
        w.genreNames = ["129": "Jazz"]
        let chill = MoodHint(energy: 0.25, confidence: 0.5)
        let jazz = (0..<3).map { MixCandidate(track: mixTrack("jazz\($0)", artist: "j\($0)"), genre: "129") }
        let unknown = (0..<10).map { MixCandidate(track: mixTrack("radio\($0)", artist: "u\($0)"), mood: chill) }
        let pop = (0..<10).map { MixCandidate(track: mixTrack("pop\($0)", artist: "p\($0)", release: "pop"), mood: chill) }
        let r = MixRequest(mood: .chill, genres: ["129"])
        let widened = try XCTUnwrap(MixEngine.make(r, w.context, pool: jazz + unknown + pop, seed: 1))
        XCTAssertTrue(widened.notes.contains(.widenedStyles))
        XCTAssertFalse(widened.tracks.contains { $0.id.hasPrefix("pop") }, "a known other style never comes in")
        XCTAssertEqual(widened.title, "Détente · Jazz")

        let moreJazz = (0..<10).map { MixCandidate(track: mixTrack("jazz\($0)", artist: "j\($0)"), genre: "129") }
        let strict = try XCTUnwrap(MixEngine.make(r, w.context, pool: moreJazz + unknown + pop, seed: 1))
        XCTAssertFalse(strict.notes.contains(.widenedStyles))
        XCTAssertTrue(strict.tracks.allSatisfy { $0.id.hasPrefix("jazz") })
        // Without a mood there is nothing to widen with: nothing rather than off-style tracks.
        XCTAssertNil(MixEngine.make(MixRequest(genres: ["129"]), w.context, pool: jazz + unknown + pop, seed: 1))
    }

    func testArcs() throws {
        let w = MixWorld(now: now)
        /// Energy rank of each track in the mix, 0…1, by its radio's energy.
        func percentiles(_ mix: GeneratedMix, _ energy: [String: Double]) -> [Double] {
            let sorted = mix.tracks.map(\.id).sorted { energy[$0]! < energy[$1]! }
            return mix.tracks.map { Double(sorted.firstIndex(of: $0.id)!) / Double(mix.tracks.count - 1) }
        }
        func quarters(_ p: [Double]) -> (first: Double, last: Double) {
            let q = max(1, p.count / 4)
            return (p.prefix(q).reduce(0, +) / Double(q), p.suffix(q).reduce(0, +) / Double(q))
        }
        for familiarity in [MixRequest.Familiarity.discover, .mixed] {
            var energy: [String: Double] = [:]
            let upbeat = (0..<40).map { i -> MixCandidate in
                energy["u\(i)"] = 0.70 + 0.3 * Double(i) / 39
                return MixCandidate(track: mixTrack("u\(i)", artist: "a\(i)"), mood: MoodHint(energy: energy["u\(i)"]!, confidence: 0.5))
            }
            let rising = try XCTUnwrap(MixEngine.make(MixRequest(mood: .energy, familiarity: familiarity), w.context, pool: upbeat, seed: 4))
            let r = quarters(percentiles(rising, energy))
            XCTAssertLessThan(r.first, r.last, "energy rises")

            let calm = (0..<40).map { i -> MixCandidate in
                energy["c\(i)"] = 0.35 * Double(i) / 39
                return MixCandidate(track: mixTrack("c\(i)", artist: "b\(i)"), mood: MoodHint(energy: energy["c\(i)"]!, confidence: 0.5))
            }
            let falling = try XCTUnwrap(MixEngine.make(MixRequest(mood: .chill, familiarity: familiarity), w.context, pool: calm, seed: 4))
            let f = quarters(percentiles(falling, energy))
            XCTAssertLessThanOrEqual(f.last - f.first, 0.2, "chill winds down")
            XCTAssertLessThan(f.last, f.first)
        }
    }

    /// Known tempos keep neighbours close in tempo along the curve, with
    /// the same tracks: tempos order a mix, they do not choose it.
    func testTemposSmoothAnArc() throws {
        let w = MixWorld(now: now)
        let pool = (0..<40).map { i in
            MixCandidate(track: mixTrack("u\(i)", artist: "a\(i)"), mood: MoodHint(energy: 0.70 + 0.3 * Double(i) / 39, confidence: 0.5))
        }
        let r = MixRequest(mood: .energy, familiarity: .discover)
        let plain = try XCTUnwrap(MixEngine.make(r, w.context, pool: pool, seed: 4))
        var c = w.context
        // Two tempo families, alternating along the energy ranks.
        for i in 0..<40 { c.tempos["u\(i)"] = TrackTempo(deezerBPM: i % 2 == 0 ? 90 : 128) }
        let smooth = try XCTUnwrap(MixEngine.make(r, c, pool: pool, seed: 4))
        XCTAssertEqual(Set(smooth.tracks.map(\.id)), Set(plain.tracks.map(\.id)))
        func jumps(_ mix: GeneratedMix) -> Int {
            let bpm = mix.tracks.map { c.tempos[$0.id]!.deezerBPM! }
            return zip(bpm, bpm.dropFirst()).filter { FlowOrder.tempoGap($0, $1) > log2(1.08) }.count
        }
        XCTAssertLessThan(jumps(smooth), jumps(plain) / 2, "\(jumps(smooth)) against \(jumps(plain))")
        // The energy still rises.
        let energy = smooth.tracks.map { Int($0.id.dropFirst())! }
        let q = energy.count / 4
        XCTAssertLessThan(energy.prefix(q).reduce(0, +), energy.suffix(q).reduce(0, +))
    }

    /// Keys that go together follow each other along the curve, with the same tracks.
    func testKeysSmoothAnArc() throws {
        let w = MixWorld(now: now)
        let pool = (0..<40).map { i in
            MixCandidate(track: mixTrack("u\(i)", artist: "a\(i)"), mood: MoodHint(energy: 0.70 + 0.3 * Double(i) / 39, confidence: 0.5))
        }
        let r = MixRequest(mood: .energy, familiarity: .discover)
        var c = w.context
        for i in 0..<40 { c.tempos["u\(i)"] = TrackTempo(deezerBPM: 150) }
        let plain = try XCTUnwrap(MixEngine.make(r, c, pool: pool, seed: 4))
        // Two keys as far apart as can be, alternating along the energy ranks.
        for i in 0..<40 { c.tempos["u\(i)"]?.key = TrackKey(key: DJKey(tonic: i % 2 == 0 ? 0 : 6, minor: true), trust: 0.9, seconds: 30) }
        let smooth = try XCTUnwrap(MixEngine.make(r, c, pool: pool, seed: 4))
        XCTAssertEqual(Set(smooth.tracks.map(\.id)), Set(plain.tracks.map(\.id)))
        func clashes(_ mix: GeneratedMix) -> Int {
            let keys = mix.tracks.map { Int($0.id.dropFirst())! % 2 }
            return zip(keys, keys.dropFirst()).filter { $0 != $1 }.count
        }
        XCTAssertLessThan(clashes(smooth), clashes(plain) * 2 / 3, "\(clashes(smooth)) against \(clashes(plain))")
        let energy = smooth.tracks.map { Int($0.id.dropFirst())! }, q = energy.count / 4
        XCTAssertLessThan(energy.prefix(q).reduce(0, +), energy.suffix(q).reduce(0, +))
    }

    func testNormalizeKeepsTheTempo() {
        let t = mixTrack("1")
        var pick = MixEngine.Pick(song: MixEngine.Song(key: "k", track: t, ids: ["1", "2"]), track: t, score: 2)
        pick.setTempo(["2": TrackTempo(deezerBPM: 124), "1": TrackTempo(sound: TrackSound(bpm: 126, pulse: 0.8, loudnessDB: -10,
                                                                                         bassDB: -10, onsetRate: 4))],
                      ids: ["1", "2"])
        (pick.musicKey, pick.keyTrust) = (DJKey(tonic: 5, minor: true), 0.6)
        var picks = [pick]
        MixEngine.normalize(&picks)
        XCTAssertEqual(picks[0].score, 1)
        XCTAssertEqual(picks[0].bpm, 126, "the best trusted copy")
        XCTAssertEqual(picks[0].tempoTrust, 1)
        XCTAssertEqual(picks[0].musicKey, DJKey(tonic: 5, minor: true))
        XCTAssertEqual(picks[0].keyTrust, 0.6)
    }

    func testHookIsFamiliar() throws {
        var w = MixWorld(now: now)
        // Four artists the listener picked (affinity 1), never heard; ten heard once.
        for i in 0..<4 { w.settings.toggle(artist: ArtistRef(id: "R\(i)", name: "R\(i)")) }
        for i in 0..<10 { w.play(mixTrack("f\(i)", artist: "F\(i)"), ago: day) }
        let pool = (0..<4).map { MixCandidate(track: mixTrack("r\($0)", artist: "R\($0)"), radioOf: "R\($0)") }
        let c = w.context
        let mixed = try XCTUnwrap(MixEngine.make(MixRequest(), c, pool: pool, seed: 2))
        XCTAssertTrue(mixed.tracks[0].id.hasPrefix("f"), "the opening track is one the listener knows")
        XCTAssertTrue(mixed.tracks.contains { $0.id.hasPrefix("r") })
        let discover = try XCTUnwrap(MixEngine.make(MixRequest(familiarity: .discover), c, pool: pool, seed: 2))
        XCTAssertTrue(discover.tracks[0].id.hasPrefix("r"), "no known opening when discovering")
    }

    func testArtistSpacing() throws {
        var w = MixWorld(now: now)
        for i in 0..<4 {
            w.library.toggleLike(mixTrack("a\(i)", artist: "A"), at: now.addingTimeInterval(-300 * day))
            w.library.toggleLike(mixTrack("b\(i)", artist: "B"), at: now.addingTimeInterval(-300 * day))
        }
        for i in 0..<6 { w.library.toggleLike(mixTrack("o\(i)", artist: "O\(i)"), at: now.addingTimeInterval(-300 * day)) }
        let mix = try XCTUnwrap(MixEngine.make(.favorites, w.context, pool: [], seed: 1))
        XCTAssertEqual(mix.tracks.count, 14)
        let artists = mix.tracks.map { $0.artists[0].id }
        for i in 1..<artists.count { XCTAssertNotEqual(artists[i], artists[i - 1], "\(artists)") }
        XCTAssertEqual(Array(mix.leadArtists.prefix(2)).sorted(), ["Artist A", "Artist B"])
    }

    func testRegenerateAvoidsPreviousDraw() throws {
        let w = MixWorld(now: now)
        let pool = (0..<60).map { MixCandidate(track: mixTrack("c\($0)", artist: "n\($0)")) }
        let r = MixRequest(familiarity: .discover)
        let first = try XCTUnwrap(MixEngine.make(r, w.context, pool: pool, seed: r.seed(reroll: 0)))
        let again = try XCTUnwrap(MixEngine.make(r, w.context, pool: pool, seed: r.seed(reroll: 1)))
        let avoiding = try XCTUnwrap(MixEngine.make(r, w.context, pool: pool, seed: r.seed(reroll: 1),
                                                    avoid: Set(first.tracks.map(songKey))))
        let before = Set(first.tracks.map(\.id))
        let overlapAgain = again.tracks.filter { before.contains($0.id) }.count
        let overlapAvoiding = avoiding.tracks.filter { before.contains($0.id) }.count
        XCTAssertLessThan(overlapAvoiding, overlapAgain)
        XCTAssertLessThanOrEqual(overlapAvoiding, 2)
    }

    // MARK: Plans

    func testPlanBudgets() {
        var w = MixWorld(now: now)
        w.play(mixTrack("t1", artist: "top1"), times: 3)
        w.play(mixTrack("t2", artist: "top2"), times: 2)
        w.related["x"] = [ArtistSummary(id: "near1", name: "N1"), ArtistSummary(id: "near2", name: "N2")]
        w.related["top1"] = [ArtistSummary(id: "near2", name: "N2")]
        let c = w.context
        XCTAssertEqual(MixEngine.plan(.onRepeat, c, newReleases: [], seed: 1), MixFetchPlan())
        XCTAssertEqual(MixEngine.plan(.favorites, c, newReleases: [], seed: 1), MixFetchPlan())

        let recommended = (0..<5).map { ArtistSummary(id: "rec\($0)", name: "Rec \($0)") }
        let x = ArtistRef(id: "x", name: "X")
        var worst = 0
        for mood in [nil] + MixRequest.Mood.allCases.map(Optional.some) {
            for genres in [[], ["129"], ["129", "132", "152"], ["129", "132", "152", "116"]] {
                for familiarity in MixRequest.Familiarity.allCases {
                    for artist in [nil, x] {
                        let r = MixRequest(mood: mood, genres: genres, familiarity: familiarity, artist: artist)
                        let plan = MixEngine.plan(r, c, recommended: recommended, seed: 5)
                        worst = max(worst, plan.requestCount)
                        XCTAssertLessThanOrEqual(plan.requestCount + MixEngine.genreLookupLimit, MixEngine.requestBudget)
                        let radios = plan.sources.filter { if case .moodRadio = $0 { return true } else { return false } }
                        XCTAssertEqual(radios.isEmpty, mood == nil, "mood radios only with a mood")
                    }
                }
            }
        }
        XCTAssertEqual(worst, 7)

        // Around an artist: its radio and similar artists', those the listener likes first.
        let around = MixEngine.plan(MixRequest(artist: x), c, recommended: recommended, seed: 1)
        XCTAssertEqual(around.sources, [.artistRadio(x), .artistRadio(ArtistRef(id: "near2", name: "N2")),
                                        .artistRadio(ArtistRef(id: "near1", name: "N1"))])
        // Discovering with nothing chosen: recommended artists and the listener's top ones.
        let open = MixEngine.plan(MixRequest(familiarity: .discover), c, recommended: recommended, seed: 1)
        XCTAssertEqual(open.sources.map { if case .artistRadio(let a) = $0 { return a.id } else { return "" } },
                       ["rec0", "rec1", "rec2", "rec3", "top2", "top1"])
        // Known tracks with nothing chosen: no request at all.
        XCTAssertTrue(MixEngine.plan(MixRequest(familiarity: .known), c, recommended: recommended, seed: 1).sources.isEmpty)
        // The automatic mood mixes: two mood radios and the listener's top artists' radios.
        let energy = MixEngine.plan(.energy, c, newReleases: [], seed: 1)
        XCTAssertEqual(energy.sources.filter { if case .moodRadio = $0 { return true } else { return false } }.count, 2)
        XCTAssertEqual(energy.sources.compactMap { if case .artistRadio(let a) = $0 { return a.id } else { return nil } },
                       ["top2", "top1"])

        // The seed rotates the radios.
        var pairs = Set<[String]>()
        for seed in UInt64(0)..<8 {
            let plan = MixEngine.plan(.chill, c, newReleases: [], seed: seed)
            pairs.insert(plan.sources.compactMap { if case .moodRadio(let id, _) = $0 { return id } else { return nil } })
        }
        XCTAssertEqual(pairs.count, 4)
        XCTAssertFalse(MixRequest.Mood.allCases.flatMap { MoodSources.radios(for: $0) }.contains { $0.id == "44784" })
    }

    func testGenreLookupsAskForUnknownRadioReleases() {
        var w = MixWorld(now: now)
        w.settings.learn(release: "known", genre: "132")
        w.settings.learn(release: "none", genre: nil)
        w.settings.toggle(artist: ArtistRef(id: "fav", name: "Fav"))
        let hint = MoodHint(energy: 0.5, confidence: 0.5)
        var pool = [
            MixCandidate(track: mixTrack("1", artist: "z", release: "known"), mood: hint),
            MixCandidate(track: mixTrack("2", artist: "z", release: "none"), mood: hint),
            MixCandidate(track: mixTrack("3", artist: "z", release: "chart"), genre: "116"),
            MixCandidate(track: mixTrack("4", artist: "z", release: "plain")),
            MixCandidate(track: mixTrack("5", artist: "z", release: "dir:1"), mood: hint),
            MixCandidate(track: mixTrack("6", artist: "fav", release: "liked"), radioOf: "fav"),
        ]
        pool += (0..<20).map { MixCandidate(track: mixTrack("r\($0)", artist: "y\($0)", release: "u\($0)"), mood: hint) }
        let lookups = MixEngine.genreLookups(pool, w.context)
        XCTAssertEqual(lookups.count, MixEngine.genreLookupLimit)
        XCTAssertEqual(lookups.first, "liked", "the listener's artists first")
        XCTAssertTrue(Set(lookups).isDisjoint(with: ["known", "none", "chart", "plain", "dir:1"]))
    }

    // MARK: Titles

    func testRequestTitleAndSummary() throws {
        let names = ["129": "Jazz", "169": "Soul & Funk", "153": "Blues"]
        let name: (String) -> String? = { names[$0] }
        let x = ArtistRef(id: "27", name: "Daft Punk")
        XCTAssertEqual(MixRequest(mood: .chill, genres: ["129", "169"]).title(genreName: name), "Détente · Jazz")
        XCTAssertEqual(MixRequest(mood: .chill).title(genreName: name), "Détente")
        XCTAssertEqual(MixRequest(genres: ["129", "169"]).title(genreName: name), "Jazz, Soul & Funk")
        XCTAssertEqual(MixRequest(mood: .chill, artist: x).title(genreName: name), "Détente · autour de Daft Punk")
        XCTAssertEqual(MixRequest(artist: x).title(genreName: name), "Autour de Daft Punk")
        XCTAssertEqual(MixRequest().title(genreName: name), "Mix du moment")
        XCTAssertEqual(MixRequest(genres: ["999"]).title(genreName: name), "Mix du moment")

        XCTAssertEqual(MixRequest(mood: .chill, genres: ["129", "169"]).summary(genreName: name),
                       "Un mix détente plutôt Jazz et Soul & Funk, entre valeurs sûres et découvertes, pendant 1 heure.")
        XCTAssertEqual(MixRequest(familiarity: .known, minutes: 30).summary(genreName: name),
                       "Un mix d'après vos goûts, avec vos valeurs sûres, pendant 30 minutes.")
        XCTAssertEqual(MixRequest(mood: .focus, genres: ["129", "169", "153"], familiarity: .discover, minutes: 120)
                        .summary(genreName: name),
                       "Un mix pour se concentrer plutôt Jazz, Soul & Funk et Blues, plein de découvertes, pendant 2 heures.")
        XCTAssertEqual(MixRequest(mood: .party, artist: x).summary(genreName: name),
                       "Un mix pour une soirée autour de Daft Punk, entre valeurs sûres et découvertes, pendant 1 heure.")
        XCTAssertEqual(PersonalMix.Kind.energy.request?.summary(genreName: name),
                       "Un mix énergique, entre valeurs sûres et découvertes, pendant 1 h 40.")
        XCTAssertEqual(PersonalMix.Kind.chill.request?.familiarity, .mixed)

        // Read leniently: a mood from a later build loses only the mood.
        let decoded = try JSONDecoder().decode(MixRequest.self, from: Data(#"{"mood":"rave","minutes":30,"genres":["129"]}"#.utf8))
        XCTAssertEqual(decoded, MixRequest(genres: ["129"], minutes: 30))
        let roundTrip = MixRequest(mood: .melancholy, genres: ["52"], familiarity: .discover, minutes: 120, artist: x, noExplicit: true)
        XCTAssertEqual(try JSONDecoder().decode(MixRequest.self, from: JSONEncoder().encode(roundTrip)), roundTrip)
    }
}
