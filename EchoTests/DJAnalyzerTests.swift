import AVFoundation
import XCTest
@testable import EchoKit

/// The analysis of AutoMix DJ on made-up techno whose every kick is known.
final class DJAnalyzerTests: XCTestCase {
    /// Kick, rumble, off-beat bass, hats and pads, with breaks where asked.
    private struct Song {
        var bpm = 150.0
        var first = 0.2
        var beats = 288
        var rate = 44_100.0
        /// Beats without kick nor bass.
        var breaks = [32..<64, 160..<192]
        /// Beats whose kick has hardly any lows.
        var thin = 0..<0
        /// Off-beat bass, 1 as loud as the kick.
        var bass: Float = 0.4
        /// The tempo from the middle on, or from the beat `turn`.
        var then: Double?
        var turn: Int?
        /// How far its tempo comes and goes, in seconds, over 96 beats: a band, a vinyl.
        var sway = 0.0
        var voice: Range<Double>?

        var beat: Double { 60 / bpm }
        func time(_ n: Int) -> Double {
            let turn = turn ?? beats / 2
            guard let then, n > turn else { return first + Double(n) * beat + sway * sin(2 * .pi * Double(n) / 96) }
            return first + Double(turn) * beat + Double(n - turn) * 60 / then
        }

        func samples() -> [Float] {
            var seed: UInt64 = 1
            func sound(_ seconds: Double, _ f: (Double) -> Double) -> [Float] { (0..<Int(seconds * rate)).map { Float(f(Double($0) / rate)) } }
            // Always the same noise: a test that fails must fail again.
            func noise() -> Double {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Double(seed >> 40) / Double(1 << 23) - 1
            }
            var phase = 0.0
            let kick = sound(0.28) { t in
                phase += 2 * .pi * (48 + 260 * exp(-t / 0.018)) / rate
                return 0.8 * tanh(2.5 * sin(phase) * exp(-t / 0.11)) + (t < 0.004 ? 0.5 * noise() : 0)
            }
            let low = sound(beat / 2 * 0.9) { t in tanh(1.5 * sin(2 * .pi * 55 * t)) * min(1, t / 0.004) * exp(-t / 0.2) }
            let hat = sound(0.06) { t in 0.25 * noise() * exp(-t / 0.015) }
            let pad = sound(beat * 4) { t in
                [220.0, 261.63, 329.63, 440, 523.25].reduce(0) { $0 + 0.03 * sin(2 * .pi * $1 * t) } * min(1, min(t, beat * 4 - t) / 0.05)
            }
            var out = [Float](repeating: 0, count: Int((time(beats) + 0.5) * rate))
            func add(_ x: [Float], at t: Double, _ gain: Float) {
                let start = Int((t * rate).rounded()), n = min(x.count, out.count - start)
                guard n > 0 else { return }
                out.withUnsafeMutableBufferPointer { o in x.withUnsafeBufferPointer { p in for i in 0..<n { o[start + i] += gain * p[i] } } }
            }
            for n in 0..<beats {
                let t = time(n), step = time(n + 1) - t
                if n % 4 == 0 { add(pad, at: t, 1) }
                add(hat, at: t + step / 2, 1)
                guard !breaks.contains(where: { $0.contains(n) }) else { continue }
                if thin.contains(n) {
                    add(kick, at: t, 0.4)
                    continue
                }
                add(kick, at: t, 1)
                add(low, at: t + step / 2, bass * 0.8)
                // Rumble on the sixteenths in between.
                add(low, at: t + step / 4, 0.12)
            }
            if let voice {
                // Words of 0.3 s with a tenth of silence, two a second or so.
                let word = sound(0.3) { t in (0.2 * sin(2 * .pi * 700 * t) + 0.2 * sin(2 * .pi * 1100 * t)) * min(1, min(t, 0.3 - t) / 0.01) }
                for t in stride(from: voice.lowerBound, to: voice.upperBound - 0.3, by: beat) { add(word, at: t, 1) }
            }
            return out
        }

