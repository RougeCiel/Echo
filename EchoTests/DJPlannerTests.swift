import XCTest
@testable import EchoKit

final class DJPlannerTests: XCTestCase {
    private let out = DJPlannerTests.track(bpm: 154, kicks: [0..<32, 64..<560], drops: [(64, 32)])
    private let inc = DJPlannerTests.track(bpm: 156, kicks: [64..<560], drops: [(64, 64)])

    func testFoldsTheTempoAndRefusesAFarOne() {
        let half = DJTempo(from: Self.track(bpm: 78, kicks: [0..<200], drops: [(64, 32)]), to: inc)
        XCTAssertEqual(half.rate ?? 0, 1, accuracy: 1e-9)
        XCTAssertEqual(half.beat, 60 / 156, accuracy: 1e-9)
        XCTAssertEqual(DJTempo(from: out, to: inc).rate ?? 0, 156 / 154.0, accuracy: 1e-9)
        // Too far: it only goes part of the way.
        let far = DJTempo(from: Self.track(bpm: 128, kicks: [0..<200], drops: [(64, 32)]), to: inc)
        XCTAssertNil(far.rate)
        XCTAssertEqual(far.reached, 1.21, accuracy: 1e-9)
        XCTAssertEqual(DJTempo(from: inc, to: Self.track(bpm: 120, kicks: [0..<200], drops: [(64, 32)])).reached, 0.79, accuracy: 1e-9)
    }

    /// 13 % slower or 15 % faster: brought to the other's tempo over whole phrases, and held there for one.
    func testAWideGapIsClosedGradually() throws {
        for (from, to) in [(145.0, 126.0), (130, 150)] {
            let out = Self.track(bpm: from, kicks: [0..<32, 64..<760], drops: [(64, 32)]), inc = Self.track(bpm: to, kicks: [64..<560], drops: [(64, 64)])
            XCTAssertEqual(try XCTUnwrap(DJTempo(from: out, to: inc).rate), to / from, accuracy: 1e-9)
            var recipes: Set<DJRecipe> = []
            for seed in 0..<30 as Range<UInt64> {
                for plan in try DJPlanner.plans(from: out, to: inc, request: request(seed: seed)) {
                    recipes.insert(plan.recipe)
                    // A transition of 64 beats leaves room for less.
                    XCTAssertEqual(plan.rampBeats, plan.beats == 64 ? 96 : 128, "\(plan.recipe)")
                    XCTAssertGreaterThanOrEqual(plan.steady, 16)
                    XCTAssertEqual((plan.beats + plan.steady) % 16, 0)
                    XCTAssertLessThanOrEqual(plan.beats + plan.steady + plan.rampBeats + DJPlanner.tail(plan.recipe), DJPlanner.longestGlide)
                    // Half of the file heard when the usual ramp would have started.
                    XCTAssertGreaterThanOrEqual(plan.exit + 64 * out.beat, out.duration / 2 - 0.001)
                    XCTAssertGreaterThanOrEqual(plan.exit, 50)
                }
            }
            // One tempo: those that lay the two tracks on each other are possible, but for the two that stop at 6 %.
            XCTAssertTrue(recipes.isSuperset(of: [.bassSwap, .loopRide, .rollSlam, .vocalTease]), "\(recipes)")
            XCTAssertTrue(recipes.isDisjoint(with: [.doubleDrop, .hotCueTrade]))
        }
    }

    /// Shorter where the track has no room for more, and at high rates; never under 64 beats.
    func testTheSlideIsAsLongAsThereIsRoom() throws {
        let inc = Self.track(bpm: 126, kicks: [64..<560], drops: [(64, 64)])
        func ramps(_ beats: Int, rate: Double = 44_100, earliest: Double = 0) -> Set<Int> {
            let out = Self.track(bpm: 145, kicks: [0..<32, 64..<beats], drops: [(64, 32)])
            var high = inc
            high.sampleRate = rate
            return Set((0..<10 as Range<UInt64>).flatMap { (try? DJPlanner.plans(from: out, to: high, request: request(seed: $0, earliest: earliest))) ?? [] }.map(\.rampBeats))
        }
        XCTAssertEqual(ramps(760), [96, 128])
        XCTAssertEqual(ramps(760, rate: 96_000), [64])
        let short = ramps(400, earliest: 120)
        XCTAssertFalse(short.isEmpty)
        XCTAssertTrue(short.isSubset(of: [64, 96]), "\(short)")
    }

