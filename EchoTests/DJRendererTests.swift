import Accelerate
import AVFoundation
import XCTest
@testable import EchoKit

final class DJRendererTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dj-tests-\(UUID().uuidString)")

    /// Made once for all the tests.
    private static let tracks = FileManager.default.temporaryDirectory.appendingPathComponent("dj-tracks-\(UUID().uuidString)")
    private static let pair = Result { try DJFixture.pair(in: tracks) }

    override class func tearDown() {
        try? FileManager.default.removeItem(at: tracks)
        super.tearDown()
    }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    /// The file handed to the player: the outgoing untouched, the drop in place, then the incoming untouched to its end.
    /// Two attacks on each kick are found whichever of them is the stronger.
    func testDoubledKicksEitherWay() {
        let rate = 44_100.0, beat = 0.4
        func kicks(_ early: Float, _ late: Float) -> Bool {
            var x = DJSamples(zeros: Int(10 * rate)), seed = DJRandom(3)
            let beats = (1..<20).map { Double($0) * beat * rate }
            for at in beats {
                for (offset, gain) in [(-0.014, early), (0.0, late)] where gain > 0 {
                    for i in 0..<Int(0.06 * rate) { x[Int(at + offset * rate) + i] += gain * Float(seed.unit() - 0.5) * exp(-Float(i) / Float(0.006 * rate)) }
                }
            }
            return DJAttacks(x, rate: rate).doubled(beats, within: 0.02 * rate)
        }
        XCTAssertFalse(kicks(0, 1))
        XCTAssertTrue(kicks(0.5, 1))
        XCTAssertTrue(kicks(1, 1.5))
    }

    func testBridgeStartsAndEndsWithTheFilesThemselves() throws {
        let pair = try Self.pair.get()
        let (plan, request) = try plan(pair, .rollSlam)
        var taken: DJTake?
        let bridge = try DJRenderer.render(plan, request: request, into: directory) { taken = $0 }
        let take = try XCTUnwrap(taken), rate = DJFixture.rate, scale = 1 / DJBridge.scale
        let file = try DJReader(bridge.file), outgoing = try DJReader(pair.outgoing.url), incoming = try DJReader(pair.incoming.url)

        // Same seed, same file.
        let again = try DJRenderer.render(plan, request: request, into: directory)
        XCTAssertEqual(try Data(contentsOf: bridge.file), try Data(contentsOf: again.file))

        let hand = Int(DJBridge.handover * rate), beats = Int(4 * pair.outgoing.track.beat * rate)
        let start = try file.read(hand, beats).channels[0], own = try outgoing.read(Int((bridge.exit * rate).rounded()) + hand, beats).channels[0]
        XCTAssertLessThan(apart(start, own, gain: scale / take.outgoingGain), 0.0002)

        let seam = Int((bridge.verbatim * rate).rounded()), length = try AVAudioFile(forReading: bridge.file).length
        let rest = Int(length) - seam, shift = Int((bridge.shift * rate).rounded())
        let end = try file.read(seam, rest).channels[0], theirs = try incoming.read(seam + shift, rest).channels[0]
        XCTAssertLessThan(apart(end, theirs, gain: scale / take.incomingGain), 0.0002)
        XCTAssertEqual(Int(length) + shift, Int((pair.incoming.track.duration * rate).rounded()), accuracy: 1)
        XCTAssertEqual(bridge.drop + bridge.shift, plan.drop, accuracy: 0.0001)

        // No going back in the outgoing's time, from the exit.
        XCTAssertEqual(bridge.outgoingTime(atItem: 0), bridge.exit, accuracy: 0.001)
        let times = stride(from: 0, to: bridge.drop, by: 0.5).map { bridge.outgoingTime(atItem: $0) }
        XCTAssertTrue(zip(times, times.dropFirst()).allSatisfy { $0 <= $1 })
    }

    /// The checks must hear what a dancer would.
    func testChecksCatchWhatIsSpoiled() throws {
        let pair = try Self.pair.get(), (plan, request) = try plan(pair, .rollSlam)
        let take = try DJRenderer.mix(plan, request: request, outgoing: DJReader(request.outgoing), incoming: DJReader(request.incoming)).0
        XCTAssertEqual(DJCheck.faults(take), [])

        var late = take
        late.incoming = shifted(take.incoming, 0.015)
        XCTAssertFalse(DJCheck.faults(late).isEmpty)

        var weak = take
        for c in 0..<2 { vDSP.multiply(0.6, weak.mix[c][take.drop...], result: &weak.mix[c][take.drop...]) }
        XCTAssertTrue(DJCheck.faults(weak).contains { $0.contains("LU") })

        // The outgoing turned down first: as weak against what was danced to.
        var hidden = take
        hidden.usual = take.usual + 5
        XCTAssertTrue(DJCheck.faults(hidden).contains { $0.contains("under what was heard") })

        // Its first bar small, the average hardly moved.
        var small = take
        let bar = take.drop..<take.drop + Int(4 * take.clock.beat)
        for c in 0..<2 { vDSP.multiply(0.6, small.mix[c][bar], result: &small.mix[c][bar]) }
        XCTAssertTrue(DJCheck.faults(small).contains { $0.contains("first bar") })

        var heavy = take
        vDSP.add(take.outgoing, take.incoming, result: &heavy.outgoing)
        XCTAssertTrue(DJCheck.faults(heavy).contains { $0.contains("two basses") })
    }

    /// A loop known from earlier in the track, where its tempo is still changing: on the beat all the same.
    func testLoopFromTheRampStaysOnTheBeat() throws {
        let pair = try Self.pair.get()
        var (plan, request) = try plan(pair, .rollSlam)
        // While its beat still plays; the short one, that loops what is known.
        plan.hold = 0
        plan.beats = 16
        plan.target = plan.outgoing.time(ofBeat: 240)
        // Halfway up the ramp.
        let bar = -Double(plan.beats + plan.steady + 16)
        plan.outgoing.hooks = [DJClip(start: plan.target + bar * plan.outgoing.beat, beats: 4, score: 0.9)]
        XCTAssertEqual(plan.roll, bar)
        XCTAssertGreaterThan(plan.rampBeats, 16)
        var take = try DJRenderer.mix(plan, request: request, outgoing: DJReader(request.outgoing), incoming: DJReader(request.incoming)).0
        XCTAssertGreaterThanOrEqual(take.looped.count, 8)
        XCTAssertEqual(DJCheck.faults(take), [])
        let clock = take.clock, attacks = DJAttacks(take.outgoing, rate: clock.rate)
        func late(_ beats: [Double]) throws -> Double {
            try XCTUnwrap(attacks.offset(beats.map { clock.sample($0) + Double(take.drop) }, within: 0.03 * clock.rate)) / clock.rate
        }
        let first = -Double(plan.beats)
        XCTAssertEqual(try late((0..<8).map { first + Double($0) }), try late((1...12).map { first - Double($0) }), accuracy: 0.0015)

        // The loop 12 ms late, as from a grid that is not its own: heard.
        let from = take.drop + Int(clock.sample(first)) - 512, shift = Int(0.012 * clock.rate)
        for i in stride(from: take.drop - 1, through: from + shift, by: -1) { take.outgoing[i] = take.outgoing[i - shift] }
        XCTAssertTrue(DJCheck.faults(take).contains { $0.contains("off the beat") })
    }

    func testMixerPlansRendersAndPassesRefusalsOn() async throws {
        let pair = try Self.pair.get(), tracks = [pair.outgoing.url: pair.outgoing.track, pair.incoming.url: pair.incoming.track]
        let mixer = DJMixer { url in
            guard let track = tracks[url] else { throw DJRefusal("no analysis") }
            return track
        }
        let request = DJRequest(outgoing: pair.outgoing.url, incoming: pair.incoming.url, earliestExit: 0, seed: 4)
        let plan = try await mixer.plan(request), renders = directory.appendingPathComponent("renders")
        let bridge = try await mixer.render(plan, for: request, in: renders)
        // One file, nothing half written beside it.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: renders.path), [bridge.file.lastPathComponent])
        do {
            _ = try await mixer.plan(DJRequest(outgoing: directory, incoming: pair.incoming.url, earliestExit: 0))
            XCTFail("a plan without analysis")
        } catch { XCTAssertEqual(error as? DJRefusal, DJRefusal("no analysis")) }
    }

    // MARK: Parts

    func testLimiterHoldsTheCeilingAndLeavesTheRestAlone() {
        let x = (0..<44_100).map { i in Float(sin(Double(i) * 0.05)) * (i > 20_000 && i < 24_000 ? 1.4 : 0.8) }
        var channels = [DJSamples(x), DJSamples(x)]
        let gain = DJEffects.limit(&channels, rate: 44_100) { _ in 1 }
        XCTAssertLessThanOrEqual(vDSP.maximumMagnitude(channels[0]), 1.0001)
        XCTAssertEqual(Array(channels[0][..<19_000]), Array(x[..<19_000]))
        XCTAssertEqual(gain.min() ?? 0, 1 / 1.4, accuracy: 0.02)

        // A quarter of the rate, off the samples: they read 0.71 of its real height.
        let tone = (0..<44_100).map { Float(1.3 * sin(Double($0) * .pi / 2 + .pi / 4)) }
        var hidden = [DJSamples(tone)]
        _ = DJEffects.limit(&hidden, rate: 44_100, top: 1) { _ in 0.95 }
        XCTAssertEqual(vDSP.maximumMagnitude(hidden[0][4410..<39_690]), 0.707, accuracy: 0.03)
    }

    func testStretchKeepsKicksInPlace() throws {
        // A kick every 17 000 samples, played 5 % faster.
        var x = [Float](repeating: 0, count: 300_000)
        for k in 0..<17 { for i in 0..<4000 { x[k * 17_000 + 2000 + i] = Float(sin(Double(i) * 0.02) * exp(-Double(i) / 900)) } }
        let places = (0..<17).map { $0 * 17_000 + 2000 }
        let y = DJStretch.wsola([DJSamples(x)], count: 270_000, attacks: places) { $0 * 1.05 }[0]
        // Where a kick first gets loud.
        func rise(_ x: [Float], near at: Int) -> Int? { (at - 400..<at + 400).first { abs(x[$0]) > 0.5 }.map { $0 - at } }
        for place in places[1..<15] {
            let own = try XCTUnwrap(rise(x, near: place)), heard = try XCTUnwrap(rise([Float](y), near: Int(Double(place) / 1.05)))
            // 2 ms: under what makes two kicks at once sound double.
            XCTAssertLessThanOrEqual(abs(heard - own), 88)
        }
    }

    // MARK: Helpers

    private func plan(_ pair: (outgoing: DJFixture, incoming: DJFixture), _ recipe: DJRecipe) throws -> (DJPlan, DJRequest) {
        let request = DJRequest(outgoing: pair.outgoing.url, incoming: pair.incoming.url, earliestExit: 0, seed: 2)
        let plans = try DJPlanner.plans(from: pair.outgoing.track, to: pair.incoming.track, request: request, only: recipe)
        return (try XCTUnwrap(plans.first), request)
    }

    private func apart(_ x: DJSamples, _ y: DJSamples, gain: Float) -> Float {
        vDSP.maximumMagnitude(vDSP.subtract(vDSP.multiply(gain, x), y))
    }

    private func shifted(_ x: DJSamples, _ seconds: Double) -> DJSamples {
        let n = Int(seconds * DJFixture.rate)
        return DJSamples([Float](repeating: 0, count: n) + x.dropLast(n))
    }
}