        func write() throws -> URL {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("dj-\(UUID().uuidString).caf")
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            let x = samples(), buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(x.count))!
            buffer.frameLength = AVAudioFrameCount(x.count)
            x.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
            return url
        }
    }

    private func analyse(_ song: Song) throws -> DJTrack {
        let url = try song.write()
        defer { try? FileManager.default.removeItem(at: url) }
        return try DJAnalyzer.analyse(url, voice: false)
    }

    private func check(_ song: Song, file: StaticString = #filePath, line: UInt = #line) throws -> DJTrack {
        let track = try analyse(song), name = "\(song.bpm) at \(song.rate)"
        XCTAssertNil(track.refusal, name, file: file, line: line)
        XCTAssertEqual(track.bpm, song.bpm, accuracy: 0.0001, name, file: file, line: line)
        // On the kick, not on the off-beat, from one end to the other.
        for n in [0, song.beats - 1] {
            XCTAssertEqual(track.time(ofBeat: Double(n)), song.time(n), accuracy: 0.001, "\(name), beat \(n)", file: file, line: line)
        }
        XCTAssertEqual(track.drops.map { Int(track.beat(at: $0.time).rounded()) }, song.breaks.map(\.upperBound), name, file: file, line: line)
        for (drop, pause) in zip(track.drops, song.breaks) {
            XCTAssertEqual(drop.time, song.time(pause.upperBound), accuracy: 0.001, name, file: file, line: line)
            XCTAssertEqual(drop.breakBeats, pause.count, name, file: file, line: line)
        }
        return track
    }

    func testGridAndDropsAcrossTempos() throws {
        for (bpm, first) in [(128.0, 0.31), (143.5, 0.2), (155, 0.013), (174, 0.25)] { _ = try check(Song(bpm: bpm, first: first)) }
    }

    func testBassLouderThanTheKickStaysOffTheBeat() throws {
        _ = try check(Song(bpm: 150, first: 0.31, bass: 1.3))
    }

    /// A drop in step with the half phrases around it is not moved to match an odd fill.
    func testDropStaysOnItsHalfPhrase() throws {
        let song = Song(beats: 552, breaks: [184..<211, 275..<352, 536..<552])
        let track = try analyse(song)
        let last = try XCTUnwrap(track.drops.last)
        XCTAssertEqual(track.beat(at: last.time) - track.beat(at: song.time(352)), 0, accuracy: 0.05)
    }

    /// One bar of break tells the phrase as well as a long one: a drop they agree with is not moved to match one odd stop.
    func testShortBreaksTellThePhrase() throws {
        // Four beats out every 32 from the drop on; the kick stopped once three beats off that count.
        let fills = [252..<256, 284..<288, 316..<320, 348..<352]
        let song = Song(beats: 400, breaks: [99..<115, 184..<224] + fills), track = try analyse(song)
        XCTAssertTrue(track.drops.contains { abs($0.time - song.time(224)) < 0.002 }, "\(track.drops.map { track.beat(at: $0.time) })")
        // A pickup one beat long before the phrase they mark.
        let early = Song(beats: 400, breaks: [184..<223] + fills), moved = try analyse(early)
        XCTAssertTrue(moved.drops.contains { abs($0.time - early.time(224)) < 0.002 }, "\(moved.drops.map { moved.beat(at: $0.time) })")
        XCTAssertFalse(moved.drops.contains { abs($0.time - early.time(223)) < 0.002 })
    }

    /// Kicks without their lows open some drops: it is where the full sound comes that counts.
    func testDropIsWhereTheFullSoundStarts() throws {
        let song = Song(beats: 320, breaks: [32..<64, 160..<192], thin: 192..<196), track = try analyse(song)
        XCTAssertTrue(track.drops.contains { abs($0.time - song.time(196)) < 0.002 }, "\(track.drops.map { track.beat(at: $0.time) })")
        XCTAssertFalse(track.drops.contains { abs($0.time - song.time(192)) < 0.002 })
    }

    func testFortyEightKilohertz() throws {
        let track = try check(Song(bpm: 160, first: 0.25, rate: 48_000))
        XCTAssertEqual(track.sampleRate, 48_000)
    }

    func testTempoJumpIsRefused() throws {
        for then in [150.4, 152, 154] { XCTAssertNotNil(try analyse(Song(bpm: 150, then: then)).refusal, "\(then)") }
    }

    /// A tempo that comes and goes is followed beat by beat, and straight enough over a transition.
    func testSwayingTempoIsFollowed() throws {
        for sway in [0.006, 0.012] {
            let song = Song(bpm: 150, first: 0.25, sway: sway), track = try analyse(song)
            XCTAssertNil(track.refusal, "\(sway)")
            XCTAssertFalse(track.anchors.isEmpty)
            let kicks = (8..<(song.beats - 8)).filter { n in !song.breaks.contains { $0.contains(n) } }
            for n in kicks {
                XCTAssertEqual(track.time(ofBeat: Double(n)), song.time(n), accuracy: 0.0025, "\(sway), beat \(n)")
                XCTAssertEqual(track.beat(at: track.time(ofBeat: Double(n))), Double(n), accuracy: 0.0001)
            }
            // One tempo for a part of it, its own beats still counted the same.
            let part = track.straight(from: song.time(100), to: song.time(132))
            XCTAssertTrue(part.track.anchors.isEmpty)
            for n in stride(from: 100, through: 132, by: 4) {
                XCTAssertEqual(part.track.time(ofBeat: Double(n)), track.time(ofBeat: Double(n)), accuracy: part.apart + 1e-9)
            }
            XCTAssertLessThan(part.apart, sway / 2)
        }
        let clock = DJTrack(sampleRate: 44_100, duration: 10, musicStart: 0, musicEnd: 10, bpm: 150, firstBeat: 0.1)
        XCTAssertEqual(clock.straight(from: 2, to: 8).track, clock)
    }

    /// The last quarter at another tempo: the rest serves, and no cue lands after the change.
    func testAnotherTempoAtTheEndHasNoCue() throws {
        var song = Song(bpm: 160, beats: 416)
        song.then = 200
        song.turn = 320
        let track = try analyse(song), change = song.time(320)
        guard track.refusal == nil else { return }
        XCTAssertEqual(track.bpm, 160)
        XCTAssertTrue(track.drops.allSatisfy { $0.time < change }, "\(track.drops)")
        XCTAssertTrue(track.hooks.allSatisfy { $0.start < change })
        let after = track.kick.indices.filter { track.time(ofBeat: Double($0)) > change + 1 }
        for n in after where n + 16 <= track.kick.count { XCTAssertLessThan(track.kick[n..<(n + 16)].count { $0 }, 13, "beat \(n)") }
    }

    func testBeatsHooksAndKey() throws {
        let song = Song(bpm: 150), track = try check(song)
        XCTAssertEqual(track.duration, song.time(song.beats) + 0.5, accuracy: 0.001)
        XCTAssertEqual(Set([track.kick.count, track.bands.count, track.level.count, track.vocal.count]), [track.kick.count])
        for n in 0..<song.beats { XCTAssertEqual(track.kick[n], !song.breaks.contains { $0.contains(n) }, "beat \(n)") }
        XCTAssertEqual(track.bands[0].count, 5)
        XCTAssertGreaterThan(track.bands[80][0], track.bands[40][0] + 20)
        XCTAssertFalse(track.hooks.isEmpty)
        for hook in track.hooks {
            let beat = track.beat(at: hook.start)
            XCTAssertEqual(beat, beat.rounded(), accuracy: 0.01)
            XCTAssertTrue(track.kick[Int(beat.rounded())..<Int(beat.rounded() + hook.beats)].allSatisfy { $0 })
        }
        // A, C, E: A minor.
        XCTAssertEqual(track.key, DJKey(tonic: 9, minor: true))
        XCTAssertEqual(track.notes.count, 12 * track.kick.count)
        XCTAssertEqual(track.rhythm.count, 4 * track.kick.count)
        // Its kicks strike on the beat: 125 is 0 ms, by fifths of one.
        XCTAssertEqual(track.attacks.count, 4 * track.kick.count)
        let thumps = track.kick.indices.filter { track.kick[$0] }.map { Int(track.attacks[4 * $0]) }.filter { $0 < 255 }.sorted()
        XCTAssertGreaterThan(thumps.count, track.kick.count { $0 } / 2)
        XCTAssertLessThan(thumps[thumps.count * 9 / 10] - thumps[thumps.count / 10], 10)
        XCTAssertEqual(thumps[thumps.count / 2], 125, accuracy: 50)
        XCTAssertTrue(track.kick.indices.filter { !track.kick[$0] }.allSatisfy { track.attacks[4 * $0] == 255 })
        let notes = (0..<12).map { k in (64..<song.beats - 8).reduce(0) { $0 + Int(track.notes[12 * $1 + k]) } }
        XCTAssertEqual(Set(notes.indices.sorted { notes[$0] > notes[$1] }.prefix(3)), [9, 0, 4], "\(notes)")
        XCTAssertTrue(track.phrases.isEmpty)
    }

    func testVoiceIsCutBetweenWords() throws {
        var song = Song(bpm: 150)
        song.voice = song.time(36) + 0.03..<song.time(52)
        let url = try song.write()
        defer { try? FileManager.default.removeItem(at: url) }
        let envelopes = try XCTUnwrap(DJEnvelopes.read(url)), finder = DJGridFinder(envelopes)
        let grid = try XCTUnwrap(finder.grid())
        let windows = stride(from: 0.0, to: envelopes.duration, by: 0.5).map {
            DJVocals.Window(start: $0, duration: 0.975, score: song.voice!.contains($0 + 0.5) ? 0.9 : 0)
        }
        var cues = DJCues(finder, grid)
        cues.hear(windows)
        let phrases = cues.phrases()
        XCTAssertFalse(phrases.isEmpty)
        for phrase in phrases {
            // A word every beat, 0.03 s after it, 0.3 s long: cut in the silences.
            for edge in [phrase.start, phrase.start + phrase.beats * song.beat] {
                let after = (edge - song.voice!.lowerBound).truncatingRemainder(dividingBy: song.beat)
                XCTAssertTrue(after > 0.28 || after < 0.02, "\(edge): \(after) s into a word")
            }
            XCTAssertEqual(phrase.beats, phrase.beats.rounded())
        }
    }

    func testNoBeatAndNoFile() async throws {
        var song = Song(bpm: 150, beats: 200)
        song.breaks = [0..<200]
        // Hats and pads only: thrown or refused, never accepted.
        for bpm in [128.0, 150, 165] {
            song.bpm = bpm
            do {
                let track = try analyse(song)
                XCTAssertNotNil(track.refusal, "\(bpm)")
            } catch { XCTAssertTrue(error is DJRefusal, "\(error)") }
        }
        do {
            _ = try await DJAnalyzer.analyse(URL(fileURLWithPath: "/nowhere.m4a"))
            XCTFail("read nothing")
        } catch { XCTAssertTrue(error is DJRefusal) }
    }

    func testCancelledAnalysisStops() async throws {
        let url = try Song(beats: 120).write()
        defer { try? FileManager.default.removeItem(at: url) }
        let task = Task { try await DJAnalyzer.analyse(url) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("went on")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    /// Heard without the voice detector, a track is heard again once it runs, not before.
    func testVoicelessAnalysisIsDoneAgain() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dj-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("song.caf")
        try Data(count: 10).write(to: url)
        var done = 0
        func ask(hears: Bool) async throws -> DJTrack {
            try await DJAnalyzer.cached(url, in: DJAnalyses(directory: directory), limit: 0, hears: { hears }) { _ in
                done += 1
                return DJTrack(sampleRate: 44_100, duration: 10, musicStart: 0, musicEnd: 10, bpm: 150, firstBeat: 0.1, voiceless: !hears)
            }
        }
        for (hears, voiceless, times) in [(false, true, 1), (false, true, 1), (true, false, 2), (true, false, 2), (false, false, 2)] {
            let track = try await ask(hears: hears)
            XCTAssertEqual(track.voiceless, voiceless)
            XCTAssertEqual(done, times)
        }
    }

    func testCacheKeepsTheLastOnes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dj-cache-\(UUID().uuidString)")
        let url = directory.appendingPathComponent("song.caf")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(count: 10).write(to: url)
        // Found by its name, without reading the audio (there is none).
        let kept = DJTrack(sampleRate: 44_100, duration: 10, musicStart: 0, musicEnd: 10, bpm: 150, firstBeat: 0.1)
        let file = directory.appendingPathComponent(DJAnalyzer.name(of: url))
        try JSONEncoder().encode(kept).write(to: file)
        let analyses = DJAnalyses(directory: directory)
        let found = try await DJAnalyzer.cached(url, in: analyses, limit: 100)
        XCTAssertEqual(found, kept)
        // One written before the notes, the rhythm and the attacks: worked out again, not refused.
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(kept)) as? [String: Any])
        for field in ["notes", "rhythm", "attacks"] { XCTAssertNotNil(old.removeValue(forKey: field)) }
        old["version"] = 3
        try JSONSerialization.data(withJSONObject: old).write(to: file)
        let again = try await DJAnalyzer.cached(url, in: analyses, limit: 100, hears: { true }) { _ in kept }
        XCTAssertEqual(again, kept)
        XCTAssertEqual(try JSONDecoder().decode(DJTrack.self, from: Data(contentsOf: file)).version, DJTrack.version)
        // Another size is another file, another version is worked out again.
        try Data(count: 11).write(to: url)
        XCTAssertNotEqual(DJAnalyzer.name(of: url), file.lastPathComponent)
        for i in 0..<105 {
            let old = directory.appendingPathComponent("track-\(i).json")
            try Data().write(to: old)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(i))], ofItemAtPath: old.path)
        }
        analyses.prune(to: 0)
        XCTAssertEqual(analyses.usage().count, 106, "all of them")
        analyses.prune(to: 100)
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix("track-") }
        XCTAssertEqual(left.count, 100)
        XCTAssertTrue(left.contains(file.lastPathComponent))
        XCTAssertFalse(left.contains("track-0.json"))
    }
}
