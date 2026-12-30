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
        XCTAssertNil(DJTempo(from: Self.track(bpm: 128, kicks: [0..<200], drops: [(64, 32)]), to: inc).rate)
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

    /// Nobody can tell when the next track starts: the kick and the bass stay the outgoing's, and nothing stops for long.
    func testTheIncomingAnswersAndSneaksInWithoutItsBass() throws {
        for recipe in [DJRecipe.hotCueTrade, .brake] {
            for seed in 0..<24 as Range<UInt64> {
                let n = recipe == .brake ? 16 : 32
                let plan = DJPlan(recipe: recipe, drop: inc.drops[0].time, target: out.time(ofBeat: 384), beats: n, rampBeats: 32, exit: 100,
                                  outgoing: out, incoming: inc, seed: seed)
                let lanes = DJScore.lanes(plan, open: -80, roll: nil, phrase: nil), ours = lanes[0], theirs = lanes.filter { $0.deck != .outgoing }
                XCTAssertEqual(ours.deck, .outgoing)
                for beat in stride(from: -Double(n) + 0.4, to: 0, by: 0.5) {
                    let running = ours.cuts.filter { $0.at <= beat && $0.at + $0.beats > beat }
                    if beat < -0.5 { XCTAssertEqual(running.count, 1, "\(recipe) at \(beat)") }
                    // Up to the usual short kill, itself as it runs.
                    if beat < -4 {
                        XCTAssertEqual(running.first?.from, running.first?.at)
                        XCTAssertEqual(value(ours.low, beat), 0)
                        XCTAssertLessThanOrEqual(value(ours.highPass, beat), 20)
                    }
                    for lane in theirs where lane.cuts.contains(where: { $0.at <= beat && $0.at + $0.beats > beat }) {
                        XCTAssertLessThanOrEqual(value(lane.low, beat), -60, "\(recipe) at \(beat)")
                        XCTAssertGreaterThanOrEqual(value(lane.highPass, beat), 200, "\(recipe) at \(beat)")
                    }
                }
                // Heard before its drop, and from further away at first.
                let early = try XCTUnwrap(theirs.first { $0.cuts.contains { $0.at < -4 } }), start = try XCTUnwrap(early.cuts.map(\.at).min())
                XCTAssertLessThan(value(early.gain, start + 0.4), value(early.gain, -4.5) - 6)
                let stops = ours.cuts.filter(\.brake)
                XCTAssertEqual(stops.count, recipe == .brake ? 1 : 0)
                // A beat at most, that falls into the drop.
                for stop in stops {
                    XCTAssertLessThanOrEqual(stop.beats, 1)
                    XCTAssertEqual(stop.at + stop.beats, 0)
                }
            }
        }
    }

    /// Two melodies at odds never answer each other, and a stop needs a build to fall into.
    func testAnswersAndStopsOnlyWhereTheyHold() {
        func plans(_ recipe: DJRecipe, _ out: DJTrack, _ inc: DJTrack) -> [DJPlan] {
            (0..<8).flatMap { (try? DJPlanner.plans(from: out, to: inc, request: request(seed: $0), only: recipe)) ?? [] }
        }
        var major = out, near = inc, far = inc
        major.key = DJKey(tonic: 0, minor: false)
        near.key = DJKey(tonic: 9, minor: true)
        far.key = DJKey(tonic: 3, minor: true)
        XCTAssertFalse(plans(.hotCueTrade, major, near).isEmpty)
        XCTAssertTrue(plans(.hotCueTrade, major, far).isEmpty)
        XCTAssertFalse(plans(.brake, major, near).isEmpty)
        XCTAssertTrue(plans(.brake, major, far).isEmpty)
        // It opens straight on its beat.
        XCTAssertTrue(plans(.brake, out, Self.track(bpm: 156, kicks: [0..<400, 432..<560], drops: [(432, 32)])).isEmpty)
        // One bar of build: no room to come in unnoticed.
        XCTAssertTrue(plans(.brake, out, Self.track(bpm: 156, kicks: [32..<60, 64..<560], drops: [(64, 4)])).isEmpty)
        XCTAssertFalse(plans(.brake, out, Self.track(bpm: 156, kicks: [32..<56, 64..<560], drops: [(64, 8)])).isEmpty)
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

    /// Kick and bass alone on the drop: the outgoing's melody covers them, or the next track comes in where the rest joins.
    func testABareDropIsCoveredOrLeftForWhereItFills() throws {
        func incoming(_ missing: Float) -> DJTrack {
            var track = inc
            track.key = DJKey(tonic: 0, minor: false)
            track.bands = track.level.enumerated().map { n, level in (64..<80).contains(n) ? [level, level, level, level - missing, level - missing] : [Float](repeating: level, count: 5) }
            return track
        }
        let bare = incoming(14), full = bare.time(ofBeat: 80)
        XCTAssertEqual(bare.fills(from: 64), 16)
        XCTAssertEqual(DJPlanner.landings(bare).map(\.drop.time), [bare.drops[0].time, full])
        // A stripped drop is not a bare one: 4 dB less, as in those that were liked.
        XCTAssertEqual(DJPlanner.landings(incoming(4)).map(\.fills), [0])

        func plans(_ key: DJKey, only: DJRecipe? = nil) -> [DJPlan] {
            var out = out
            out.key = key
            return (0..<12).flatMap { (try? DJPlanner.plans(from: out, to: bare, request: request(seed: $0), only: only)) ?? [] }
        }
        let near = DJKey(tonic: 9, minor: true), far = DJKey(tonic: 6, minor: false)
        for key in [near, far] {
            let found = plans(key)
            XCTAssertFalse(found.isEmpty)
            for plan in found {
                if plan.drop == full { XCTAssertEqual(plan.cover, 0, "\(plan.recipe)") } else { XCTAssertEqual(plan.cover, 16, "\(plan.recipe)") }
                XCTAssertLessThanOrEqual(plan.beats + plan.rampBeats + plan.tail, DJPlanner.longest(plan.recipe, beat: bare.beat, cover: plan.cover))
            }
        }
        // Its build is needed: covered, or not at all.
        XCTAssertFalse(plans(near, only: .bassSwap).isEmpty)
        XCTAssertTrue(plans(near, only: .bassSwap).allSatisfy { $0.cover == 16 })
        XCTAssertTrue(plans(far, only: .bassSwap).isEmpty)
        // It has left in its echo: nothing to cover with.
        XCTAssertFalse(plans(near, only: .echoOut).isEmpty)
        XCTAssertTrue(plans(near, only: .echoOut).allSatisfy { $0.drop == full })

        // Over the drop, without its bass, ducking under each kick, gone when the rest comes in.
        let plan = try XCTUnwrap(plans(near, only: .bassSwap).first), lanes = DJScore.lanes(plan, open: -80, roll: nil, phrase: nil)
        let cover = try XCTUnwrap(lanes.last)
        XCTAssertEqual(cover.deck, .outgoing)
        XCTAssertEqual(cover.cuts.map(\.at).min(), 0)
        XCTAssertEqual(cover.cuts.map { $0.at + $0.beats }.max(), 16)
        for beat in stride(from: 0.0, to: 16, by: 1) {
            XCTAssertLessThan(value(cover.low, beat + 0.5), -60)
            XCTAssertGreaterThan(value(cover.highPass, beat + 0.5), 300)
            XCTAssertLessThan(value(cover.gain, beat + 0.05), value(cover.gain, beat + 0.5) - 10)
        }
    }

    /// The real drop must be full, and the next track not shown for nothing before it.
    func testFakeDropKeepsTheOutgoingOrShowsNothing() throws {
        let near = DJKey(tonic: 9, minor: true), far = DJKey(tonic: 6, minor: false)
        func plans(_ key: DJKey, build: Float = -18, missing: Float = 0) -> [DJPlan] {
            var out = out, inc = inc
            (out.key, inc.key) = (key, DJKey(tonic: 0, minor: false))
            for n in 0..<64 { inc.level[n] = build }
            inc.bands = inc.level.enumerated().map { n, level in (64..<80).contains(n) ? [level, level, level, level - missing, level - missing] : [Float](repeating: level, count: 5) }
            return (0..<8).flatMap { (try? DJPlanner.plans(from: out, to: inc, request: request(seed: $0), only: .fakeDrop)) ?? [] }
        }
        func last(_ plan: DJPlan) -> Double {
            DJScore.lanes(plan, open: -80, roll: nil, phrase: nil).filter { $0.deck == .outgoing }.flatMap(\.cuts).map { $0.at + $0.beats }.max() ?? 0
        }
        // In tune: the outgoing's melody holds until the last bar.
        XCTAssertFalse(plans(near).isEmpty)
        for plan in plans(near) + plans(near, build: -10) {
            XCTAssertTrue(plan.stays)
            XCTAssertEqual(last(plan), -4)
        }
        // Out of tune: only a build well behind it, and played as before.
        XCTAssertFalse(plans(far).isEmpty)
        XCTAssertTrue(plans(far).allSatisfy { !$0.stays && last($0) == -16 })
        XCTAssertTrue(plans(far, build: -10).isEmpty)
        // Less than full on the drop.
        XCTAssertTrue(plans(near, missing: 4).isEmpty)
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

    /// A rise is played under an end without life only: one whose beat ran up to its last four bars leads to the drop by itself.
    func testDropSwapPushesOnlyASlackEnd() throws {
        func lanes(_ silent: Int, _ level: Float) throws -> (DJPlan, [DJLane]) {
            var out = Self.track(bpm: 156, kicks: [0..<384 - silent, 384..<600], drops: [(384, silent)])
            out.bands = out.kick.map { $0 ? [-8, -20, -20, -20, -20] : [-40, level, level, level, level] }
            let plan = DJPlan(recipe: .dropSwap, drop: inc.drops[0].time, target: out.time(ofBeat: 384), beats: 16, rampBeats: 32, exit: 100, outgoing: out, incoming: inc, seed: 1)
            return (plan, DJScore.lanes(plan, open: -54, roll: nil, phrase: nil))
        }
        for (silent, level) in [(16, -30), (48, -14)] as [(Int, Float)] {
            let (plan, lanes) = try lanes(silent, level)
            XCTAssertFalse(plan.isSlack)
            XCTAssertTrue(lanes.allSatisfy { $0.drive == nil && !$0.follows }, "\(silent)")
        }
        let (plan, lanes) = try lanes(48, -30)
        XCTAssertTrue(plan.isSlack)
        let kick = try XCTUnwrap(lanes.first { $0.follows }), hits = kick.cuts.map(\.at)
        XCTAssertEqual(kick.deck, .outgoing)
        XCTAssertTrue(kick.cuts.allSatisfy { $0.from == plan.knock })
        // Closer and closer, nothing in the last half beat.
        let gaps = zip(hits.dropFirst(), hits).map { $0 - $1 }
        XCTAssertEqual(gaps, gaps.sorted(by: >))
        XCTAssertEqual(Set(gaps), [2, 1, 0.5, 0.25])
        XCTAssertLessThanOrEqual(kick.cuts.map { $0.at + $0.beats }.max() ?? 0, -0.5)
        XCTAssertGreaterThan(value(lanes[0].drive, -2), 6)
        XCTAssertLessThan(value(kick.low, -3), -20)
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
