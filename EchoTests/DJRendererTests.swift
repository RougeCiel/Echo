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

    /// As heard: the outgoing's lows on every beat up to the kill, none of the incoming's before the drop, no hole.
    func testTheGrooveHoldsUntilTheKill() throws {
        let pair = try Self.pair.get()
        for recipe in [DJRecipe.hotCueTrade, .brake] {
            let (plan, request) = try plan(pair, recipe)
            let take = try DJRenderer.mix(plan, request: request, outgoing: DJReader(request.outgoing), incoming: DJReader(request.incoming)).0
            XCTAssertEqual(DJCheck.faults(take), [], "\(recipe)")
            let clock = take.clock
            func lows(_ x: DJSamples) -> (Double) -> Double {
                let low = DJEffects.low(x, cutoff: 150, rate: clock.rate)
                return { DJEffects.dB(DJEffects.energy(low, take.drop + Int(clock.sample($0)), take.drop + Int(clock.sample($0 + 1)))) }
            }
            let ours = lows(take.outgoing), theirs = lows(take.incoming), usual = ours(-Double(plan.beats) - 8), full = theirs(4)
            for beat in stride(from: -Double(plan.beats), to: 0, by: 1) {
                if beat < -4 { XCTAssertGreaterThan(ours(beat), usual - 4, "\(recipe) at \(beat)") }
                XCTAssertLessThan(theirs(beat), full - 25, "\(recipe) at \(beat)")
            }
            if recipe == .hotCueTrade { XCTAssertFalse(take.answers.isEmpty) }
        }
    }

    /// Both melodies heard for most of a long blend, the outgoing's bass under them, and the check hears when one is hidden.
    func testLongBlendKeepsBothTracksHeard() throws {
        let key = DJKey(tonic: 9, minor: true)
        let out = try DJFixture(bpm: 154, beats: 360, kicks: [0..<32, 64..<360], drop: 64, note: 55, key: key, in: directory, name: "long-out")
        let inc = try DJFixture(bpm: 156, beats: 240, kicks: [64..<240], drop: 64, note: 65, key: key, in: directory, name: "long-in")
        let (plan, request) = try plan((out, inc), .longBlend)
        XCTAssertEqual(plan.beats, 64)
        XCTAssertNil(plan.singer)
        var taken: DJTake?
        let bridge = try DJRenderer.render(plan, request: request, into: directory) { taken = $0 }
        let take = try XCTUnwrap(taken), clock = take.clock
        XCTAssertEqual(DJCheck.faults(take), [])
        // The title changes on the drop, its time never going back; the longest bridge fits in the room asked for.
        let times = stride(from: 0, to: bridge.drop, by: 0.5).map { bridge.outgoingTime(atItem: $0) }
        XCTAssertTrue(zip(times, times.dropFirst()).allSatisfy { $0 <= $1 })
        XCTAssertEqual(bridge.drop + bridge.shift, plan.drop, accuracy: 0.0001)
        XCTAssertLessThan(bridge.verbatim, 60)
        // Its last bar rings into the drop, and is gone two bars later.
        func level(_ x: DJSamples, _ from: Double, _ to: Double) -> Double {
            DJEffects.dB(DJEffects.energy(x, take.drop + Int(clock.sample(from)), take.drop + Int(clock.sample(to))))
        }
        XCTAssertGreaterThan(level(take.effects, 0, 2), -60)
        XCTAssertLessThan(level(take.effects, 8.1, 15), -80)

        var hidden = take
        vDSP.multiply(0.05, take.incoming[..<take.drop], result: &hidden.incoming[..<take.drop])
        XCTAssertTrue(DJCheck.faults(hidden).contains { $0.contains("together for") }, "\(DJCheck.faults(hidden))")
        var loud = take
        loud.effects = take.incoming
        XCTAssertTrue(DJCheck.faults(loud).contains { $0.contains("loud echo") })

        // Chords of three notes each: the same, then a tritone away.
        func chord(_ steps: Double) -> DJSamples {
            let turns = [0.0, 3, 7].map { 2 * Double.pi * 440 * pow(2, ($0 + steps) / 12) / clock.rate }
            return DJSamples((0..<take.outgoing.count).map { i -> Float in
                let t = Double(i)
                return Float(0.1 * (sin(turns[0] * t) + sin(turns[1] * t) + sin(turns[2] * t)))
            })
        }
        func clash(_ steps: Double, keys: DJKey?) -> Bool {
            var played = take
            (played.plan.outgoing.key, played.plan.incoming.key) = (keys, keys)
            (played.outgoing, played.incoming) = (chord(0), chord(steps))
            return DJCheck.faults(played).contains { $0.contains("do not go together") }
        }
        XCTAssertFalse(clash(0, keys: nil))
        XCTAssertTrue(clash(6, keys: nil))
        XCTAssertTrue(clash(6, keys: key))
    }

    /// Kick and bass alone on the drop, the outgoing's melody over them until the rest comes in; without it, the check hears the hole.
    func testABareDropIsHeardFull() throws {
        let key = DJKey(tonic: 9, minor: true)
        let out = try DJFixture(bpm: 154, beats: 360, kicks: [0..<32, 64..<360], drop: 64, note: 55, key: key, in: directory, name: "bare-out")
        let inc = try DJFixture(bpm: 156, beats: 240, kicks: [64..<240], drop: 64, note: 65, key: key, bare: 64..<80, in: directory, name: "bare-in")
        let (plan, request) = try plan((out, inc), .bassSwap)
        XCTAssertEqual(plan.cover, 16)
        var taken: DJTake?
        let bridge = try DJRenderer.render(plan, request: request, into: directory) { taken = $0 }
        let take = try XCTUnwrap(taken), clock = take.clock
        XCTAssertEqual(DJCheck.faults(take), [])
        func at(_ beat: Double) -> Int { take.drop + Int(clock.sample(beat)) }
        let high = DJEffects.section(highPass: true, cutoff: 2000, q: 0.7071, rate: clock.rate)
        func highs(_ x: DJSamples, _ a: Double, _ b: Double) -> Double { DJEffects.dB(DJEffects.energy(DJEffects.filter(x, high), at(a), at(b))) }
        let mix = DJWindow(start: 0, channels: take.mix).mono
        XCTAssertGreaterThan(highs(mix, 0, 16), highs(mix, 16, 24) - 6)
        XCTAssertLessThan(highs(take.incoming, 0, 16), highs(mix, 16, 24) - 10)
        // Gone once it is full, the untouched file after that; the title still changes on the drop.
        XCTAssertLessThan(DJEffects.dB(DJEffects.energy(take.outgoing, at(16.1), take.seam)), -60)
        XCTAssertGreaterThan(bridge.verbatim, bridge.drop + 20 * inc.track.beat)
        XCTAssertEqual(bridge.drop + bridge.shift, plan.drop, accuracy: 0.0001)
        let times = stride(from: 0, to: bridge.verbatim, by: 0.5).map { bridge.outgoingTime(atItem: $0) }
        XCTAssertTrue(zip(times, times.dropFirst()).allSatisfy { $0 <= $1 })

        var alone = take
        for i in take.drop..<alone.outgoing.count { alone.outgoing[i] = 0 }
        XCTAssertTrue(DJCheck.faults(alone).contains { $0.contains("a bare drop") }, "\(DJCheck.faults(alone))")
        var loud = take
        vDSP.multiply(20, take.outgoing[take.drop...], result: &loud.outgoing[take.drop...])
        XCTAssertTrue(DJCheck.faults(loud).contains { $0.contains("two kicks") }, "\(DJCheck.faults(loud))")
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

    /// An end that has let go of its beat leads to a full drop: a kick comes in under it, speeds up with it, and it gets denser.
    func testASlackEndRisesToTheDrop() throws {
        let (plan, request) = try slack()
        XCTAssertTrue(plan.isSlack)
        XCTAssertEqual(plan.outgoing.beat(at: plan.target + (try XCTUnwrap(plan.knock)) * plan.outgoing.beat), 100, accuracy: 0.01)
        let take = try DJRenderer.mix(plan, request: request, outgoing: DJReader(request.outgoing), incoming: DJReader(request.incoming)).0
        XCTAssertEqual(DJCheck.faults(take), [])
        let clock = take.clock, rate = clock.rate
        func at(_ beat: Double) -> Int { take.drop + Int(clock.sample(beat)) }
        // Bass again before the last bar, none in it, less at first than later.
        let low = DJEffects.low(DJWindow(start: 0, channels: take.mix).mono, cutoff: 150, rate: rate)
        func bass(_ a: Double, _ b: Double) -> Double { DJEffects.dB(DJEffects.energy(low, at(a), at(b))) }
        XCTAssertGreaterThan(bass(-8, -4), bass(0, 16) - 9)
        XCTAssertLessThan(bass(-3, -1), bass(0, 16) - 20)
        XCTAssertLessThan(bass(-24, -20), bass(-8, -4) - 6)
        // On the outgoing's own beats while it is still slower: the kick speeds up with it.
        let warp = DJRenderer.Warp(plan: plan, tempo: DJTempo(from: plan.outgoing, to: plan.incoming), clock: clock)
        XCTAssertLessThan(warp.time(ofBeat: -32), clock.sample(-32) - 0.04 * rate)
        let attacks = DJAttacks(take.outgoing, rate: rate)
        for beat in [-30.0, -26, -22, -18, -14, -10] {
            let time = warp.time(ofBeat: beat)
            XCTAssertEqual(warp.source(time), warp.zero + beat * warp.beat, accuracy: 1)
            let heard = try XCTUnwrap(attacks.near(time + Double(take.drop), within: 0.02 * rate), "beat \(beat)")
            XCTAssertEqual(heard, time + Double(take.drop), accuracy: 0.006 * rate, "beat \(beat)")
        }

        // 15 ms late, it would trip.
        var late = take
        late.outgoing = shifted(take.outgoing, 0.015)
        XCTAssertTrue(DJCheck.faults(late).contains { $0.contains("knocks") })
    }

    /// No clean kick of its own: the incoming's, without its bass.
    func testASlackEndBorrowsAKick() throws {
        var (plan, request) = try slack()
        plan.outgoing.bands = plan.outgoing.bands.map { [$0[0], $0[0], $0[0], $0[0], $0[0]] }
        XCTAssertNil(plan.knock)
        XCTAssertTrue(plan.isSlack)
        let take = try DJRenderer.mix(plan, request: request, outgoing: DJReader(request.outgoing), incoming: DJReader(request.incoming)).0
        XCTAssertEqual(DJCheck.faults(take), [])
        XCTAssertGreaterThan(DJEffects.dB(DJEffects.energy(take.incoming, take.drop + Int(take.clock.sample(-16)), take.drop + Int(take.clock.sample(-4)))), -40)
    }

    /// Denser, as loud, nothing folded back, and untouched before it starts.
    func testDriveKeepsTheLevelAndDoesNotFold() {
        let rate = 44_100.0, clock = DJClock(rate: rate, beat: 22_050), hz = 5_000.0
        let x = DJSamples((0..<88_200).map { Float(0.05 * sin(2 * .pi * hz * Double($0) / rate)) + ($0 % 11_025 < 40 ? 0.4 : 0) })
        var y = x
        DJEffects.drive(&y, amount: DJCurve([(2, 0), (2, 12)]), start: 0, clock: clock)
        XCTAssertEqual(Array(y[..<43_800]), Array(x[..<43_800]))
        XCTAssertEqual(DJEffects.dB(DJEffects.energy(y, 48_000, 88_000)), DJEffects.dB(DJEffects.energy(x, 48_000, 88_000)), accuracy: 0.7)
        XCTAssertLessThan(vDSP.maximumMagnitude(y[48_000..<88_000]), 0.6 * vDSP.maximumMagnitude(x[48_000..<88_000]))

        // A pure tone: its 5th and 7th harmonics are over the top, and would come back at 19 100 and 9 100 Hz.
        var tone = DJSamples((0..<88_200).map { Float(0.3 * sin(2 * .pi * hz * Double($0) / rate)) })
        DJEffects.drive(&tone, amount: DJCurve([(0, 12)]), start: 0, clock: clock)
        func level(_ hz: Double) -> Double {
            var a = 0.0, b = 0.0
            for i in 22_050..<66_150 { a += Double(tone[i]) * cos(2 * .pi * hz * Double(i) / rate); b += Double(tone[i]) * sin(2 * .pi * hz * Double(i) / rate) }
            return 10 * log10((a * a + b * b) / 22_050 / 22_050 + 1e-20)
        }
        XCTAssertGreaterThan(level(15_000), level(5_000) - 26)
        XCTAssertLessThan(max(level(19_100), level(9_100)), level(5_000) - 60)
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
        // The beats of the plan that was kept, not of the one it may stand in for.
        XCTAssertTrue(DJMixer.attempts(plan, among: DJMixer.others(than: plan, for: request)).contains { $0.recipe == bridge.recipe && $0.beats == bridge.beats })
        // One file, nothing half written beside it.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: renders.path), [bridge.file.lastPathComponent])
        do {
            _ = try await mixer.plan(DJRequest(outgoing: directory, incoming: pair.incoming.url, earliestExit: 0))
            XCTFail("a plan without analysis")
        } catch { XCTAssertEqual(error as? DJRefusal, DJRefusal("no analysis")) }
    }

    func testHighRatesAreRefusedBeforeAnyAnalysis() async throws {
        let high = directory.appendingPathComponent("high.wav"), pair = try Self.pair.get()
        try write([Float](repeating: 0.1, count: 19_200), to: high, rate: 192_000, kAudioFormatLinearPCM)
        let mixer = DJMixer { _ in
            XCTFail("analysed")
            throw DJRefusal("analysed")
        }
        for (outgoing, incoming) in [(high, pair.incoming.url), (pair.outgoing.url, high)] {
            do {
                _ = try await mixer.plan(DJRequest(outgoing: outgoing, incoming: incoming, earliestExit: 0))
                XCTFail("planned")
            } catch { XCTAssertEqual(error as? DJRefusal, DJRefusal("a file at 192 kHz")) }
        }
    }

    /// A file whose audio stops at three quarters: not taken for a shorter track.
    func testADamagedFileIsRefusedNotShortened() async throws {
        let pair = try Self.pair.get(), whole = directory.appendingPathComponent("whole.flac"), cut = directory.appendingPathComponent("cut.flac")
        let audio = try DJReader(pair.incoming.url), length = audio.length
        try write([Float](audio.read(0, length).channels[0]), to: whole, rate: audio.rate, kAudioFormatFLAC)
        let data = try Data(contentsOf: whole)
        try data.prefix(data.count * 3 / 4).write(to: cut)

        var read = 0
        try DJReader(whole).stream(from: 0) { _, _, frames in read += frames }
        XCTAssertEqual(read, length)
        XCTAssertEqual(try DJReader(cut).length, length)
        XCTAssertThrowsError(try DJReader(cut).stream(from: 0) { _, _, _ in }) { XCTAssertTrue($0 is DJUnreadable) }

        // Written: the transition is whole, what follows is not. Nothing stays.
        var (plan, request) = try plan(pair, .rollSlam)
        request.incoming = cut
        let renders = directory.appendingPathComponent("renders")
        try FileManager.default.createDirectory(at: renders, withIntermediateDirectories: true)
        XCTAssertThrowsError(try DJRenderer.render(plan, request: request, into: renders)) { XCTAssertTrue($0 is DJUnreadable, "\($0)") }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: renders.path), [])

        // Known from the analysis already, when it stopped there.
        plan.incoming.duration *= 0.75
        let (short, long) = (plan.incoming, plan.outgoing)
        let mixer = DJMixer { $0 == cut ? short : long }
        do {
            _ = try await mixer.plan(request)
            XCTFail("planned")
        } catch { XCTAssertTrue("\(error)".contains("unreadable"), "\(error)") }
    }

    // MARK: Parts

    #if !os(tvOS)
    /// Cancelled, the isolation gives nothing: as when the system refuses it.
    func testAPhraseLeftInItsMusicIsRefused() async {
        func refusal(_ score: Float) async -> DJRefusal? {
            let task = Task { () -> DJRefusal? in
                while !Task.isCancelled { await Task.yield() }
                let silence = DJWindow(start: 0, channels: (0..<2).map { _ in DJSamples(zeros: 88_200) })
                do { _ = try DJVoice.prepare(silence, clip: DJClip(start: 0, beats: 4, score: score), beat: 17_000, rate: 44_100) } catch { return error as? DJRefusal }
                return nil
            }
            task.cancel()
            return await task.value
        }
        let mixed = await refusal(0.5), bare = await refusal(0.7)
        XCTAssertEqual(mixed, DJRefusal("the voice cannot be isolated"))
        // Alone already: looked at, and there is no word in silence.
        XCTAssertNotNil(bare)
        XCTAssertNotEqual(bare, mixed)
    }
    #endif

    func testRoomIsAskedForFirst() {
        XCTAssertTrue(DJSamples.hasRoom(1 << 20))
        XCTAssertFalse(DJSamples.hasRoom(1 << 60))
    }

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

    /// A bass held between the kicks, slowed down 13 % then sped up 20 %: every kick on the curve, the bass as loud all along.
    func testSpliceKeepsKicksAndBassWhole() throws {
        let rate = 44_100.0, beat = 18_000, count = 40 * beat
        let bass = (0..<count).map { Float(0.3 * sin(2 * .pi * 55 * Double($0) / rate)) }
        var x = bass
        let places = (0..<40).map { $0 * beat + 2000 }
        for place in places { for i in 0..<6000 where place + i < count { x[place + i] += Float(sin(Double(i) * 0.03) * exp(-Double(i) / 900)) } }
        for speed in [0.87, 1.2] {
            // From its own tempo to the other over 20 beats, then held.
            let ramp = Double(20 * beat)
            let source = { (t: Double) in 100 + (t < ramp ? t + (speed - 1) * t * t / (2 * ramp) : ramp * (1 + speed) / 2 + (t - ramp) * speed) }
            let length = Int(32 * Double(beat) / max(1, speed))
            let y = DJStretch.splice([DJSamples(x)], count: length, beats: places, rate: rate, source: source)[0]
            func rise(_ x: [Float], near at: Int) -> Int? { (at - 600..<at + 600).first { abs(x[$0]) > 0.6 }.map { $0 - at } }
            let heard = [Float](y), low = DJEffects.low(y, cutoff: 80, rate: rate)
            XCTAssertEqual(Array(heard[..<2000]), Array(x[100..<2100]))
            for place in places[1...] {
                let at = (0..<length).first { source(Double($0)) >= Double(place) } ?? length
                guard at + beat < length else { break }
                let own = try XCTUnwrap(rise(x, near: place)), new = try XCTUnwrap(rise(heard, near: at))
                // Half a millisecond, and one sample for each rounding.
                XCTAssertEqual(new, own, accuracy: 24, "\(speed) at \(place)")
                // In the second half of the beat, the bass alone: by pieces of two periods.
                for from in stride(from: at + beat / 2, to: at + beat * 3 / 4, by: 1604) {
                    XCTAssertEqual(DJEffects.dB(DJEffects.energy(low, from, from + 1604)), -13.5, accuracy: 1.2, "\(speed) at \(from)")
                }
            }
        }
    }

    /// 13 % apart: the two change tempo together, kick on kick, then play as one, and the outgoing leaves.
    func testTwoTracksMeetAcrossAWideGap() throws {
        let folder = Self.tracks.appendingPathComponent("meeting")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let out = try DJFixture(bpm: 150, beats: 360, kicks: [0..<32, 64..<360], drop: 64, note: 55, isKnown: true, shaker: 0.7, in: folder, name: "fast")
        let inc = try DJFixture(bpm: 130, beats: 280, kicks: [0..<280], drop: 64, note: 55, isKnown: true, in: folder, name: "slow")
        let (plan, request) = try plan((out, inc), .meeting), match = try XCTUnwrap(plan.match)
        let made = try DJRenderer.mix(plan, request: request, outgoing: DJReader(request.outgoing), incoming: DJReader(request.incoming)), bridge = made.1
        var take = made.0
        // These two repeat themselves to the sample, and any change is their greatest. Music moves by 3 to 6 dB from two bars to the next.
        for track in [\DJPlan.outgoing, \DJPlan.incoming] { for n in take.plan[keyPath: track].bands.indices { take.plan[keyPath: track].bands[n] = take.plan[keyPath: track].bands[n].map { $0 - [0, 3, 0, 6, 0, 4, 0, 5][n / 8 % 8] } } }
        XCTAssertEqual(DJCheck.faults(take), [])
        let clock = take.clock, rate = clock.rate, sides = [take.outgoing, take.incoming].map { DJAttacks($0, rate: rate) }
        XCTAssertGreaterThan(take.slid.count, 20)
        // On each beat of the slide, both of them, as soon as more than the click of the incoming is let through.
        for beat in stride(from: -Double(match.entry) + 16, to: 0, by: 1) {
            let at = clock.sample(beat) + Double(take.drop), a = try XCTUnwrap(sides[0].near(at, within: 0.02 * rate)), b = try XCTUnwrap(sides[1].near(at, within: 0.02 * rate))
            XCTAssertEqual(a, b, accuracy: 0.004 * rate, "\(beat)")
        }
        // From one tempo to the other, there and back.
        XCTAssertEqual(clock.sample(-45) - clock.sample(-46), out.track.beat * rate, accuracy: 2)
        XCTAssertEqual(clock.sample(-1) - clock.sample(-2), inc.track.beat * rate, accuracy: 0.01)
        for beat in stride(from: -60.0, to: 20, by: 0.7) { XCTAssertEqual(clock.beats(at: clock.sample(beat)), beat, accuracy: 1e-6) }
        // The title changes on the drop; the incoming's own file goes on from there, and the time shown never goes back.
        XCTAssertEqual(bridge.drop + bridge.shift, plan.drop, accuracy: 0.0001)
        let shown = stride(from: 0, to: bridge.drop, by: 0.5).map { bridge.outgoingTime(atItem: $0) }
        XCTAssertTrue(zip(shown, shown.dropFirst()).allSatisfy { $0 <= $1 })
        XCTAssertLessThanOrEqual(bridge.verbatim, plan.longestBridge)
        func level(_ x: DJSamples, _ from: Double, _ to: Double) -> Double {
            DJEffects.dB(DJEffects.energy(x, take.drop + Int(clock.sample(from)), take.drop + Int(clock.sample(to))))
        }
        XCTAssertGreaterThan(level(take.outgoing, 0, Double(match.ride) / 2), -50)
        XCTAssertLessThan(level(take.outgoing, Double(match.ride) + 1, 38), -80)

        // Nothing sinks on the way there, though the incoming is softer.
        for gain in [Float(1.2), 1.6] {
            let louder = DJRequest(outgoing: request.outgoing, incoming: request.incoming, earliestExit: 0, outgoingGain: gain, incomingGain: 1, seed: 2)
            XCTAssertGreaterThanOrEqual(try DJRenderer.mix(plan, request: louder, outgoing: DJReader(request.outgoing), incoming: DJReader(request.incoming)).0.ride, 0)
        }
        XCTAssertGreaterThan(level(take.mix[0], -16, 0), level(take.mix[0], -Double(match.entry) - 8, -Double(match.entry)) - 0.3)

        // Together they are more than either alone; without the outgoing on top, there is no meeting.
        let moment = try XCTUnwrap(DJPeak.moment(take.mix, incoming: take.incoming, usual: take.usual, plan: take.plan, clock: clock, drop: take.drop))
        XCTAssertGreaterThanOrEqual(moment.louder, 0)
        XCTAssertNil(moment.fault)
        var alone = take
        for c in 0..<2 { for i in take.drop..<take.seam { alone.mix[c][i] = take.incoming[i] } }
        XCTAssertTrue(DJCheck.faults(alone).contains { $0.contains(DJPeak.lostBeat) || $0.hasPrefix("the meeting ") }, "\(DJCheck.faults(alone))")
        // Gone halfway: it is the whole ride that counts.
        var short = take
        for c in 0..<2 { for i in take.drop + Int(clock.sample(Double(match.ride) / 2))..<take.seam { short.mix[c][i] = take.incoming[i] } }
        XCTAssertTrue(DJCheck.faults(short).contains { $0.contains(DJPeak.lostBeat) || $0.hasPrefix("the meeting ") }, "\(DJCheck.faults(short))")
        // The same notes up to the drop, others once both are at full level: most keys would do better.
        var astray = take
        func chord(_ notes: [Double], _ i: Int) -> Float { notes.reduce(0) { $0 + 0.1 * Float(sin(2 * .pi * $1 * Double(i) / rate)) } }
        for i in 0..<take.seam {
            astray.outgoing[i] = chord([440, 523.25, 659.26], i)
            astray.incoming[i] = i < take.drop ? astray.outgoing[i] : chord([493.88, 587.33, 739.99, 783.99], i)
        }
        XCTAssertTrue(DJCheck.faults(astray).contains { $0.contains("other keys would do better") }, "\(DJCheck.faults(astray))")
        // One note in common once at full level, and hardly a better key: refused, however well they agreed on the way in.
        for i in take.drop..<take.seam { astray.incoming[i] = chord([415.3, 440, 466.16, 493.88], i) }
        XCTAssertTrue(DJCheck.faults(astray).contains { $0.contains("at full level") }, "\(DJCheck.faults(astray))")
        // One bar of it 3.5 dB down: a hole, however full the rest.
        var hole = take
        for c in 0..<2 { for i in take.drop + Int(clock.sample(8))..<take.drop + Int(clock.sample(12)) { hole.mix[c][i] *= 0.67 } }
        XCTAssertTrue(DJCheck.faults(hole).contains { $0.contains("under the beat at 8") }, "\(DJCheck.faults(hole))")
        // What was softer and duller before the bass changes hands: the moment shows.
        var plain = take
        for c in 0..<2 { let low = DJEffects.low(DJSamples(take.mix[c][..<take.drop]), cutoff: 900, rate: rate); for i in 0..<take.drop { plain.mix[c][i] = low[i] * 0.6 } }
        XCTAssertLessThanOrEqual(try XCTUnwrap(DJCheck.step(take)), DJCheck.mostStep)
        XCTAssertTrue(DJCheck.faults(plain).contains { $0.contains("the hand-over shows") }, "\(DJCheck.faults(plain))")
        // Half of it 3 dB lower just as the bass changes hands: heard too.
        var sagging = take
        let eight = take.drop..<take.drop + Int(clock.sample(8))
        for c in 0..<2 { for i in eight { sagging.mix[c][i] *= 0.7 } }
        XCTAssertTrue(DJCheck.faults(sagging).contains { $0.contains("lost at the hand-over") }, "\(DJCheck.faults(sagging))")

        // One that lands from nowhere, one that has already gone, and a kick beside the other: heard.
        let entry = take.drop + Int(clock.sample(-10)), ride = take.drop + Int(clock.sample(2))
        var sudden = take, gone = take, late = take
        vDSP.clear(&sudden.incoming[..<entry])
        XCTAssertTrue(DJCheck.faults(sudden).contains { $0.contains("only before it leads") }, "\(DJCheck.faults(sudden))")
        vDSP.clear(&gone.outgoing[ride...])
        XCTAssertTrue(DJCheck.faults(gone).contains { $0.contains("the outgoing gone") }, "\(DJCheck.faults(gone))")
        let shift = Int(0.012 * rate)
        for i in stride(from: take.drop - 1, through: shift, by: -1) { late.incoming[i] = late.incoming[i - shift] }
        XCTAssertTrue(DJCheck.faults(late).contains { $0.contains("ms apart") }, "\(DJCheck.faults(late))")
    }

    /// As loud as the louder of the two at least, plainly over what was playing, and more in one way without losing the other.
    func testAMeetingMustBeAPeak() {
        func fault(_ louder: Double, _ hits: Double, _ fuller: Double, risen: Double = 0.7) -> String? { DJPeak.Moment(louder: louder, hits: hits, fuller: fuller, risen: risen).fault }
        XCTAssertNil(fault(0, 0.13, 0))
        // Flat: no louder than the outgoing already was, but for what nobody hears.
        XCTAssertTrue(try XCTUnwrap(fault(0.4, 0.2, 3, risen: 0.4)).contains("hardly over the outgoing"))
        XCTAssertNil(fault(0.8, -0.2, 0.5))
        XCTAssertTrue(try XCTUnwrap(fault(-0.1, 1, 3)).contains("under one track alone"))
        XCTAssertTrue(try XCTUnwrap(fault(2, 0.1, 0.4)).contains("adds nothing"))
        XCTAssertTrue(try XCTUnwrap(fault(1, -0.9, 3)).contains(DJPeak.lostBeat))
        XCTAssertTrue(try XCTUnwrap(fault(1, 1, -2)).contains("duller"))
    }

    /// The outgoing on top comes up until the two stand over either alone, and gives way on the kicks rather than the beat.
    func testTheOutgoingIsTurnedUpWhereTheyMeet() throws {
        let rate = 22_050.0, clock = DJClock(rate: rate, beat: 9000), drop = 48 * 9000, count = drop + 40 * 9000 + 4500
        var random = DJRandom(3)
        let noise = (0..<count).map { _ in Float(random.unit() - 0.5) }
        // Alone, together, alone; the outgoing much too low once it rides.
        func mix(_ riding: Float, _ from: Int) -> [DJSamples] { let x = (0..<count).map { i in noise[i] * 0.5 + (i >= drop && i < drop + 16 * 9000 ? noise[(i + from) % count] * riding : 0) }; return [DJSamples(x), DJSamples(x)] }
        var made = mix(0.1, 5000), stems = [DJSamples(zeros: count), made[0], [], []]
        var riding = [DJSamples]()
        for _ in 0..<2 { riding.append(DJSamples((0..<16 * 9000).map { noise[(drop + $0 + 5000) % count] * 0.1 })) }
        let plan = DJPlan(recipe: .meeting, drop: 64 * 60 / 150, target: 64 * 60 / 150, beats: 16, rampBeats: 16, exit: 0, outgoing: try Self.pair.get().outgoing.track,
                          incoming: try Self.pair.get().incoming.track, seed: 1, match: DJMatch(entry: 16, ride: 16, loop: 0, fit: 1))
        func louder(_ x: [DJSamples]) throws -> Double { try XCTUnwrap(DJPeak.moment(x, incoming: stems[1], usual: -90, plan: plan, clock: clock, drop: drop)).louder }
        let before = try louder(made)
        DJPeak.balance(&made, &stems, &riding, usual: -90, under: 2, plan: plan, clock: clock, drop: drop)
        XCTAssertGreaterThan(try louder(made), before + 0.2)
        XCTAssertLessThanOrEqual(try louder(made), DJPeak.wanted + 0.1)
        // Nothing before the drop has moved.
        XCTAssertEqual(Array(made[0][..<drop]), Array(mix(0.1, 5000)[0][..<drop]))
    }

    /// A semitone up at the same speed: every kick where it was, the notes 6 % higher.
    func testTunedMovesThePitchAlone() throws {
        let rate = 44_100.0, count = 300_000
        let x = DJSamples((0..<count).map { Float(0.4 * sin(2 * .pi * 440 * Double($0) / rate)) }), up = pow(2, 1 / 12.0)
        let y = DJStretch.tuned([x], count: 250_000, attacks: stride(from: 2000, to: count, by: 17_000).map { $0 }, wide: nil, pitch: { _ in up }) { $0 + 4096 }[0]
        XCTAssertEqual(y.count, 250_000)
        let part = Array(y[50_000..<200_000]), crossings = zip(part, part.dropFirst()).count { $0 < 0 && $1 >= 0 }
        XCTAssertEqual(Double(crossings) * rate / Double(part.count), 440 * up, accuracy: 3)
    }

    // MARK: Helpers

    private func write(_ x: [Float], to url: URL, rate: Double, _ format: AudioFormatID) throws {
        let settings: [String: Any] = [AVFormatIDKey: format, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(x.count))!
        buffer.frameLength = AVAudioFrameCount(x.count)
        for c in 0..<2 { x.withUnsafeBufferPointer { buffer.floatChannelData![c].update(from: $0.baseAddress!, count: x.count) } }
        try file.write(from: buffer)
    }

    private func plan(_ pair: (outgoing: DJFixture, incoming: DJFixture), _ recipe: DJRecipe) throws -> (DJPlan, DJRequest) {
        let request = DJRequest(outgoing: pair.outgoing.url, incoming: pair.incoming.url, earliestExit: 0, seed: 2)
        let plans = try DJPlanner.plans(from: pair.outgoing.track, to: pair.incoming.track, request: request, only: recipe)
        return (try XCTUnwrap(plans.first), request)
    }

    /// The outgoing's own drop, after 40 beats without its kick, taken by the incoming's.
    private func slack() throws -> (DJPlan, DJRequest) {
        let pair = try Self.pair.get()
        var out = try DJFixture(bpm: 151, beats: 264, kicks: [0..<160, 200..<264], drop: 200, note: 55, in: directory, name: "slack")
        // The fixture has the same level in each band: its kicks are all bass, the hundredth the cleanest.
        out.track.bands = out.track.level.enumerated().map { n, level in
            out.track.kick[n] ? [level, level - 15, level - 15, level - 15, n == 100 ? level - 30 : level - 15] : [level - 20, level, level, level, level]
        }
        let request = DJRequest(outgoing: out.url, incoming: pair.incoming.url, earliestExit: 0, seed: 2)
        let target = out.track.time(ofBeat: 200)
        return (DJPlan(recipe: .dropSwap, drop: pair.incoming.track.drops[0].time, target: target, beats: 16, rampBeats: 32, exit: target - 54 * out.track.beat,
                       outgoing: out.track, incoming: pair.incoming.track, seed: 2), request)
    }

    private func apart(_ x: DJSamples, _ y: DJSamples, gain: Float) -> Float {
        vDSP.maximumMagnitude(vDSP.subtract(vDSP.multiply(gain, x), y))
    }

    private func shifted(_ x: DJSamples, _ seconds: Double) -> DJSamples {
        let n = Int(seconds * DJFixture.rate)
        return DJSamples([Float](repeating: 0, count: n) + x.dropLast(n))
    }
}
