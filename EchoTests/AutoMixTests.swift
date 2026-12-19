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

    func testDecodesTheEndOfAFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("automix-\(UUID().uuidString).flac")
        try Fixture.data("tone.flac").write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let result = try XCTUnwrap(AudioAnalyzer.analyze(file: url, from: -1, seconds: 60))
        XCTAssertGreaterThan(result.duration, 0)
        XCTAssertEqual(result.analysis.start, max(0, result.duration - 1), accuracy: 0.01)
        XCTAssertFalse(result.analysis.loudness.isEmpty)
    }
}
