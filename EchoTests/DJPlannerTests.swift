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
                XCTAssertLessThanOrEqual(plan.beats + plan.rampBeats + DJPlanner.tail(plan.recipe), DJPlanner.longest)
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
        XCTAssertLessThanOrEqual(most, 20)
    }

    func testFarTemposNeverOverlap() throws {
        let slow = Self.track(bpm: 128, kicks: [0..<32, 64..<460], drops: [(64, 32)])
        for plan in try DJPlanner.plans(from: slow, to: inc, request: request(seed: 3)) {
            XCTAssertTrue([.echoOut, .rollSlam].contains(plan.recipe), "\(plan.recipe)")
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
                let lanes = DJScore.lanes(plan, open: -80, hook: nil, phrase: DJPhrase(beats: 4, word: 0, wordBeats: 0.8))
                XCTAssertFalse(lanes.isEmpty)
                for beat in stride(from: -40.0, to: 16, by: 1) {
                    let basses = lanes.filter { lane in
                        lane.deck != .voice && lane.cuts.contains { $0.at <= beat + 0.4 && $0.at + $0.beats > beat + 0.4 }
                            && value(lane.low, beat + 0.4) > -20 && value(lane.highPass, beat + 0.4) < 150
                    }
                    XCTAssertLessThanOrEqual(basses.count, 1, "\(recipe) at \(beat)")
                    if beat >= 0 { XCTAssertEqual(basses.first?.deck, .incoming, "\(recipe) at \(beat)") }
                }
            }
        }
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
