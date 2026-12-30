import XCTest
@testable import EchoKit

/// Mixes that change from one day to the next, and leave out what the
/// listener gives up on or finds too soft.
final class MixRotationTests: XCTestCase {
    private let now = MixWorld.date(2026, 12, 13)
    private let day: TimeInterval = 24 * 3600

    private func keys(_ mix: GeneratedMix?) -> Set<String> { Set((mix?.tracks ?? []).map(songKey)) }

    func testOnRepeatChangesDayAfterDay() throws {
        var w = MixWorld(now: now)
        // 30 songs on repeat, 40 liked ones by the same artists.
        for i in 0..<30 { w.play(mixTrack("p\(i)", artist: "a\(i % 15)"), times: 2 + i % 4, ago: Double(1 + i % 6) * day) }
        for i in 0..<40 { w.library.toggleLike(mixTrack("l\(i)", artist: "a\(i % 15)"), at: now.addingTimeInterval(-40 * day)) }
        var cache = MixCache()
        var before = Set<String>()
        var openers: [String] = []
        for d in 0..<4 {
            w.shown = cache.shownAgo("onRepeat")
            let mix = try XCTUnwrap(MixEngine.make(.onRepeat, w.context, pool: [], seed: UInt64(d)))
            XCTAssertGreaterThanOrEqual(mix.tracks.count, 20)
            if d > 0 { XCTAssertLessThanOrEqual(keys(mix).intersection(before).count, 8, "day \(d)") }
            openers.append(contentsOf: mix.tracks.prefix(4).map(songKey))
            before = keys(mix)
            cache.note(Array(before), for: "onRepeat")
        }
        XCTAssertGreaterThan(Set(openers).count, 8, "not the same ones first every day")
    }

    func testOnRepeatSurvivesTheNewMonth() {
        var w = MixWorld(now: MixWorld.date(2027, 1, 2))
        for i in 0..<10 { w.play(mixTrack("p\(i)", artist: "a\(i)"), times: 2, ago: 6 * day) }
        XCTAssertEqual(MixEngine.make(.onRepeat, w.context, pool: [], seed: 1)?.tracks.count, 10)
    }

    func testRepeatsComeBackRatherThanAShortMix() throws {
        var w = MixWorld(now: now)
        for i in 0..<9 { w.play(mixTrack("p\(i)", artist: "a\(i)"), times: 3) }
        w.shown = Dictionary(uniqueKeysWithValues: (0..<9).map { (songKey(mixTrack("p\($0)", artist: "a\($0)")), [1]) })
        XCTAssertGreaterThanOrEqual(MixEngine.make(.onRepeat, w.context, pool: [], seed: 1)?.tracks.count ?? 0, 8)
    }

    func testSongsGivenUpOnStayOut() throws {
        var w = MixWorld(now: now)
        for i in 0..<10 { w.play(mixTrack("p\(i)", artist: "a\(i)"), times: 3, ago: 2 * day) }
        let left = mixTrack("left", artist: "x"), whole = mixTrack("whole", artist: "y")
        w.play(left, times: 3, ago: 2 * day)
        w.play(whole, times: 3, ago: 2 * day)
        w.stats.heard(left, seconds: 3 * 40, at: now.addingTimeInterval(-2 * day), calendar: MixWorld.calendar)
        w.stats.heard(whole, seconds: 3 * 190, at: now.addingTimeInterval(-2 * day), calendar: MixWorld.calendar)
        let mix = keys(MixEngine.make(.onRepeat, w.context, pool: [], seed: 1))
        XCTAssertFalse(mix.contains(songKey(left)))
        XCTAssertTrue(mix.contains(songKey(whole)))
        // Their artist is no favourite either.
        let artists = w.context.profile.artists.map(\.item.id)
        XCTAssertFalse(artists.contains("x"))
        XCTAssertTrue(artists.contains("y"))

        // From before seconds were counted: the next play started at once.
        let skipped = mixTrack("skipped", artist: "z")
        for i in 0..<2 {
            let at = now.addingTimeInterval(-Double(3 + i) * day)
            w.library.recordPlay(skipped, at: at)
            w.library.recordPlay(whole, at: at.addingTimeInterval(20))
        }
        XCTAssertFalse(keys(MixEngine.make(.onRepeat, w.context, pool: [], seed: 1)).contains(songKey(skipped)))

        // The song playing now is heard in part, not given up on.
        w.play(left, ago: 60)
        XCTAssertTrue(keys(MixEngine.make(.onRepeat, w.context, pool: [], seed: 1)).contains(songKey(left)))
    }

    /// A listener of loud songs, and a pool half loud, half soft.
    private func soundWorld() -> (MixWorld, [MixCandidate]) {
        var w = MixWorld(now: now)
        for i in 0..<20 {
            let t = mixTrack("\(100 + i)", artist: "a\(i)")
            w.play(t, times: 2, ago: 3 * day)
            w.stats.heard(t, seconds: 380, at: now.addingTimeInterval(-3 * day), calendar: MixWorld.calendar)
            w.tempos[t.id] = TrackTempo(deezerGain: -5 - Double(i % 4), deezerCheckedAt: now)
        }
        let pool = (0..<80).map { i -> MixCandidate in
            let t = mixTrack("\(1000 + i)", artist: "n\(i)")
            w.tempos[t.id] = TrackTempo(deezerGain: i % 2 == 0 ? -6 : -12, deezerCheckedAt: now)
            return MixCandidate(track: t)
        }
        return (w, pool)
    }

