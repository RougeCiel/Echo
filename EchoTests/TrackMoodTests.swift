import XCTest
@testable import EchoKit

final class TrackMoodTests: XCTestCase {
    private func energy(_ t: Track, genre: String? = nil, mood: MoodHint? = nil,
                        hint: TrackMood.Evidence? = nil) -> TrackMood.Estimate {
        TrackMood.estimate(TrackMood.evidence(for: t, genre: genre, mood: mood, playlistHint: hint))
    }

    private let plain = mixTrack("1", title: "Song")

    func testWorkedExamples() {
        XCTAssertEqual(energy(plain, genre: "464").energy, 0.652, accuracy: 0.0005) // Metal
        XCTAssertEqual(energy(plain, genre: "129").energy, 0.44, accuracy: 0.0005)  // Jazz
        XCTAssertEqual(energy(plain, genre: "132").energy, 0.512, accuracy: 0.0005) // Pop
        XCTAssertEqual(energy(plain, mood: MoodHint(energy: 0.88, confidence: 0.5)).energy, 0.69, accuracy: 0.0005) // Sport
        XCTAssertEqual(energy(plain, genre: "132", mood: MoodHint(energy: 0.25, confidence: 0.5)).energy, 0.40,
                       accuracy: 0.0005) // Détente radio, Pop
    }

    func testNoEvidenceIsNeutral() {
        XCTAssertEqual(TrackMood.estimate([]), TrackMood.Estimate(energy: 0.5, confidence: 0, vetoUp: false, vetoDown: false))
        XCTAssertTrue(TrackMood.evidence(for: plain, genre: nil, mood: nil, playlistHint: nil).isEmpty)
        // A genre without a prior says nothing either.
        XCTAssertEqual(energy(plain, genre: "457").energy, 0.5)
        // Bad numbers are ignored, never NaN.
        let odd = TrackMood.estimate([.init(e: .nan, c: 0.5), .init(e: 0.9, c: .infinity)])
        XCTAssertEqual(odd.energy, 0.5)
    }

    func testPopAloneFitsNeitherEnergyNorChill() {
        let pop = energy(plain, genre: "132").energy
        for mood in [MixRequest.Mood.energy, .chill] {
            let shape = MixEngine.MoodShape(mood)
            XCTAssertLessThanOrEqual(1 - abs(pop - shape.center) / shape.halfWidth, 0, "\(mood)")
        }
        // End to end: a chart of Pop makes no energy mix.
        let world = MixWorld()
        let pool = (0..<40).map { MixCandidate(track: mixTrack("p\($0)", artist: "pa\($0)"), genre: "132") }
        XCTAssertNil(MixEngine.make(MixRequest(mood: .energy), world.context, pool: pool, seed: 1))
        XCTAssertNil(MixEngine.make(MixRequest(mood: .chill), world.context, pool: pool, seed: 1))
    }

    func testVetoes() {
        let acoustic = energy(mixTrack("2", title: "Wonderwall (Acoustic)"))
        XCTAssertTrue(acoustic.vetoUp)
        XCTAssertFalse(acoustic.vetoDown)
        let metal = energy(plain, genre: "464")
        XCTAssertTrue(metal.vetoDown)
        XCTAssertFalse(metal.vetoUp)
        // A Sport radio track with a calm word: both, in no mood mix but neutral ones.
        let both = energy(mixTrack("3", title: "Piano Workout"), mood: MoodHint(energy: 0.88, confidence: 0.5))
        XCTAssertTrue(both.vetoUp && both.vetoDown)
        // Weak clues never veto.
        XCTAssertFalse(energy(plain, genre: "113").vetoDown) // Dance, c 0.35
        XCTAssertFalse(energy(mixTrack("4", title: "Track (Club Mix)")).vetoDown)

        // In the engine: a calm keyword stays out of Énergie, Metal out of Détente.
        var world = MixWorld()
        world.settings.learn(release: "metal", genre: "464")
        var pool: [MixCandidate] = []
        for i in 0..<30 {
            pool.append(MixCandidate(track: mixTrack("e\(i)", artist: "ea\(i)", title: "Run \(i) (Acoustic)"),
                                     mood: MoodHint(energy: 0.88, confidence: 0.5)))
            pool.append(MixCandidate(track: mixTrack("c\(i)", artist: "ca\(i)", release: "metal"),
                                     mood: MoodHint(energy: 0.25, confidence: 0.5)))
        }
        XCTAssertNil(MixEngine.make(.energy, world.context, pool: pool, seed: 1))
        XCTAssertNil(MixEngine.make(.chill, world.context, pool: pool, seed: 1))
    }

    func testConfidenceGrowsWithEvidence() {
        let one = energy(plain, genre: "152")
        let two = energy(plain, genre: "152", mood: MoodHint(energy: 0.88, confidence: 0.5))
        let three = energy(mixTrack("5", title: "Song (Extended Mix)"), genre: "152", mood: MoodHint(energy: 0.88, confidence: 0.5))
        XCTAssertLessThan(one.confidence, two.confidence)
        XCTAssertLessThan(two.confidence, three.confidence)
        XCTAssertLessThan(one.energy, two.energy)
        XCTAssertLessThan(two.energy, three.energy)
        XCTAssertLessThan(three.energy, 0.88, "never beyond the clues")
    }

