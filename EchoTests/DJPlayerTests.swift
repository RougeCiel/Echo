import AVFoundation
import XCTest
@testable import EchoKit

/// The player's side of AutoMix DJ: the setting, times, timing and statistics.
final class DJPlayerTests: XCTestCase {
    // MARK: Setting

    func testModeComesFromTheOldSwitch() {
        XCTAssertEqual(TransitionMode.stored(nil, oldAutomix: false), .fade)
        XCTAssertEqual(TransitionMode.stored(nil, oldAutomix: true), .automix)
        XCTAssertEqual(TransitionMode.stored("dj", oldAutomix: false), .dj)
        XCTAssertEqual(TransitionMode.stored("fade", oldAutomix: true), .fade)
        XCTAssertEqual(TransitionMode.stored("later", oldAutomix: true), .automix)
    }

    // MARK: Times

    /// Exit at 200 s, a loop from item 10 to 20, the drop at 30 on 60 s of the incoming, alone from 40.
    private let bridge = DJBridge(recipe: .rollSlam, file: URL(fileURLWithPath: "/dj.caf"), exit: 200, drop: 30, verbatim: 40, shift: 30, trimDB: -1,
                                  outgoingTimes: [.init(item: 0, file: 200), .init(item: 10, file: 210),
                                                  .init(item: 20, file: 210), .init(item: 30, file: 220)])

    func testOutgoingTimeStandsStillInALoop() {
        let map = ItemTimeMap.leaving(bridge)
        XCTAssertEqual(map.fileTime(forItem: 5), 205)
        XCTAssertEqual(map.fileTime(forItem: 15), 210)
        XCTAssertEqual(map.fileTime(forItem: 25), 215)
        XCTAssertEqual(map.fileTime(forItem: 99), 220)
        XCTAssertTrue(map.isLeaving)
        // Any seek opens the outgoing file again.
        XCTAssertEqual(map.reopensBefore, .infinity)
    }

    func testIncomingTimeFromTheDropOn() {
        let map = ItemTimeMap.entered(bridge)
        XCTAssertEqual(map.fileTime(forItem: 30), 60)
        XCTAssertEqual(map.fileTime(forItem: 100), 130)
        XCTAssertEqual(map.itemTime(forFile: 130), 100)
        // Jumped to: the clock may still say before.
        XCTAssertEqual(map.fileTime(forItem: 4), 60)
        XCTAssertEqual(map.reopensBefore, 60)
        XCTAssertEqual(map.settles, 70)
        XCTAssertFalse(map.isLeaving)
    }

    func testCurveMapIsTheCurve() {
        let curve = TempoCurve(segments: [TempoSegment(fileStart: 10, fileLength: 11, rate: 1.1)])
        let map = ItemTimeMap.curve(curve)
        for t in [0, 11, 15.5, 21, 60] {
            XCTAssertEqual(map.fileTime(forItem: t), curve.fileTime(forItem: t))
            XCTAssertEqual(map.itemTime(forFile: t), curve.itemTime(forFile: t))
        }
        XCTAssertEqual(map.reopensBefore, curve.end)
        XCTAssertEqual(map.settles, curve.end)
    }

    func testHandOverGainsAddUpToOne() {
        let cut = TapCut(at: 100)
        XCTAssertEqual(cut.gain(at: 99), 1)
        XCTAssertEqual(cut.gain(at: 100.01), 0.5, accuracy: 1e-4)
        XCTAssertEqual(cut.gain(at: 100.02), 0, accuracy: 1e-4)
        XCTAssertEqual(cut.gain(at: 130), 0)
    }

    func testProbeFindsTheTapsSoundInTheFile() throws {
        var noise = SystemRandomNumberGenerator()
        let file = (0..<20000).map { _ in Float.random(in: -1...1, using: &noise) }
        // At another level, as after a gain.
        let heard = file[5000..<5000 + TapProbe.length].map { $0 * 0.3 }
        XCTAssertEqual(TapProbe.lag(of: heard, in: file, apart: 88), 5000)
        // Silence, another sound, a held note (found everywhere): nothing is said.
        XCTAssertNil(TapProbe.lag(of: [Float](repeating: 0, count: 4096), in: file, apart: 88))
        XCTAssertNil(TapProbe.lag(of: (0..<4096).map { _ in Float.random(in: -1...1, using: &noise) }, in: file, apart: 88))
        let note = (0..<20000).map { Float(sin(Double($0) * 2 * .pi * 100 / 44100)) }
        XCTAssertNil(TapProbe.lag(of: Array(note[5000..<9096]), in: note, apart: 88))
    }

