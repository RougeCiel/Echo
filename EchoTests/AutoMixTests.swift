import AVFoundation
import XCTest
@testable import EchoKit

final class AutoMixTests: XCTestCase {
    private let sr = AudioAnalyzer.sampleRate

    /// A four-on-the-floor loop: a kick (low thump) on every beat, louder on
    /// the first of each bar, and a hi-hat between beats.
    private func loop(bpm: Double, seconds: Double, offset: Double = 0, silenceAfter: Double? = nil, tone: Bool = false) -> [Float] {
        let n = Int(seconds * sr)
        var out = [Float](repeating: 0, count: n)
        let period = 60 / bpm
        var k = 0
        var t = offset
        while t < seconds {
            let start = Int(t * sr)
            let accent: Float = k % 4 == 0 ? 1 : 0.6
            for i in 0..<Int(0.12 * sr) where start + i < n {
                let x = Double(i) / sr
                out[start + i] += accent * Float(sin(2 * .pi * 55 * x) * exp(-x * 30))
            }
            let hat = Int((t + period / 2) * sr)
            for i in 0..<Int(0.02 * sr) where hat + i < n {
                out[hat + i] += 0.15 * Float.random(in: -1...1) * Float(exp(-Double(i) / sr * 200))
            }
            t += period
            k += 1
        }
        if tone {
            for i in 0..<n { out[i] += 0.2 * Float(sin(2 * .pi * 440 * Double(i) / sr) + 0.5 * sin(2 * .pi * 880 * Double(i) / sr)) }
        }
        if let s = silenceAfter { for i in Int(s * sr)..<n { out[i] = 0 } }
        return out
    }

    func testFindsTheTempoAndTheBeats() {
        let a = AudioAnalyzer.analyze(loop(bpm: 128, seconds: 30, offset: 0.25))
        XCTAssertEqual(a.bpm ?? 0, 128, accuracy: 1.5)
        XCTAssertGreaterThan(a.confidence, 0.2)
        // A beat near 0.25 s (within a frame or two).
        XCTAssertTrue(a.beats.contains { abs($0 - 0.25) < 0.05 }, "\(a.beats.prefix(4))")
        // The accented beat starts the bar.
        let first = a.downbeats.first ?? -1
        XCTAssertEqual((first - 0.25) / (60 / 128.0) .truncatingRemainder(dividingBy: 4), 0, accuracy: 0.2)
    }

    func testVoiceBandScoresATonalSoundAboveDrums() {
        let drums = AudioAnalyzer.analyze(loop(bpm: 120, seconds: 8))
        let sung = AudioAnalyzer.analyze(loop(bpm: 120, seconds: 8, tone: true))
        XCTAssertGreaterThan(sung.mean(sung.voice, from: 0, to: 8), drums.mean(drums.voice, from: 0, to: 8) + 0.1)
    }

    func testStretchFoldsDoubleTimeAndRefusesFarTempos() {
        XCTAssertEqual(AutoMixPlanner.stretch(from: 124, to: 128) ?? 0, 128 / 124.0, accuracy: 1e-9)
        XCTAssertEqual(AutoMixPlanner.stretch(from: 64, to: 128) ?? 0, 1, accuracy: 1e-9)
        XCTAssertNil(AutoMixPlanner.stretch(from: 100, to: 128))
        // Within 8 %, and a 72 BPM rap track against a 140 BPM one (folded).
        XCTAssertEqual(AutoMixPlanner.stretch(from: 120, to: 128) ?? 0, 128 / 120.0, accuracy: 1e-9)
        XCTAssertEqual(AutoMixPlanner.stretch(from: 72, to: 140) ?? 0, 140 / 144.0, accuracy: 1e-9)
        XCTAssertNil(AutoMixPlanner.stretch(from: 117, to: 128))
    }