    /// Too far even so: only where the beat has gone before the other tempo comes.
    func testBeyondTheWidestGapOnlyTheSoftRecipes() throws {
        let slow = Self.track(bpm: 110, kicks: [0..<32, 64..<560], drops: [(64, 32)])
        let plans = try (0..<20 as Range<UInt64>).flatMap { try DJPlanner.plans(from: slow, to: inc, request: request(seed: $0)) }
        XCTAssertFalse(plans.isEmpty)
        for plan in plans {
            XCTAssertTrue([.echoOut, .brake, .dropSwap].contains(plan.recipe), "\(plan.recipe)")
            XCTAssertGreaterThanOrEqual(plan.rampBeats, 64)
            // Its beats are counted from one of its own, wherever the echo ends.
            XCTAssertEqual(slow.beat(at: plan.origin), slow.beat(at: plan.origin).rounded(), accuracy: 0.001)
        }
    }

    func testSameSeedSamePlanAndOtherSeedsOtherRecipes() throws {
        let plans = try (0..<40).map { try DJPlanner.plan(from: out, to: inc, request: request(seed: $0)) }
        XCTAssertEqual(plans, try (0..<40).map { try DJPlanner.plan(from: out, to: inc, request: request(seed: $0)) })
        XCTAssertGreaterThanOrEqual(Set(plans.map(\.recipe)).count, 4)
    }

    func testLeavesOnAPhraseOnceHalfOfTheFileIsHeard() throws {
        for entered in [0.0, 40] {
            for seed in 0..<30 as Range<UInt64> {
                let plan = try DJPlanner.plan(from: out, to: inc, request: request(seed: seed, entered: entered))
                let phrases = (plan.target - out.drops[0].time) / out.beat / 16
                XCTAssertEqual(phrases, phrases.rounded(), accuracy: 0.001)
                XCTAssertGreaterThanOrEqual(plan.exit, entered + out.duration / 2)
                XCTAssertEqual(plan.drop, inc.drops[0].time)
                XCTAssertLessThanOrEqual(plan.beats + plan.rampBeats + DJPlanner.tail(plan.recipe), DJPlanner.longest(plan.recipe, beat: inc.beat))
            }
        }
    }

    func testWaitsForTheEarliestExit() throws {
        let plan = try DJPlanner.plan(from: out, to: inc, request: request(seed: 1, earliest: 150))
        XCTAssertGreaterThanOrEqual(plan.exit, 150)
    }

    func testNeverTheSameRecipeTwiceRunningNorTooOften() throws {
        var recent: [DJRecipe] = []
        for seed in 0..<50 as Range<UInt64> {
            let recipe = try DJPlanner.plan(from: out, to: inc, request: request(seed: seed, recent: recent)).recipe
            XCTAssertNotEqual(recipe, recent.last)
            recent.append(recipe)
        }
        let most = Dictionary(grouping: recent) { $0 }.values.map(\.count).max() ?? 0
        XCTAssertLessThanOrEqual(most, 16)
    }

    func testFarTemposNeverOverlap() throws {
        let slow = Self.track(bpm: 128, kicks: [0..<32, 64..<460], drops: [(64, 32)])
        for plan in try DJPlanner.plans(from: slow, to: inc, request: request(seed: 3)) {
            XCTAssertTrue(DJPlanner.crossesTempos(plan.recipe), "\(plan.recipe)")
        }
    }

    func testTwoVoicesNeverMeet() throws {
        var sung = out, answered = inc
        sung.vocal = sung.vocal.map { _ in 1 }
        answered.vocal = answered.vocal.map { _ in 1 }
        XCTAssertThrowsError(try DJPlanner.plan(from: sung, to: answered, request: request(seed: 1)))
    }