    func testProbeIsFedAcrossBuffers() {
        let probe = TapProbe()
        let samples = (0..<6000).map { Float($0) }
        func feed(_ from: Int, _ count: Int, time: Double) {
            samples.withUnsafeBufferPointer { probe.feed($0.baseAddress! + from, frames: count, time: time, rate: 1000) }
        }
        feed(0, 1000, time: 0)
        XCTAssertNil(probe.take())
        probe.ask()
        feed(0, 1000, time: 7)
        // A seek in between: from the start again.
        feed(1000, 3000, time: 20)
        feed(4000, 2000, time: 23)
        let taken = probe.take()
        XCTAssertEqual(taken?.time, 20)
        XCTAssertEqual(taken?.samples.first, 1000)
        XCTAssertEqual(taken?.samples.last, Float(1000 + TapProbe.length - 1))
        XCTAssertNil(probe.take())
    }

    // MARK: Timing

    private func step(_ stage: DJSchedule.Stage, _ now: Double, of duration: Double = 400) -> DJSchedule.Step {
        DJSchedule.step(stage, now: now, remaining: duration - now)
    }

    func testStepsUpToTheExit() {
        XCTAssertEqual(step(.planned(exit: 200), 124), .wait)
        XCTAssertEqual(step(.planned(exit: 200), 125), .render)
        XCTAssertEqual(step(.planned(exit: 200), 192), .missed)
        XCTAssertEqual(step(.rendering(exit: 200), 191), .wait)
        XCTAssertEqual(step(.rendering(exit: 200), 192), .missed)
        XCTAssertEqual(step(.ready(exit: 200), 193), .wait)
        XCTAssertEqual(step(.ready(exit: 200), 194), .arm)
        XCTAssertEqual(step(.ready(exit: 200), 197), .arm)
        XCTAssertEqual(step(.ready(exit: 200), 197.1), .missed)
    }

    func testAutoMixKeepsItsWindow() {
        // Nothing rendered with 125 s left: DJ gives up, wherever its exit is.
        XCTAssertEqual(step(.planning, 274), .wait)
        XCTAssertEqual(step(.planning, 275), .giveUp)
        XCTAssertEqual(step(.planned(exit: 380), 275), .giveUp)
        XCTAssertEqual(step(.rendering(exit: 380), 275), .giveUp)
        // An exit near the end is rendered early enough for that answer.
        XCTAssertEqual(step(.planned(exit: 380), 234), .wait)
        XCTAssertEqual(step(.planned(exit: 380), 235), .render)
        // Rendered: it stays DJ's.
        XCTAssertEqual(step(.ready(exit: 380), 300), .wait)
    }

    func testAShortTrackHasItsChance() {
        XCTAssertEqual(DJSchedule.answerBy(from: 300), 125)
        // Entered on its drop with 110 s to go: half a minute to be ready.
        let answerBy = DJSchedule.answerBy(from: 110)
        XCTAssertEqual(answerBy, 80)
        XCTAssertEqual(DJSchedule.step(.planned(exit: 90), now: 42, remaining: 108, answerBy: answerBy), .render)
        XCTAssertEqual(DJSchedule.step(.rendering(exit: 90), now: 70, remaining: 80, answerBy: answerBy), .giveUp)
        XCTAssertEqual(DJSchedule.answerBy(from: 70), 60)
    }

    func testTracksLeftToAutoMix() {
        let file = URL(fileURLWithPath: "/a.m4a"), stream = URL(string: "http://127.0.0.1/a")!
        func track(_ seconds: Double) -> Track { Track(id: "1", title: "A", artists: [], duration: seconds) }
        func refused(_ a: Double, _ b: Double, from: URL? = nil, to: URL? = nil) -> Bool {
            DJSchedule.refusal(outgoing: track(a), outgoingFile: from ?? file, outgoingDuration: a,
                               incoming: track(b), incomingFile: to ?? file) != nil
        }
        XCTAssertFalse(refused(300, 300))
        XCTAssertFalse(refused(300, 0))
        XCTAssertTrue(refused(89, 300))
        XCTAssertTrue(refused(300, 601))
        XCTAssertTrue(refused(300, 300, from: stream))
        XCTAssertTrue(refused(300, 300, to: stream))
    }

