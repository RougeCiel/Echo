import AVFoundation
import os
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

    func testLockScreenFollowsTheLoops() {
        let map = ItemTimeMap.leaving(bridge)
        XCTAssertEqual(map.rate(atItem: 5), 1)
        XCTAssertEqual(map.rate(atItem: 15), 0)
        XCTAssertEqual(map.rate(atItem: 25), 1)
        XCTAssertEqual(ItemTimeMap.entered(bridge).rate(atItem: 40), 1)
    }

    /// Slowed down over a minute: the times shown and the lock screen's speed follow.
    func testTimesFollowALongSlide() {
        let points = (0...8).map { k -> DJBridge.Point in
            let u = Double(k) * 7.5
            return .init(item: 2 + u, file: 202 + u - 0.13 * u * u / 120)
        }
        let slide = DJBridge(recipe: .echoOut, file: URL(fileURLWithPath: "/dj.caf"), exit: 200, drop: 76, verbatim: 84, shift: 0, trimDB: 0,
                             outgoingTimes: [.init(item: 0, file: 200)] + points)
        let map = ItemTimeMap.leaving(slide)
        for u in stride(from: 0.0, through: 60, by: 0.5) {
            XCTAssertEqual(map.fileTime(forItem: 2 + u), 202 + u - 0.13 * u * u / 120, accuracy: 0.02)
        }
        XCTAssertEqual(map.rate(atItem: 1), 1, accuracy: 1e-6)
        XCTAssertEqual(map.rate(atItem: 58), 0.88, accuracy: 0.01)
        // A bridge of 84 s near the end of the outgoing is still asked for before AutoMix's turn.
        XCTAssertEqual(DJSchedule.step(.planned(exit: 200), now: 126, remaining: 180), .render)
        XCTAssertEqual(DJSchedule.step(.ready(exit: 200), now: 195, remaining: 111), .arm)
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
        var clock = TapClock()
        let samples = (0..<6000).map { Float($0) }
        func feed(_ from: Int, _ count: Int, told: Double) {
            let time = clock.start(told: told, rate: 1000)
            clock.advance(count)
            samples.withUnsafeBufferPointer { probe.feed($0.baseAddress! + from, frames: count, time: time, rate: 1000, clock: clock) }
        }
        feed(0, 1000, told: 0)
        XCTAssertNil(probe.take())
        probe.ask()
        feed(0, 1000, told: 1)
        // A seek in between: from the start again. Then a time that wanders.
        feed(1000, 3000, told: 20)
        feed(4000, 2000, told: 23.009)
        let taken = probe.take()
        XCTAssertEqual(taken?.time, 20)
        XCTAssertEqual(taken?.clock.jumps, 1)
        XCTAssertEqual(taken?.samples.first, 1000)
        XCTAssertEqual(taken?.samples.last, Float(1000 + TapProbe.length - 1))
        XCTAssertNil(probe.take())
    }

    /// Two items on the same controls, each with its render thread: it used to write past its end.
    func testProbeFedByTwoTapsAtOnce() {
        let probe = TapProbe(), done = OSAllocatedUnfairLock(initialState: false)
        let taps = DispatchGroup()
        for frames in [511, 1024] {
            DispatchQueue.global(qos: .userInteractive).async(group: taps) {
                let samples = [Float](repeating: Float(frames), count: frames)
                while !done.withLock({ $0 }) {
                    samples.withUnsafeBufferPointer { probe.feed($0.baseAddress!, frames: frames, time: 0, rate: 44100, clock: TapClock()) }
                }
            }
        }
        var taken = 0
        let end = Date().addingTimeInterval(1)
        while Date() < end {
            probe.ask()
            if let sample = probe.take() {
                taken += 1
                XCTAssertTrue(sample.samples.allSatisfy { $0 == 511 || $0 == 1024 })
            }
        }
        done.withLock { $0 = true }
        taps.wait()
        XCTAssertGreaterThan(taken, 0)
    }

    func testTapClockCountsSamplesAndSeesJumps() {
        var clock = TapClock()
        // As macOS tells them: nothing at first, then up to 11 ms off.
        XCTAssertEqual(clock.start(told: .nan, rate: 1000), 0)
        clock.advance(100)
        for (n, told) in [0.092, 0.211, 0.299].enumerated() {
            XCTAssertEqual(clock.start(told: told, rate: 1000), 0.1 * Double(n + 1), accuracy: 1e-9)
            clock.advance(100)
        }
        XCTAssertEqual(clock.jumps, 0)
        XCTAssertEqual(clock.start(told: 61.2, rate: 1000), 61.2)
        clock.advance(100)
        XCTAssertEqual(clock.start(told: 61.29, rate: 1000), 61.3, accuracy: 1e-9)
        XCTAssertEqual(clock.jumps, 1)
    }

    func testAnItemOpenedWithoutPreciseTiming() {
        XCTAssertTrue(TapProbe.seeksExactly(URL(fileURLWithPath: "/a.M4A")))
        XCTAssertFalse(TapProbe.seeksExactly(URL(fileURLWithPath: "/a.flac")))
        XCTAssertFalse(TapProbe.seeksExactly(URL(fileURLWithPath: "/a.mp3")))
        // As measured, then one AAC packet away on either side.
        XCTAssertTrue(TapProbe.holds(late: -0.0106, rate: 44100, spectral: false))
        XCTAssertTrue(TapProbe.holds(late: -0.0005, rate: 48000, spectral: false))
        XCTAssertFalse(TapProbe.holds(late: -0.0005 - 1024 / 48000, rate: 48000, spectral: false))
        XCTAssertFalse(TapProbe.holds(late: -0.0106 + 1024 / 48000, rate: 48000, spectral: false))
        XCTAssertTrue(TapProbe.holds(late: 4096 / 44100, rate: 44100, spectral: true))
        XCTAssertFalse(TapProbe.holds(late: 5120 / 44100, rate: 44100, spectral: true))
    }

    func testALevelTakenOverIsGivenBackSlowly() throws {
        XCTAssertNil(TapGlide(decibels: 0, from: 0))
        let glide = try XCTUnwrap(TapGlide(decibels: -3, from: 40))
        func decibels(_ time: Double) -> Double { 20 * log10(Double(glide.gain(at: time))) }
        XCTAssertEqual(decibels(0), -3, accuracy: 1e-3)
        XCTAssertEqual(decibels(40), -3, accuracy: 1e-3)
        XCTAssertEqual(decibels(55), -1.5, accuracy: 1e-3)
        XCTAssertEqual(glide.gain(at: 70), 1)
        XCTAssertEqual(glide.gain(at: 300), 1)
        XCTAssertGreaterThan(try XCTUnwrap(TapGlide(decibels: 1.5, from: 0)).gain(at: 1), 1)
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

    /// What may stand in for a plan: the same wherever the player's one-second look falls, and never sooner than it can be ready.
    func testStandInsAreThoseStillAhead() {
        func soonest(_ now: Double, exit: Double = 200, of duration: Double = 400) -> Double {
            DJSchedule.soonestStandIn(exit: exit, now: now, remaining: duration - now, answerBy: DJSchedule.window)
        }
        XCTAssertEqual(soonest(125), 147)
        XCTAssertEqual(soonest(125.99), 147)
        // Asked for late: from there on.
        XCTAssertEqual(soonest(170), 190)
        // Later still: where the plan itself leaves, not after it.
        XCTAssertEqual(soonest(189), 200)
        // An exit near the end is rendered long before it: more is still ahead.
        XCTAssertEqual(soonest(235.5, exit: 380), 257)
        // Given up when the player's step says so.
        XCTAssertEqual(DJSchedule.renderEnd(exit: 200, now: 125, remaining: 275, answerBy: DJSchedule.window), 192)
        XCTAssertEqual(DJSchedule.renderEnd(exit: 380, now: 235, remaining: 165, answerBy: DJSchedule.window), 275)
    }

    func testAnOutputPreparedFurtherAheadIsArmedEarlier() {
        XCTAssertEqual(DJSchedule.armLead(tapLead: 0.1), 6)
        XCTAssertEqual(DJSchedule.startLead(tapLead: 0.1), 2.5)
        let lead = DJSchedule.armLead(tapLead: 4)
        XCTAssertEqual(lead, 8)
        XCTAssertEqual(DJSchedule.startLead(tapLead: 4), 5)
        XCTAssertEqual(DJSchedule.step(.ready(exit: 200), now: 192.5, remaining: 200, armLead: lead), .arm)
        XCTAssertEqual(DJSchedule.step(.ready(exit: 200), now: 192.5, remaining: 200), .wait)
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
        // Entered on its drop with 110 s to go: 40 s to be ready.
        let answerBy = DJSchedule.answerBy(from: 110)
        XCTAssertEqual(answerBy, 70)
        XCTAssertEqual(DJSchedule.step(.planned(exit: 90), now: 42, remaining: 108, answerBy: answerBy), .render)
        XCTAssertEqual(DJSchedule.step(.rendering(exit: 90), now: 80, remaining: 70, answerBy: answerBy), .giveUp)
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

    func testDiskSpaceFollowsTheSampleRate() {
        XCTAssertEqual(DJSchedule.bytes(incomingDuration: 240, sampleRate: 44_100), 300 * 44_100 * 4)
        XCTAssertEqual(DJSchedule.bytes(incomingDuration: 240, sampleRate: 96_000), 300 * 96_000 * 4)
        // A long slide takes more room.
        XCTAssertEqual(DJSchedule.bytes(incomingDuration: 240, bridge: 95, sampleRate: 44_100), 335 * 44_100 * 4)
        XCTAssertEqual(DJSchedule.bytes(incomingDuration: 240, bridge: 40, sampleRate: 44_100), 300 * 44_100 * 4)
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