    func testSaysWhyItRefuses() {
        var loose = inc, flat = inc
        loose.refusal = "loose beat"
        flat.drops = []
        XCTAssertThrowsError(try DJPlanner.plan(from: out, to: loose, request: request(seed: 1))) {
            XCTAssertEqual("\($0)", "incoming: loose beat")
        }
        XCTAssertThrowsError(try DJPlanner.plan(from: out, to: flat, request: request(seed: 1))) {
            XCTAssertEqual("\($0)", "incoming: no drop to land on")
        }
    }

    /// On every beat before the drop, one player at most has its bass; after it, the incoming's alone.
    func testOneBassAtATimeInEveryRecipe() {
        for recipe in DJRecipe.allCases {
            for seed in 0..<12 as Range<UInt64> {
                let plan = DJPlan(recipe: recipe, drop: inc.drops[0].time, target: out.time(ofBeat: 384), beats: recipe == .rollSlam ? 16 : 32,
                                  rampBeats: 32, exit: 100, outgoing: out, incoming: inc, seed: seed)
                let lanes = DJScore.lanes(plan, open: -80, roll: -32, phrase: DJPhrase(beats: 4, word: 0, wordBeats: 0.8))
                XCTAssertFalse(lanes.isEmpty)
                for beat in stride(from: -40.0, to: 16, by: 1) {
                    let basses = lanes.filter { lane in
                        lane.deck != .voice && lane.cuts.contains { $0.at <= beat + 0.4 && $0.at + $0.beats > beat + 0.4 }
                            && value(lane.low, beat + 0.4) > -20 && value(lane.highPass, beat + 0.4) < 150
                    }
                    XCTAssertLessThanOrEqual(basses.count, 1, "\(recipe) at \(beat)")
                    if beat >= 0 { XCTAssertEqual(basses.first?.deck, .incoming, "\(recipe) at \(beat)") }
                    // Never more than four bars without it.
                    if beat < -16 { XCTAssertEqual(basses.count, 1, "\(recipe) at \(beat)") }
                }
            }
        }
    }

    func testADropIsDancedToBeforeItIsTakenBack() throws {
        // A second drop near the end: 64 beats of it, or its place.
        let late = Self.track(bpm: 154, kicks: [0..<32, 64..<336, 384..<560], drops: [(64, 32), (384, 48)])
        for seed in 0..<40 as Range<UInt64> {
            for plan in try DJPlanner.plans(from: late, to: inc, request: request(seed: seed)) {
                let since = ((plan.target - late.drops[1].time) / late.beat).rounded()
                XCTAssertTrue(since <= 0 || since >= DJPlanner.payoff, "\(plan.recipe) \(since) beats after its drop")
                if plan.recipe == .dropSwap { XCTAssertEqual(since, 0) }
            }
        }
        XCTAssertFalse(try DJPlanner.plans(from: late, to: inc, request: request(seed: 1), only: .dropSwap).isEmpty)
    }

    func testNoDropFarUnderTheOutgoing() throws {
        var quiet = inc
        quiet.level = quiet.level.map { $0 - 9 }
        quiet.groove -= 9
        XCTAssertThrowsError(try DJPlanner.plan(from: out, to: quiet, request: request(seed: 1)))
        // The second drop at full level: that one.
        var second = Self.track(bpm: 156, kicks: [64..<160, 192..<560], drops: [(64, 64), (192, 32)])
        for n in 64..<160 { second.level[n] -= 9 }
        for seed in 0..<20 as Range<UInt64> {
            XCTAssertEqual(try DJPlanner.plan(from: out, to: second, request: request(seed: seed)).drop, second.drops[1].time)
        }
    }