    func testSeedIsStable() {
        XCTAssertEqual(DJSchedule.seed(outgoing: "1", incoming: "2"), DJSchedule.seed(outgoing: "1", incoming: "2"))
        XCTAssertNotEqual(DJSchedule.seed(outgoing: "1", incoming: "2"), DJSchedule.seed(outgoing: "2", incoming: "1"))
    }

    // MARK: Statistics

    func testWhatTheMixLeavesOutIsNotGivenUp() {
        let date = Date(timeIntervalSince1970: 1_798_000_000)
        let track = Track(id: "1", title: "A", artists: [], duration: 300)
        var stats = ListeningStats()
        stats.heard(track, seconds: 110, at: date)
        stats.countPlay(track, at: date)
        XCTAssertLessThan(stats.heardShare(of: ["1"])!, ListeningStats.droppedShare)
        // Entered at 70 s, left with 120 s to go: all of the rest was heard.
        stats.mixedOut(track, seconds: 70, at: date)
        stats.mixedOut(track, seconds: 120, at: date)
        XCTAssertEqual(stats.heardShare(of: ["1"])!, 1, accuracy: 1e-9)
        XCTAssertEqual(stats.summary(.all).seconds, 110)
    }

    func testSkippedAfterItsDropIsStillGivenUp() {
        let date = Date(timeIntervalSince1970: 1_798_000_000)
        let track = Track(id: "1", title: "A", artists: [], duration: 300)
        var stats = ListeningStats()
        stats.mixedOut(track, seconds: 150, at: date)
        stats.heard(track, seconds: 10, at: date)
        XCTAssertLessThan(stats.heardShare(of: ["1"])!, ListeningStats.droppedShare)
    }

    func testMixedOutAddsUpAndOldFilesLoad() throws {
        let date = Date(timeIntervalSince1970: 1_798_000_000)
        let track = Track(id: "1", title: "A", artists: [], duration: 300)
        var a = ListeningStats(), b = ListeningStats()
        a.mixedOut(track, seconds: 10, at: date)
        b.mixedOut(track, seconds: 5, at: date)
        XCTAssertEqual(a.adding(b).months.values.first?.mixedOut?["1"], 15)
        var old = ListeningStats()
        old.heard(track, seconds: 10, at: date)
        let json = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        XCTAssertFalse(json.contains("mixedOut"))
        XCTAssertEqual(try JSONDecoder().decode(ListeningStats.self, from: Data(json.utf8)), old)
    }

    // MARK: The test mixer

    func testTrivialMixerJoinsBothFilesToTheSample() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rate = 44100.0
        func write(_ name: String, _ value: (Int) -> Float) throws -> URL {
            let url = folder.appendingPathComponent(name)
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 441_000)!
            buffer.frameLength = 441_000
            for c in 0..<2 { for i in 0..<441_000 { buffer.floatChannelData![c][i] = value(i) } }
            try file.write(from: buffer)
            return url
        }
        let out = try write("out.caf") { Float($0 % 1000) / 1000 }
        let inc = try write("in.caf") { -Float($0 % 700) / 700 }
        let mixer = TrivialMixer(lead: 2, entry: 3)
        let request = DJRequest(outgoing: out, incoming: inc, earliestExit: 5, outgoingGain: 0.5)
        let bridge = try await mixer.render(try await mixer.plan(request), for: request, in: folder)
        XCTAssertEqual(bridge.exit, 5)
        XCTAssertEqual(bridge.drop, 2)
        XCTAssertEqual(bridge.shift, 1)
        let file = try AVAudioFile(forReading: bridge.file)
        // Two seconds of bridge, then the incoming to its real end.
        XCTAssertEqual(file.length, AVAudioFramePosition(9 * rate))
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let samples = buffer.floatChannelData![1]
        for i in [882, 40000, 88199] {
            XCTAssertEqual(samples[i] / DJBridge.scale, 0.5 * Float((220_500 + i) % 1000) / 1000, accuracy: 1e-4)
        }
        for i in [88200, 200_000, 396_899] {
            XCTAssertEqual(samples[i] / DJBridge.scale, -Float((132_300 + i - 88200) % 700) / 700, accuracy: 1e-4)
        }
        XCTAssertEqual(samples[0], 0)
    }
}