    func testFiller() {
        XCTAssertTrue(TrackMood.isFiller(mixTrack("1", title: "Intro"), allowLong: false))
        XCTAssertTrue(TrackMood.isFiller(mixTrack("2", title: "Skit (feat. Someone)"), allowLong: false))
        XCTAssertTrue(TrackMood.isFiller(mixTrack("3", title: "Interlude 2"), allowLong: false))
        XCTAssertTrue(TrackMood.isFiller(mixTrack("4", title: "Hello (Originally Performed by Adele)"), allowLong: false))
        XCTAssertTrue(TrackMood.isFiller(mixTrack("5", title: "Song", duration: 45), allowLong: true))
        XCTAssertTrue(TrackMood.isFiller(mixTrack("6", title: "Set", duration: 1800), allowLong: false))
        XCTAssertFalse(TrackMood.isFiller(mixTrack("7", title: "Set", duration: 1800), allowLong: true))
        XCTAssertFalse(TrackMood.isFiller(mixTrack("8", title: "Introduction to Love"), allowLong: false))
        XCTAssertFalse(TrackMood.isFiller(mixTrack("9", title: "Unknown length", duration: 0), allowLong: false))
    }

    func testSeasonalOnlyInDecemberWhenListened() {
        XCTAssertTrue(TrackMood.isSeasonal(mixTrack("1", title: "Last Christmas")))
        XCTAssertTrue(TrackMood.isSeasonal(mixTrack("2", title: "Petit Papa Noël")))
        XCTAssertTrue(TrackMood.isSeasonal(mixTrack("3", title: "Jingle Bells")))
        XCTAssertTrue(TrackMood.isSeasonal(mixTrack("4", title: "Let It Snow! Let It Snow!")))
        XCTAssertTrue(TrackMood.isSeasonal(Track(id: "5", title: "Song", artists: [], releaseTitle: "A Very Xmas Album")))
        XCTAssertFalse(TrackMood.isSeasonal(mixTrack("6", title: "Santana Medley")))
        XCTAssertFalse(TrackMood.isSeasonal(mixTrack("7", title: "Snow")))

        let christmas = mixTrack("xmas", artist: "x", title: "All I Want for Christmas Is You")
        func onRepeat(_ now: Date, seasonalPlays: Int) -> GeneratedMix? {
            var world = MixWorld(now: now)
            for i in 0..<8 { world.play(mixTrack("s\(i)", artist: "a\(i)"), times: 3) }
            world.play(christmas, times: seasonalPlays)
            return MixEngine.make(.onRepeat, world.context, pool: [], seed: 1)
        }
        func hasIt(_ mix: GeneratedMix?) -> Bool { mix?.tracks.contains { $0.id == "xmas" } ?? false }
        XCTAssertTrue(hasIt(onRepeat(MixWorld.date(2026, 12, 10), seasonalPlays: 3)))
        XCTAssertFalse(hasIt(onRepeat(MixWorld.date(2026, 12, 10), seasonalPlays: 2)), "not listened to enough")
        XCTAssertFalse(hasIt(onRepeat(MixWorld.date(2026, 12, 27), seasonalPlays: 5)), "after Christmas")
        XCTAssertFalse(hasIt(onRepeat(MixWorld.date(2026, 11, 20), seasonalPlays: 5)), "before December")
    }

    func testPlaylistNameHints() {
        var lib = UserLibrary()
        let small = (0..<10).map { mixTrack("s\($0)") }
        let big = (0..<100).map { mixTrack("b\($0)") }
        lib.createPlaylist(named: "Soirée 🎉", tracks: small)
        lib.createPlaylist(named: "Chill du dimanche", tracks: big)
        lib.createPlaylist(named: "Sport & relax", tracks: [mixTrack("mixed")]) // says both: nothing
        lib.createPlaylist(named: "Route", tracks: [mixTrack("road")])
        lib.createPlaylist(named: "Workout (Deezer)", tracks: [mixTrack("deezer")],
                           source: PlaylistSource(catalogId: "1"))
        lib.createPlaylist(named: "Dodo", tracks: [mixTrack("b1")])
        let hints = TrackMood.playlistHints(lib)
        XCTAssertEqual(hints["s1"], TrackMood.Evidence(e: 0.8, c: 0.30))
        // 100 tracks say less about each one.
        XCTAssertEqual(hints["b2"]?.e, 0.2)
        XCTAssertEqual(hints["b2"]?.c ?? 0, 0.075, accuracy: 1e-9)
        // In two playlists: the surer clue (the small one).
        XCTAssertEqual(hints["b1"], TrackMood.Evidence(e: 0.2, c: 0.30))
        XCTAssertNil(hints["mixed"])
        XCTAssertNil(hints["road"])
        XCTAssertNil(hints["deezer"], "only the listener's own playlists")
    }
}
