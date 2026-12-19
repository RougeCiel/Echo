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

    func testFadeWhenTemposAreFarApart() {
        let out = AudioAnalyzer.analyze(loop(bpm: 90, seconds: 40, silenceAfter: 37), start: 160)
        let inc = AudioAnalyzer.analyze(loop(bpm: 140, seconds: 30, offset: 1.5))
        let plan = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 200, incoming: inc)
        XCTAssertEqual(plan.style, .fade)
        XCTAssertEqual(plan.exit + plan.length, 197, accuracy: 0.2)
        XCTAssertEqual(plan.entry, 1.5, accuracy: 0.1)
        XCTAssertEqual(plan.rate, 1)
    }

    func testSteadyTempoFoldsDoubleTimeOnly() {
        let a = AudioAnalyzer.analyze(loop(bpm: 128, seconds: 20))
        XCTAssertTrue(AutoMixPlanner.steadyTempo(a, AudioAnalyzer.analyze(loop(bpm: 128, seconds: 20, offset: 0.2))))
        XCTAssertTrue(AutoMixPlanner.steadyTempo(a, AudioAnalyzer.analyze(loop(bpm: 64, seconds: 20))))
        // 3/4 of it: what a ballad's verse often comes out at.
        XCTAssertFalse(AutoMixPlanner.steadyTempo(a, AudioAnalyzer.analyze(loop(bpm: 96, seconds: 20))))
    }

    func testFadeWhenATempoDoesNotHoldThroughTheTrack() {
        let out = AudioAnalyzer.analyze(loop(bpm: 126, seconds: 60, silenceAfter: 56), start: 180)
        let inc = AudioAnalyzer.analyze(loop(bpm: 124, seconds: 40, offset: 2))
        let steady = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 240, incoming: inc,
                                         outgoingMiddle: AudioAnalyzer.analyze(loop(bpm: 126, seconds: 30), start: 105),
                                         incomingMiddle: AudioAnalyzer.analyze(loop(bpm: 124, seconds: 30), start: 90))
        guard case .beatmatched = steady.style else { return XCTFail("\(steady)") }
        let unsteady = AutoMixPlanner.plan(outgoing: out, outgoingDuration: 240, incoming: inc,
                                           incomingMiddle: AudioAnalyzer.analyze(loop(bpm: 93, seconds: 30), start: 90))
        XCTAssertEqual(unsteady.style, .fade)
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