    func testHoldsABeatThatStopsTooEarly() throws {
        let short = Self.track(bpm: 154, kicks: [0..<32, 64..<400], drops: [(64, 32)])
        let plans = try (0..<40 as Range<UInt64>).flatMap { try DJPlanner.plans(from: short, to: inc, request: request(seed: $0)) }
        let held = try XCTUnwrap(plans.first { $0.hold == 16 })
        // Its last 16 beats again, where it has none of its own.
        XCTAssertEqual(held.source(-20), -20)
        XCTAssertEqual(held.source(-16), -32)
        XCTAssertEqual(held.source(-1), -17)
        XCTAssertEqual(held.kicks(-32, 0), 1)
        XCTAssertGreaterThanOrEqual(held.steady + held.beats, 32)
        let ran = DJScore.lanes(DJPlan(recipe: .echoOut, drop: held.drop, target: held.target, beats: 12, rampBeats: 32, exit: 0, outgoing: short, incoming: inc,
                                       seed: 1, hold: 16), open: -60, roll: nil, phrase: nil)[0].cuts
        XCTAssertEqual(ran, [DJCut(at: -60, from: -60, beats: 44), DJCut(at: -16, from: -32, beats: 12)])
        // Between two answers of the incoming, the held bars too: never what comes after its last kick.
        for seed in 0..<8 as Range<UInt64> {
            let trade = DJPlan(recipe: .hotCueTrade, drop: held.drop, target: held.target, beats: 32, rampBeats: 32, exit: 0, outgoing: short, incoming: inc, seed: seed, hold: 16)
            for cut in DJScore.lanes(trade, open: -80, roll: nil, phrase: nil)[0].cuts { XCTAssertLessThanOrEqual(cut.from + cut.beats, -16, "\(cut)") }
        }
    }

    func testNeverLoopsAVoice() throws {
        var sung = out
        for n in sung.vocal.indices where n % 16 < 8 { sung.vocal[n] = 0.9 }
        for seed in 0..<20 as Range<UInt64> {
            for plan in (try? DJPlanner.plans(from: sung, to: inc, request: request(seed: seed), only: .rollSlam)) ?? [] {
                let bar = try XCTUnwrap(plan.roll), at = Int((out.beat(at: plan.target) + bar).rounded())
                XCTAssertTrue(sung.vocal[at..<at + 4].allSatisfy { $0 < DJPlanner.voiced })
            }
        }
    }

    /// A drop that opens on a bar without its bass is left for the next one, or refused.
    func testNoDropWhoseFirstBarIsSmall() throws {
        var thin = Self.track(bpm: 156, kicks: [64..<160, 192..<560], drops: [(64, 64), (192, 32)])
        thin.bands = thin.level.map { [$0, $0, $0, $0, $0] }
        for n in 64..<68 { thin.bands[n][0] -= 8 }
        XCTAssertFalse(thin.opensFull(64))
        XCTAssertEqual(DJPlanner.landings(thin).map(\.drop.time), [thin.drops[1].time])
    }

    /// A break of two phrases is a long wait without bass: taken only when there is no shorter one.
    func testDropSwapPrefersTheShortWait() {
        let inc = Self.track(bpm: 156, kicks: [0..<96, 128..<560], drops: [(128, 32)])
        func plans(_ kicks: [Range<Int>], _ drops: [(Int, Int)]) -> [DJPlan] {
            var out = Self.track(bpm: 156, kicks: kicks, drops: drops)
            out.bands = out.kick.map { $0 ? [-10, -10, -10, -10, -10] : [-40, -14, -14, -14, -14] }
            return (0..<12).flatMap { (try? DJPlanner.plans(from: out, to: inc, request: request(seed: $0), only: .dropSwap)) ?? [] }
        }
        let both = plans([0..<320, 384..<448, 480..<600], [(384, 64), (480, 32)])
        XCTAssertFalse(both.isEmpty)
        XCTAssertTrue(both.allSatisfy { $0.bare <= 32 }, "\(both.map(\.bare))")
        let alone = plans([0..<320, 384..<600], [(384, 64)])
        XCTAssertFalse(alone.isEmpty)
        XCTAssertTrue(alone.allSatisfy { $0.bare == 64 }, "\(alone.map(\.bare))")
    }