    func testBeatmatchedPlanStartsOnDownbeatsAndEndsBeforeTheSilence() {
        // Outgoing: 60 s window of a 240 s track at 126 BPM, silent for its last 4 s.
        let out = AudioAnalyzer.analyze(loop(bpm: 126, seconds: 60, silenceAfter: 56), start: 180)
        // Incoming: 2 s of silence, then 124 BPM.
        let inc = AudioAnalyzer.analyze(loop(bpm: 124, seconds: 40, offset: 2))
        let plan = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 240, incoming: inc)
        guard case .beatmatched(let beats) = plan.style else { return XCTFail("\(plan)") }
        XCTAssertEqual(beats, 32)
        XCTAssertEqual(plan.rate, 126 / 124.0, accuracy: 0.02)
        XCTAssertLessThanOrEqual(plan.exit + plan.length, 236.5)
        XCTAssertGreaterThan(plan.exit, 200)
        XCTAssertTrue(out.downbeats.contains { abs($0 - plan.exit) < 0.001 })
        XCTAssertEqual(plan.entry, 2, accuracy: 0.1)
    }

    func testBlendWhenTemposAreFarApart() throws {
        // Outgoing: 90 BPM, its music ending at 197 s; incoming: 140 BPM from 1.5 s.
        let out = AudioAnalyzer.analyze(loop(bpm: 90, seconds: 40, silenceAfter: 37), start: 160)
        let inc = AudioAnalyzer.analyze(loop(bpm: 140, seconds: 30, offset: 1.5))
        let plan = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 200, incoming: inc)
        // 8 bars at 90 BPM would take 21 s: 4 bars, a whole number of them.
        XCTAssertEqual(plan.style, .blend(beats: 16))
        let period = try XCTUnwrap(out.beatPeriod)
        XCTAssertEqual(plan.length, 16 * period, accuracy: 1e-9)
        XCTAssertGreaterThan(plan.length, 8)
        XCTAssertLessThanOrEqual(plan.length, AutoMixPlanner.blendLongest)
        // From an outgoing downbeat, ending with the music.
        XCTAssertTrue(out.downbeats.contains { abs($0 - plan.exit) < 0.001 })
        XCTAssertLessThanOrEqual(plan.exit + plan.length, 197 + period / 2)
        XCTAssertGreaterThan(plan.exit + plan.length, 197 - 4 * period)
        // The incoming track on its own first downbeat, at its own tempo.
        XCTAssertEqual(plan.entry, 1.5, accuracy: 0.1)
        XCTAssertTrue(inc.downbeats.contains { abs($0 - plan.entry) < 0.001 })
        XCTAssertEqual(plan.rate, 1)
        XCTAssertEqual(plan.recovery, 0)
        // Its bass comes in on one of its bars near the middle.
        let swap = plan.entry + plan.bassSwap * plan.length
        XCTAssertTrue(inc.downbeats.contains { abs($0 - swap) < 0.001 }, "\(swap)")
        XCTAssertEqual(plan.bassSwap, 0.5, accuracy: 0.2)
    }

    func testBlendTakesEightBarsAtAFastTempo() {
        let out = AudioAnalyzer.analyze(loop(bpm: 140, seconds: 60, silenceAfter: 57), start: 140)
        let inc = AudioAnalyzer.analyze(loop(bpm: 100, seconds: 30, offset: 0.5))
        let plan = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 200, incoming: inc)
        // 8 bars (13.7 s), whether the pulse is read at 140 or at half time.
        guard case .blend = plan.style else { return XCTFail("\(plan)") }
        XCTAssertEqual(plan.length, 32 * 60 / 140, accuracy: 0.2)
        XCTAssertLessThanOrEqual(plan.exit + plan.length, 197.3)
        XCTAssertTrue(out.downbeats.contains { abs($0 - plan.exit) < 0.001 })
    }

    func testFadeWithoutABeatSkipsTheSilence() {
        // A held tone ending at 195 s, then silence; no clear pulse in it.
        let sr = self.sr
        var tone = (0..<Int(40 * sr)).map { Float(0.3 * sin(2 * .pi * 220 * Double($0) / sr)) }
        for i in Int(35 * sr)..<tone.count { tone[i] = 0 }
        var out = AudioAnalyzer.analyze(tone, start: 160)
        out.confidence = 0.1
        let inc = AudioAnalyzer.analyze(loop(bpm: 120, seconds: 30, offset: 1))
        let plan = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 200, incoming: inc)
        XCTAssertEqual(plan.style, .fade)
        XCTAssertEqual(plan.length, AutoMixPlanner.fadeLength)
        XCTAssertEqual(plan.exit + plan.length, 195, accuracy: 0.2)
        XCTAssertEqual(plan.entry, 1, accuracy: 0.1)
        XCTAssertEqual(plan.rate, 1)
    }

    func testSteadyTempoFoldsDoubleTimeOnly() {
        let a = AudioAnalyzer.analyze(loop(bpm: 128, seconds: 20))
        XCTAssertTrue(AutoMixPlanner.steadyTempo(a, AudioAnalyzer.analyze(loop(bpm: 128, seconds: 20, offset: 0.2))))
        XCTAssertTrue(AutoMixPlanner.steadyTempo(a, AudioAnalyzer.analyze(loop(bpm: 64, seconds: 20))))
        // 3/4 of it: what a ballad's verse often comes out at.
        XCTAssertFalse(AutoMixPlanner.steadyTempo(a, AudioAnalyzer.analyze(loop(bpm: 96, seconds: 20))))
        // A live band drifting by 2 %.
        XCTAssertTrue(AutoMixPlanner.steadyTempo(a, AudioAnalyzer.analyze(loop(bpm: 125.5, seconds: 20))))
    }

    func testBlendWhenATempoDoesNotHoldThroughTheTrack() {
        let out = AudioAnalyzer.analyze(loop(bpm: 126, seconds: 60, silenceAfter: 56), start: 180)
        let inc = AudioAnalyzer.analyze(loop(bpm: 124, seconds: 40, offset: 2))
        let steady = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 240, incoming: inc,
                                         outgoingMiddle: AudioAnalyzer.analyze(loop(bpm: 126, seconds: 30), start: 105),
                                         incomingMiddle: AudioAnalyzer.analyze(loop(bpm: 124, seconds: 30), start: 90))
        guard case .beatmatched = steady.style else { return XCTFail("\(steady)") }
        let unsteady = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 240, incoming: inc,
                                           incomingMiddle: AudioAnalyzer.analyze(loop(bpm: 93, seconds: 30), start: 90))
        // Not stretched, still mixed on the bars.
        guard case .blend = unsteady.style else { return XCTFail("\(unsteady)") }
        XCTAssertEqual(unsteady.rate, 1)
    }

    // MARK: Energy (electronic music)

    /// An analysis made of sections, each `beats` long at a level (dB), a
    /// bass level (dB) and a voice score.
    private func envelope(bpm: Double, start: Double = 0, _ sections: [(beats: Int, loud: Float, bass: Float, voice: Float)],
                          confidence: Double = 0.8) -> AudioAnalysis {
        let hop = Double(AudioAnalyzer.hopSize) / AudioAnalyzer.sampleRate, period = 60 / bpm
        let total = sections.reduce(0) { $0 + $1.beats }
        let frames = Int(Double(total) * period / hop)
        var loud = [Float](repeating: -120, count: frames), bass = loud, voice = [Float](repeating: 0, count: frames)
        var b = 0
        for s in sections {
            for f in Int(Double(b) * period / hop)..<min(frames, Int(Double(b + s.beats) * period / hop)) {
                loud[f] = s.loud
                bass[f] = s.bass
                voice[f] = s.voice
            }
            b += s.beats
        }
        let zeros = [Float](repeating: 0, count: frames)
        return AudioAnalysis(hop: hop, start: start, loudness: loud, onset: zeros, lowOnset: zeros, voice: voice, bass: bass,
                             bpm: bpm, confidence: confidence, beats: (0..<total).map { start + Double($0) * period }, downbeatPhase: 0)
    }

    func testFirstDropSkipsTheIntroAndAFill() {
        XCTAssertEqual(AutoMixPlanner.firstDrop(Array(repeating: false, count: 64) + Array(repeating: true, count: 64), from: 0), 64)
        var fill = Array(repeating: false, count: 32) + Array(repeating: true, count: 64)
        fill[40] = false
        XCTAssertEqual(AutoMixPlanner.firstDrop(fill, from: 0), 32)
        var riser = Array(repeating: false, count: 64)
        riser[20] = true
        XCTAssertNil(AutoMixPlanner.firstDrop(riser, from: 0), "one loud hit is no section")
    }

    func testLastPeakEndFindsTheOutroNotADip() {
        var full = Array(repeating: true, count: 96) + Array(repeating: false, count: 48)
        full[50] = false
        XCTAssertEqual(AutoMixPlanner.lastPeakEnd(full, before: full.count), 96)
        XCTAssertNil(AutoMixPlanner.lastPeakEnd(Array(repeating: true, count: 100), before: 100))
    }

    /// The user's case: a kick-less intro after an outro. The overlap runs
    /// from the outgoing track's last peak end to the incoming one's drop:
    /// its build-up over the outro, the drop once the outgoing track is gone.
    func testTheOverlapRunsFromThePeakEndToTheDrop() {
        let inc = envelope(bpm: 160, [(64, -18, -32, 0), (96, -8, -10, 0)])
        let out = envelope(bpm: 165, start: 180, [(250, -8, -10, 0), (64, -16, -14, 0), (16, -120, -120, 0)])
        let plan = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 180 + 330 * 60 / 165.0, incoming: inc)
        XCTAssertEqual(plan.style, .beatmatched(beats: 32))
        XCTAssertEqual(plan.rate, 165 / 160.0, accuracy: 1e-3)
        XCTAssertEqual(plan.bassSwap, 0.5)
        XCTAssertEqual(plan.entry, inc.beats[32], accuracy: 1e-6, "the intro's last 8 bars, not its start")
        XCTAssertEqual(plan.entry + plan.length * plan.rate, inc.beats[64], accuracy: 0.01, "the drop as the overlap ends")
        // The peak ends on beat 250, half a bar: its bar line (248) starts the overlap.
        XCTAssertEqual(plan.exit, out.beats[248], accuracy: 1e-6, "the overlap from the peak end")
    }

    /// An outro shorter than the overlap: it starts up to half of it before the peak end.
    func testAShortOutroStartsTheOverlapBeforeThePeakEnd() {
        let inc = envelope(bpm: 160, [(64, -18, -32, 0), (96, -8, -10, 0)])
        let out = envelope(bpm: 160, start: 180, [(248, -8, -10, 0), (20, -16, -14, 0), (16, -120, -120, 0)])
        let plan = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 180 + 284 * 0.375, incoming: inc)
        XCTAssertEqual(plan.style, .beatmatched(beats: 32))
        XCTAssertEqual(plan.entry + plan.length * plan.rate, inc.beats[64], accuracy: 0.01, "the drop as the overlap ends")
        XCTAssertEqual(plan.exit, out.beats[236], accuracy: 1e-6, "the latest bar whose overlap fits in the music")
    }

    /// A crash on the beat before the drop: the drop stays on its bar.
    func testAnchorsStayOnTheBars() {
        let inc = envelope(bpm: 160, [(63, -18, -32, 0), (97, -8, -10, 0)])
        let out = envelope(bpm: 160, start: 180, [(249, -8, -10, 0), (65, -16, -14, 0)])
        let plan = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 180 + 314 * 0.375, incoming: inc)
        XCTAssertEqual(plan.entry + plan.length * plan.rate, inc.beats[64], accuracy: 0.01)
        let exitBeat = out.beats.firstIndex { abs($0 - plan.exit) < 1e-6 } ?? -1
        XCTAssertEqual(exitBeat % 4, 0, "the exit on a bar")
        XCTAssertEqual(AutoMixPlanner.onBar(5, phase: 1, count: 100, later: true), 5)
        XCTAssertEqual(AutoMixPlanner.onBar(7, phase: 1, count: 100, later: true), 9)
        XCTAssertEqual(AutoMixPlanner.onBar(7, phase: 1, count: 100, later: false), 5)
        XCTAssertEqual(AutoMixPlanner.onBar(98, phase: 0, count: 100, later: true), 96)
    }

    func testADropSoonAfterTheStartSwapsEarlier() {
        let inc = envelope(bpm: 128, [(8, -18, -32, 0), (96, -8, -10, 0)])
        let out = envelope(bpm: 128, start: 180, [(200, -8, -10, 0), (48, -16, -14, 0)])
        let plan = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 180 + 248 * 60 / 128.0, incoming: inc)
        XCTAssertEqual(plan.entry, inc.beats[0], accuracy: 1e-6)
        XCTAssertEqual(plan.bassSwap, 8 / 32.0, accuracy: 1e-9)
    }

    func testFullFromTheStartKeepsTodaysPlan() {
        let inc = envelope(bpm: 128, [(128, -8, -10, 0)])
        let out = envelope(bpm: 128, start: 180, [(240, -8, -10, 0)])
        let plan = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 180 + 240 * 60 / 128.0, incoming: inc)
        XCTAssertEqual(plan.entry, inc.beats[0], accuracy: 0.05)
        XCTAssertEqual(plan.bassSwap, 0.5)
    }

    /// Nearly as loud as the drop: it plays as it is.
    func testANearlyFullIntroIsNotSkipped() {
        let inc = envelope(bpm: 160, [(64, -11.5, -12, 0), (96, -8, -10, 0)])
        let out = envelope(bpm: 160, start: 180, [(250, -8, -10, 0), (64, -16, -14, 0)])
        let plan = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 180 + 314 * 0.375, incoming: inc)
        XCTAssertEqual(plan.entry, 0, accuracy: 0.05)
    }

    /// A song's verse, sung over its bassline, is never skipped; a DJ intro
    /// with a synth (tonal, but bass-less) is.
    func testASungVerseIsNotSkippedButASynthIntroIs() {
        let out = envelope(bpm: 160, start: 180, [(250, -8, -10, 0), (64, -16, -14, 0)])
        let verse = envelope(bpm: 160, [(64, -13, -12, 0.5), (96, -8, -10, 0.5)])
        XCTAssertEqual(AutoMixPlanner.plan(outgoing: out, outgoingDuration: 180 + 314 * 0.375, incoming: verse).entry, 0, accuracy: 0.05)
        let synth = envelope(bpm: 160, [(64, -13, -30, 0.5), (96, -8, -10, 0.2)])
        let plan = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 180 + 314 * 0.375, incoming: synth)
        XCTAssertEqual(plan.entry + plan.length * plan.rate, synth.beats[64], accuracy: 0.01)
    }

    func testTheExitIsNeverBeforeTheEarliest() {
        let inc = envelope(bpm: 160, [(64, -18, -32, 0), (96, -8, -10, 0)])
        let out = envelope(bpm: 165, start: 180, [(250, -8, -10, 0), (64, -16, -14, 0), (16, -120, -120, 0)])
        let earliest = out.beats[240]
        let plan = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 180 + 330 * 60 / 165.0, incoming: inc, earliestExit: earliest)
        XCTAssertGreaterThanOrEqual(plan.exit, earliest)
        XCTAssertLessThanOrEqual(plan.exit + plan.length, 180 + 314 * 60 / 165.0 + 0.2)
    }

    /// A tempo read at half time would make 32 beats last 25 s.
    func testABeatmatchedOverlapStaysShort() {
        let inc = envelope(bpm: 80, [(128, -8, -10, 0)])
        let out = envelope(bpm: 78, start: 180, [(120, -8, -10, 0)])
        let plan = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 180 + 120 * 60 / 78.0, incoming: inc)
        guard case .beatmatched = plan.style else { return XCTFail("\(plan)") }
        XCTAssertLessThanOrEqual(plan.length, AutoMixPlanner.matchedLongest)
    }

    /// The user's second transition: a kick-less intro read at 2/3 of the
    /// tempo, which the track's clearer middle gives: laid on its grid.
    func testAClearerMiddleFixesAnIntroReadAtTwoThirds() {
        var misread = AudioAnalyzer.analyze(loop(bpm: 160, seconds: 60))
        misread.bpm = 106.7
        misread.confidence = 0.21
        let middle = AudioAnalyzer.analyze(loop(bpm: 160, seconds: 30), start: 90)
        let (fixed, steady) = AutoMixPlanner.resolved(misread, middle: middle)
        XCTAssertTrue(steady)
        XCTAssertEqual(fixed.bpm ?? 0, 160, accuracy: 1.5)
        XCTAssertGreaterThanOrEqual(fixed.confidence, 0.3)
        let out = AudioAnalyzer.analyze(loop(bpm: 160, seconds: 60, silenceAfter: 57), start: 140)
        guard case .beatmatched = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 200, incoming: misread,
                                                      incomingMiddle: middle).style else { return XCTFail() }
    }

    /// The other way round: an end clearer than a middle misread at 2/3 keeps its own tempo.
    func testAClearerEndIsNotPulledToAMisreadMiddle() {
        let end = AudioAnalyzer.analyze(loop(bpm: 155, seconds: 60))
        var middle = AudioAnalyzer.analyze(loop(bpm: 155, seconds: 30), start: 90)
        middle.bpm = 103.4
        middle.confidence = max(0.3, end.confidence - 0.05)
        let (kept, steady) = AutoMixPlanner.resolved(end, middle: middle)
        XCTAssertTrue(steady)
        XCTAssertEqual(kept.bpm ?? 0, end.bpm ?? -1, accuracy: 1e-9)
    }

    func testBassFollowsTheLowNotTheHighs() {
        func tone(_ hz: Double) -> AudioAnalysis {
            AudioAnalyzer.analyze((0..<Int(4 * sr)).map { Float(0.3 * sin(2 * .pi * hz * Double($0) / sr)) })
        }
        let low = tone(55), high = tone(1000)
        XCTAssertGreaterThan(low.powerMean(low.bass, from: 0.5, to: 3.5), high.powerMean(high.bass, from: 0.5, to: 3.5) + 20)
        XCTAssertEqual(low.powerMean(low.loudness, from: 0.5, to: 3.5), high.powerMean(high.loudness, from: 0.5, to: 3.5), accuracy: 1)
    }

    func testMixSwapsBassesAndKeepsTheLevel() {
        let plan = AutoMixPlan(style: .beatmatched(beats: 32), exit: 0, entry: 0, length: 60, rate: 1.02, recovery: 6.5, bassSwap: 0.5)
        let start = plan.mix(at: 0), middle = plan.mix(at: 0.45), end = plan.mix(at: 1)
        XCTAssertEqual(start.outgoing, 1); XCTAssertEqual(start.incoming, 0)
        XCTAssertEqual(middle.outgoingBassDB, 0); XCTAssertLessThan(middle.incomingBassDB, -20)
        XCTAssertLessThan(plan.mix(at: 0.6).outgoingBassDB, -20); XCTAssertEqual(plan.mix(at: 0.6).incomingBassDB, 0, accuracy: 0.01)
        XCTAssertEqual(end.outgoing, 0); XCTAssertEqual(end.incoming, 1)
        XCTAssertEqual(plan.incomingRate(after: 10), 1.02, accuracy: 1e-9)
        XCTAssertEqual(plan.incomingRate(after: 70), 1, accuracy: 1e-9)
        XCTAssertEqual(middle.outgoingHighPassHz, 0); XCTAssertEqual(end.outgoingHighPassHz, 0)
    }

    func testBlendMixHoldsTheBassBackThenSweepsTheOutgoingTrackOut() {
        let plan = AutoMixPlan(style: .blend(beats: 32), exit: 0, entry: 0, length: 15, rate: 1, recovery: 0, bassSwap: 0.45)
        let start = plan.mix(at: 0), before = plan.mix(at: 0.4), after = plan.mix(at: 0.55), late = plan.mix(at: 0.8), end = plan.mix(at: 1)
        XCTAssertEqual(start.outgoing, 1); XCTAssertEqual(start.incoming, 0)
        XCTAssertLessThan(start.incomingBassDB, -20); XCTAssertEqual(start.outgoingHighPassHz, 0)
        // Before the swap: the outgoing track whole, the incoming one rising without its bass.
        XCTAssertEqual(before.outgoing, 1); XCTAssertGreaterThan(before.incoming, 0.8)
        XCTAssertEqual(before.outgoingBassDB, 0); XCTAssertLessThan(before.incomingBassDB, -20)
        XCTAssertEqual(before.outgoingHighPassHz, 0)
        // After it: basses traded, the outgoing track filtered from below and fading.
        XCTAssertLessThan(after.outgoingBassDB, -20); XCTAssertEqual(after.incomingBassDB, 0, accuracy: 0.01)
        XCTAssertEqual(after.incoming, 1, accuracy: 1e-6)
        XCTAssertGreaterThan(after.outgoingHighPassHz, Float(AutoMixPlan.highPassFrom))
        XCTAssertGreaterThan(late.outgoingHighPassHz, after.outgoingHighPassHz)
        XCTAssertLessThan(late.outgoing, after.outgoing)
        XCTAssertEqual(end.outgoing, 0, accuracy: 1e-6); XCTAssertEqual(end.incoming, 1)
        XCTAssertEqual(end.outgoingHighPassHz, Float(AutoMixPlan.highPassTo), accuracy: 1)
        XCTAssertEqual(plan.incomingRate(after: 5), 1)
    }

    func testHighPassCutsTheLowsAndKeepsTheHighs() {
        let f = Biquad.highPass(frequency: 1000, sampleRate: 44100)
        XCTAssertLessThan(f.response(at: 60, sampleRate: 44100), -40)
        XCTAssertEqual(f.response(at: 1000, sampleRate: 44100), -3, accuracy: 0.2)
        XCTAssertEqual(f.response(at: 10000, sampleRate: 44100), 0, accuracy: 0.2)
    }
}

