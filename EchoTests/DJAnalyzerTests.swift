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
        /// Off-beat bass, 1 as loud as the kick.
        var bass: Float = 0.4
        /// The tempo from the middle on.
        var then: Double?
        var voice: Range<Double>?

        var beat: Double { 60 / bpm }
        func time(_ n: Int) -> Double {
            guard let then, n > beats / 2 else { return first + Double(n) * beat }
            return first + Double(beats / 2) * beat + Double(n - beats / 2) * 60 / then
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

    func testFortyEightKilohertz() throws {
        let track = try check(Song(bpm: 160, first: 0.25, rate: 48_000))
        XCTAssertEqual(track.sampleRate, 48_000)
    }

    func testTempoJumpIsRefused() throws {
        for then in [150.4, 152, 154] { XCTAssertNotNil(try analyse(Song(bpm: 150, then: then)).refusal, "\(then)") }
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
        XCTAssertTrue(track.phrases.isEmpty)
    }

    func testVoiceIsCutBetweenWords() throws {
        var song = Song(bpm: 150)
        song.voice = song.time(36) + 0.03..<song.time(52)
        let url = try song.write()
        defer { try? FileManager.default.removeItem(at: url) }
        let envelopes = try XCTUnwrap(DJEnvelopes.read(url)), finder = DJGridFinder(envelopes)
        let grid = try XCTUnwrap(finder.grid(XCTUnwrap(DJAudioSource(url))))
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
        let found = try await DJAnalyzer.cached(url, in: directory)
        XCTAssertEqual(found, kept)
        // Another size is another file, another version is worked out again.
        try Data(count: 11).write(to: url)
        XCTAssertNotEqual(DJAnalyzer.name(of: url), file.lastPathComponent)
        for i in 0..<(DJAnalyzer.kept + 5) {
            let old = directory.appendingPathComponent("track-\(i).json")
            try Data().write(to: old)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(i))], ofItemAtPath: old.path)
        }
        DJAnalyzer.prune(directory)
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix("track-") }
        XCTAssertEqual(left.count, DJAnalyzer.kept)
        XCTAssertTrue(left.contains(file.lastPathComponent))
        XCTAssertFalse(left.contains("track-0.json"))
    }
}