    func testSoftTracksAreLeftOutUnlessAskedFor() throws {
        let (w, pool) = soundWorld()
        XCTAssertEqual(try XCTUnwrap(SoundTaste(w.context)).floor, -8)
        func soft(_ mix: GeneratedMix?) throws -> Double {
            let mix = try XCTUnwrap(mix)
            return Double(mix.tracks.count { w.tempos[$0.id]?.deezerGain == -12 }) / Double(mix.tracks.count)
        }
        XCTAssertLessThan(try soft(MixEngine.make(.discover, w.context, pool: pool, seed: 1)), 0.1)
        XCTAssertLessThan(try soft(MixEngine.make(MixRequest(familiarity: .discover), w.context, pool: pool, seed: 1)), 0.1)
        XCTAssertTrue(SoundTaste.applies(to: MixRequest(mood: .energy, genres: ["106.hard-techno"])))
        for r in [MixRequest(mood: .chill), MixRequest(genres: ["129"]), MixRequest(artist: ArtistRef(id: "x", name: "X"))] {
            XCTAssertFalse(SoundTaste.applies(to: r))
        }
    }

    /// As loud as what they hear, but at 122 BPM for someone who hears 150.
    func testSlowTracksAreLeftOutUnlessAskedFor() throws {
        var (w, pool) = soundWorld()
        for id in w.stats.tracks.keys { w.tempos[id]?.sound = sound(150) }
        for (i, c) in pool.enumerated() {
            w.tempos[c.track.id] = TrackTempo(deezerGain: -6, deezerCheckedAt: w.now, sound: sound(i % 2 == 0 ? 152 : 122))
        }
        let taste = try XCTUnwrap(SoundTaste(w.context))
        XCTAssertEqual(taste.tempos, 150...150)
        XCTAssertEqual(taste.cost(pace: 147), 0)
        XCTAssertEqual(taste.cost(pace: nil), 0)
        XCTAssertGreaterThan(taste.cost(pace: 122), 0.25)
        XCTAssertLessThan(taste.cost(pace: 184), taste.cost(pace: 122))
        func slow(_ mix: GeneratedMix?) throws -> Double {
            let mix = try XCTUnwrap(mix)
            return Double(mix.tracks.count { w.tempos[$0.id]?.sound?.bpm == 122 }) / Double(mix.tracks.count)
        }
        XCTAssertLessThan(try slow(MixEngine.make(.discover, w.context, pool: pool, seed: 1)), 0.1)
        // Only those nothing tells the tempo of are listened to.
        let mix = try XCTUnwrap(MixEngine.make(.discover, w.context, pool: pool, seed: 1))
        XCTAssertEqual(SoundTaste.excerpts(of: mix, MixRequest(), w.context), [])
        w.tempos[mix.tracks[0].id]?.sound = nil
        XCTAssertEqual(SoundTaste.excerpts(of: mix, MixRequest(), w.context), [mix.tracks[0].id])
        XCTAssertEqual(SoundTaste.excerpts(of: mix, MixRequest(mood: .chill), w.context), [])
        w.tempos[mix.tracks[0].id]?.excerptCheckedAt = now
        XCTAssertEqual(SoundTaste.excerpts(of: mix, MixRequest(), w.context), [], "asked once")
    }

    private func sound(_ bpm: Double) -> TrackSound {
        TrackSound(bpm: bpm, pulse: 0.6, loudnessDB: -9, bassDB: -12, onsetRate: 5)
    }

    func testLevelsAskedForAMix() throws {
        var (w, pool) = soundWorld()
        let mix = try XCTUnwrap(MixEngine.make(.discover, w.context, pool: pool, seed: 1))
        XCTAssertEqual(SoundTaste.lookups(of: mix, MixRequest(), w.context), [])
        w.tempos[mix.tracks[0].id] = nil
        XCTAssertEqual(SoundTaste.lookups(of: mix, MixRequest(), w.context), [mix.tracks[0].id])
        XCTAssertEqual(SoundTaste.lookups(of: mix, MixRequest(mood: .chill), w.context), [])
        w.tempos["100"] = nil
        XCTAssertEqual(SoundTaste.lookups(w.context), ["100"])
        // Too few songs of known level: nothing to judge by.
        w.tempos = [:]
        XCTAssertNil(SoundTaste(w.context))
        XCTAssertEqual(SoundTaste.lookups(of: mix, MixRequest(), w.context), [])
    }

    func testAMoodAloneStartsFromTheListenersStyles() throws {
        let schranz = try XCTUnwrap(SubStyle.of("106.schranz"))
        var w = MixWorld(now: now)
        for a in schranz.artists.prefix(6) {
            w.play(Track(id: "t\(a.id)", title: "Song \(a.id)", artists: [a], duration: 200), times: 3)
        }
        for mood in MixRequest.Mood.allCases {
            let plan = MixEngine.plan(MixRequest(mood: mood), w.context, recommended: [], seed: 1)
            XCTAssertFalse(plan.sources.contains { if case .moodRadio = $0 { return true } else { return false } }, "\(mood)")
            XCTAssertLessThanOrEqual(plan.requestCount + MixEngine.genreLookupLimit, MixEngine.requestBudget)
        }
        // The same request gives another mix the next day.
        let r = MixRequest(mood: .energy)
        XCTAssertNotEqual(r.seed(day: "2026-12-13", reroll: 0), r.seed(day: "2026-12-14", reroll: 0))
    }
}