    /// Both drops at once up to 6 % apart, no further.
    func testDoubleDropWithinSixPercent() {
        var out = Self.track(bpm: 150, kicks: [0..<408, 416..<600], drops: [(416, 8)])
        out.key = DJKey(tonic: 9, minor: true)
        func plans(_ bpm: Double) -> [DJPlan] {
            var inc = Self.track(bpm: bpm, kicks: [0..<80, 128..<560], drops: [(128, 48)])
            inc.key = DJKey(tonic: 0, minor: false)
            return (0..<8).flatMap { (try? DJPlanner.plans(from: out, to: inc, request: request(seed: $0), only: .doubleDrop)) ?? [] }
        }
        XCTAssertFalse(plans(156).isEmpty)
        // The two builds together for eight bars at least: under it, nobody hears where one goes and the other comes.
        XCTAssertTrue(plans(156).allSatisfy { $0.beats >= 32 }, "\(plans(156).map(\.beats))")
        XCTAssertTrue(plans(161).isEmpty)
    }

    /// Two tracks together for half a minute: over the outgoing's kick, and never in keys known to clash.
    func testLongBlendNeedsALongBuildAndNoKeysThatClash() {
        func plans(_ ours: DJKey?, _ theirs: DJKey?, rest: Int = 64) -> [DJPlan] {
            var out = out, inc = Self.track(bpm: 156, kicks: [0..<96, 96 + rest..<560], drops: [(96 + rest, rest)])
            (out.key, inc.key) = (ours, theirs)
            out.phrases = []
            inc.phrases = []
            return (0..<8).flatMap { (try? DJPlanner.plans(from: out, to: inc, request: request(seed: $0), only: .longBlend)) ?? [] }
        }
        let a = DJKey(tonic: 9, minor: true), c = DJKey(tonic: 0, minor: false), g = DJKey(tonic: 7, minor: false), d = DJKey(tonic: 2, minor: false), e = DJKey(tonic: 4, minor: false)
        let found = plans(a, c)
        XCTAssertFalse(found.isEmpty)
        for plan in found {
            XCTAssertGreaterThanOrEqual(plan.beats, 48)
            XCTAssertEqual(plan.entry, plan.beats)
            XCTAssertGreaterThanOrEqual(plan.kicks(-Double(plan.beats), 0), 0.85)
        }
        XCTAssertFalse(plans(c, g).isEmpty)
        // Two steps apart or unknown: tried, the render tells.
        XCTAssertFalse(plans(c, d).isEmpty)
        XCTAssertFalse(plans(a, g).isEmpty)
        XCTAssertFalse(plans(nil, c).isEmpty)
        XCTAssertTrue(plans(a, d).isEmpty)
        XCTAssertTrue(plans(c, e).isEmpty)
        XCTAssertTrue(plans(a, c, rest: 32).isEmpty)
        // At a slow tempo as many beats would take more than the minute of disk asked for.
        XCTAssertEqual(DJPlanner.longest(.longBlend, beat: 60 / 155.0), 128)
        XCTAssertEqual(DJPlanner.longest(.longBlend, beat: 60 / 125.0), 117)
        XCTAssertEqual(DJPlanner.longest(.bassSwap, beat: 60 / 155.0), 112)
    }

    /// The outgoing's words as a reminder, the incoming's as an announcement: one of them, and never over anyone else's.
    func testOneSingerInALongBlend() throws {
        var out = out, inc = Self.track(bpm: 156, kicks: [0..<96, 160..<560], drops: [(160, 64)])
        out.key = DJKey(tonic: 9, minor: true)
        inc.key = DJKey(tonic: 0, minor: false)
        func plan() throws -> DJPlan { try XCTUnwrap(DJPlanner.plans(from: out, to: inc, request: request(seed: 2), only: .longBlend).first { $0.beats == 64 }) }
        let phrase = DJPhrase(beats: 3, word: 1, wordBeats: 0.8)
        func places(_ plan: DJPlan) -> [Double] { DJScore.words(plan, phrase).map(\.at) }

        // Its build has no words: the outgoing's come back, less and less often.
        let reminder = try plan()
        XCTAssertEqual(reminder.singer, .outgoing)
        XCTAssertEqual(places(reminder), [-40, -24, -12, -4])
        // Only what was heard since it came in.
        XCTAssertTrue(DJPlanner.reminders(reminder, entered: 30).isEmpty)

        // The incoming's build sings: announced before it does, silent while it does.
        for n in 112..<130 { inc.vocal[n] = 0.9 }
        let announced = try plan(), sung = -48.0 ..< -30
        XCTAssertEqual(announced.singer, .incoming)
        XCTAssertEqual(places(announced).first, -64)
        XCTAssertFalse(places(announced).contains { sung.contains($0) || sung.contains($0 + 2) }, "\(places(announced))")
        XCTAssertGreaterThanOrEqual(places(announced).count { $0 >= -16 }, 4)

        // Both at the same time: not a blend.
        out.vocal = out.vocal.map { _ in 0.9 }
        XCTAssertTrue(((try? DJPlanner.plans(from: out, to: inc, request: request(seed: 2), only: .longBlend)) ?? []).isEmpty)
    }