final class AutoMixFileTests: XCTestCase {
    /// Read by chunks: the end of a file longer than one, its tempo and its duration.
    func testReadsTheLastMinuteOfALongerFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("automix-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let rate = AudioAnalyzer.sampleRate, seconds = 90.0, period = 60 / 120.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * rate)))
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) {
            let t = Double(i) / rate
            let x = t.truncatingRemainder(dividingBy: period)
            let v = Float(sin(2 * .pi * 55 * x) * exp(-x * 30))
            buffer.floatChannelData![0][i] = v
            buffer.floatChannelData![1][i] = v
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let result = try XCTUnwrap(AudioAnalyzer.analyze(file: url, from: -60, seconds: 60))
        XCTAssertEqual(result.duration, seconds, accuracy: 0.01)
        XCTAssertEqual(result.analysis.start, 30, accuracy: 0.01)
        XCTAssertEqual(result.analysis.end, seconds, accuracy: 0.2)
        XCTAssertEqual(result.analysis.bpm ?? 0, 120, accuracy: 1.5)
    }

    /// Two minutes of a 96 kHz stereo file, converted a chunk at a time.
    func testReadsTwoMinutesOfAHighRateFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("automix-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let rate = 96000.0, seconds = 150.0, period = 60 / 128.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let chunk = AVAudioFrameCount(rate * 10)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk))
        var written = 0
        while written < Int(seconds * rate) {
            buffer.frameLength = chunk
            for i in 0..<Int(chunk) {
                let t = Double(written + i) / rate
                let x = t.truncatingRemainder(dividingBy: period)
                let v = Float(sin(2 * .pi * 55 * x) * exp(-x * 30))
                buffer.floatChannelData![0][i] = v
                buffer.floatChannelData![1][i] = v
            }
            try file.write(from: buffer)
            written += Int(chunk)
        }
        let result = try XCTUnwrap(AudioAnalyzer.analyze(file: url, from: -120, seconds: 120))
        XCTAssertEqual(result.duration, seconds, accuracy: 0.01)
        XCTAssertEqual(result.analysis.start, 30, accuracy: 0.01)
        XCTAssertEqual(result.analysis.end, seconds, accuracy: 0.2)
        XCTAssertEqual(result.analysis.bpm ?? 0, 128, accuracy: 1.5)
    }

    func testDecodesTheEndOfAFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("automix-\(UUID().uuidString).flac")
        try Fixture.data("tone.flac").write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let result = try XCTUnwrap(AudioAnalyzer.analyze(file: url, from: -1, seconds: 60))
        XCTAssertGreaterThan(result.duration, 0)
        XCTAssertEqual(result.analysis.start, max(0, result.duration - 1), accuracy: 0.01)
        XCTAssertFalse(result.analysis.loudness.isEmpty)
    }

    // MARK: Tempo curve (baked into the incoming item)

    /// The plan logged for the transition whose glide dropped out.
    private let logged = AutoMixPlan(style: .beatmatched(beats: 32), exit: 164.363773, entry: 0.04644, length: 11.635342,
                                     rate: 1.051026, recovery: 6.5, bassSwap: 0.5)

    func testTempoSegmentsCoverTheOverlapThenTheGlide() {
        let plan = logged
        let segments = plan.tempoSegments()
        XCTAssertEqual(segments.count, 1 + AutoMixPlan.glideSlices)
        XCTAssertEqual(plan.tempoSegments(slices: 24).count, 25)
        XCTAssertEqual(segments[0], TempoSegment(fileStart: plan.entry, fileLength: plan.length * plan.rate, rate: plan.rate))
        for (a, b) in zip(segments, segments.dropFirst()) {
            // Contiguous in the file, rates falling towards 1 in small steps.
            XCTAssertEqual(a.fileStart + a.fileLength, b.fileStart, accuracy: 1e-9)
            XCTAssertLessThan(b.rate, a.rate)
            XCTAssertGreaterThan(b.rate, 1)
            XCTAssertLessThanOrEqual(a.rate - b.rate, 0.005)
        }
        for (a, b) in zip(plan.tempoSegments(slices: 24), plan.tempoSegments(slices: 24).dropFirst()) {
            XCTAssertLessThanOrEqual(a.rate - b.rate, 0.004)
        }
        // Played, they last the overlap and the glide.
        XCTAssertEqual(segments.reduce(0) { $0 + $1.itemLength }, plan.length + plan.recovery, accuracy: 1e-9)
        // Even at the largest stretch, a step stays under 0.75 %.
        var widest = plan
        widest.rate = 1 + AutoMixPlanner.maxStretch
        let steps = zip(widest.tempoSegments(), widest.tempoSegments().dropFirst()).map { $0.rate - $1.rate }
        XCTAssertLessThanOrEqual(steps.max() ?? 1, 0.0075)
    }

    func testTempoLeadAlignsItemAndFileAfterTheGlide() {
        let plan = logged
        XCTAssertEqual(plan.tempoLead, 0.7595, accuracy: 1e-3)
        XCTAssertEqual(plan.tempoEnd, 18.94, accuracy: 0.01)
        XCTAssertEqual(plan.itemTime(forFile: plan.entry), plan.tempoLead + plan.entry, accuracy: 1e-9)
        for f in stride(from: plan.tempoEnd, through: 300, by: 0.37) {
            XCTAssertEqual(plan.itemTime(forFile: f), f)
            XCTAssertEqual(plan.fileTime(forItem: f), f)
        }
        // Before the entry: the file shifted by the lead.
        XCTAssertEqual(plan.fileTime(forItem: 0), -plan.tempoLead, accuracy: 1e-9)
        // At the glide's end both mappings meet the identity.
        XCTAssertEqual(plan.itemTime(forFile: plan.tempoEnd - 1e-9), plan.tempoEnd, accuracy: 1e-6)
    }

    func testTempoMappingsRoundTrip() {
        let plan = logged
        var last = -Double.infinity
        for f in stride(from: 0, through: 40, by: 0.01) {
            let c = plan.itemTime(forFile: f)
            XCTAssertEqual(plan.fileTime(forItem: c), f, accuracy: 1e-9)
            XCTAssertGreaterThan(c, last)
            last = c
        }
    }

    func testTheOverlapKeepsTheBeatsAtTheMatchedTempo() {
        // The incoming beats land on the outgoing ones: x seconds of file take x / rate.
        let plan = logged
        let start = plan.itemTime(forFile: plan.entry)
        for x in stride(from: 0, to: plan.length * plan.rate, by: 0.25) {
            XCTAssertEqual(plan.itemTime(forFile: plan.entry + x) - start, x / plan.rate, accuracy: 1e-9)
        }
        // The overlap ends on the wall clock where the plan says.
        XCTAssertEqual(plan.itemTime(forFile: plan.entry + plan.length * plan.rate) - start, plan.length, accuracy: 1e-9)
    }

    func testASlowDownHasNoLeadAndRunsBehindItsFileAfterTheGlide() {
        // The incoming track faster than the outgoing one: rate < 1, each span
        // lasts longer than its file. No empty lead (a negative one cannot be
        // inserted), the item runs `tail` behind its file after the glide.
        for rate in [0.92, 0.95, 0.99] {
            var plan = logged
            plan.rate = rate
            let curve = plan.tempoCurve
            let segments = curve.segments
            XCTAssertEqual(segments.count, 1 + AutoMixPlan.glideSlices)
            for (a, b) in zip(segments, segments.dropFirst()) {
                XCTAssertEqual(a.fileStart + a.fileLength, b.fileStart, accuracy: 1e-9)
                XCTAssertGreaterThan(b.rate, a.rate)
                XCTAssertLessThan(b.rate, 1)
            }
            XCTAssertEqual(segments.reduce(0) { $0 + $1.itemLength }, plan.length + plan.recovery, accuracy: 1e-9)
            XCTAssertEqual(plan.tempoLead, 0)
            XCTAssertEqual(plan.tempoTail, segments.reduce(0) { $0 + $1.itemLength - $1.fileLength }, accuracy: 1e-9)
            XCTAssertGreaterThan(plan.tempoTail, 0)
            // The entry in item time: the file's, never negative.
            XCTAssertEqual(plan.itemTime(forFile: plan.entry), plan.entry, accuracy: 1e-9)
            XCTAssertEqual(plan.itemTime(forFile: 0), 0)
            for f in stride(from: plan.tempoEnd, through: 300, by: 0.37) {
                XCTAssertEqual(plan.itemTime(forFile: f), f + plan.tempoTail, accuracy: 1e-9)
                XCTAssertEqual(plan.fileTime(forItem: f + plan.tempoTail), f, accuracy: 1e-9)
            }
            var last = -Double.infinity
            for f in stride(from: 0, through: 40, by: 0.01) {
                let c = plan.itemTime(forFile: f)
                XCTAssertEqual(plan.fileTime(forItem: c), f, accuracy: 1e-9)
                XCTAssertGreaterThan(c, last)
                last = c
            }
            // The beats still land at the matched tempo.
            let start = plan.itemTime(forFile: plan.entry)
            for x in stride(from: 0, to: plan.length * plan.rate, by: 0.25) {
                XCTAssertEqual(plan.itemTime(forFile: plan.entry + x) - start, x / plan.rate, accuracy: 1e-9)
            }
        }
        // A speed-up has no tail.
        XCTAssertEqual(logged.tempoTail, 0)
    }

    func testNoStretchNoTempoCurve() {
        var plan = logged
        plan.rate = 1
        XCTAssertEqual(plan.tempoSegments(), [])
        XCTAssertEqual(plan.tempoLead, 0)
        XCTAssertEqual(plan.tempoEnd, plan.entry)
        XCTAssertNil(plan.tempoCurve.end)
        for c in [0, 0.5, 12, 100.0] {
            XCTAssertEqual(plan.fileTime(forItem: c), c)
            XCTAssertEqual(plan.itemTime(forFile: c), c)
        }
        // No glide: the overlap alone is stretched (never a rate set while playing).
        plan = logged
        plan.recovery = 0
        XCTAssertEqual(plan.tempoSegments(), [TempoSegment(fileStart: plan.entry, fileLength: plan.length * plan.rate, rate: plan.rate)])
        XCTAssertEqual(plan.tempoLead, plan.length * plan.rate - plan.length, accuracy: 1e-9)
        XCTAssertEqual(plan.tempoEnd, plan.entry + plan.length * plan.rate, accuracy: 1e-9)
    }
}