    /// The words may come a phrase before a build of 48 beats, never without any.
    func testWordsBeforeAShorterBuild() throws {
        var out = out, inc = Self.track(bpm: 156, kicks: [0..<96, 144..<560], drops: [(144, 48)])
        out.key = DJKey(tonic: 9, minor: true)
        out.phrases = []
        inc.key = DJKey(tonic: 0, minor: false)
        func plans() throws -> [DJPlan] { try DJPlanner.plans(from: out, to: inc, request: request(seed: 2), only: .longBlend) }
        let plan = try XCTUnwrap(plans().first)
        XCTAssertEqual(plan.beats, 64)
        XCTAssertEqual(plan.entry, 48)
        inc.phrases = []
        XCTAssertTrue(try plans().allSatisfy { $0.beats == 48 })
    }

    func testShortAndLongTakeTurns() throws {
        func short(after beats: Int) throws -> Int {
            try (0..<60 as Range<UInt64>).count { seed in
                var request = request(seed: seed, recent: [.doubleDrop, .bassSwap])
                request.recentBeats = [32, beats]
                return try DJPlanner.plan(from: out, to: inc, request: request).beats <= 16
            }
        }
        XCTAssertGreaterThan(try short(after: 64), try short(after: 12) + 10)
    }

    func testComesInOnAnOpeningBeatWhenItsDropIsTooLate() throws {
        let late = Self.track(bpm: 156, kicks: [0..<400, 432..<560], drops: [(432, 32)])
        XCTAssertEqual(try DJPlanner.plan(from: out, to: late, request: request(seed: 1)).drop, 0, accuracy: 0.001)
    }

    // MARK: Helpers

    private func value(_ curve: DJCurve?, _ beat: Double) -> Double {
        let clock = DJClock(rate: 44_100, beat: 17_000)
        return curve?.values(start: Int(beat * 17_000), count: 1, clock: clock)[0] ?? 0
    }

    private func request(seed: UInt64, earliest: Double = 0, entered: Double = 0, recent: [DJRecipe] = []) -> DJRequest {
        let nowhere = URL(fileURLWithPath: "/dev/null")
        return DJRequest(outgoing: nowhere, incoming: nowhere, earliestExit: earliest, entered: entered, recent: recent, seed: seed)
    }

    /// 600 beats at most, a phrase and a loop just after its first drop. `drops`: beat, and beats of break before it.
    private static func track(bpm: Double, kicks: [Range<Int>], drops: [(Int, Int)]) -> DJTrack {
        let beats = (kicks.last?.upperBound ?? 0) + 8, beat = 60 / bpm
        let kick = (0..<beats).map { n in kicks.contains { $0.contains(n) } }
        return DJTrack(sampleRate: 44_100, duration: Double(beats) * beat, musicStart: 0, musicEnd: Double(beats) * beat, bpm: bpm, firstBeat: 0,
                       drops: drops.map { at, rest in
                           DJDrop(time: Double(at) * beat, breakBeats: rest, kickBeats: kicks.first { $0.contains(at) }.map { $0.upperBound - at } ?? 0, level: 0)
                       },
                       kick: kick, bands: [], level: kick.map { $0 ? -7 : -18 }, vocal: [Float](repeating: 0, count: beats), groove: -7, peak: 1,
                       phrases: [DJClip(start: 10, beats: 4, score: 0.9)],
                       hooks: [DJClip(start: Double(drops[0].0) * beat, beats: 4, score: 0.9)])
    }
}
