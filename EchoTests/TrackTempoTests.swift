import AVFoundation
import XCTest
@testable import EchoKit

final class TrackTempoTests: XCTestCase {
    private func sound(_ bpm: Double?, pulse: Double) -> TrackSound {
        TrackSound(bpm: bpm, pulse: pulse, loudnessDB: -12, bassDB: -14, onsetRate: 3)
    }

    func testDeezerZeroIsUnknown() {
        XCTAssertNil(TrackTempo(deezerBPM: 0).deezerBPM)
        XCTAssertNil(TrackTempo(deezerBPM: 0).bpm)
        var cache = TempoCache()
        cache.record(deezerBPM: 0, gain: -4.6, for: "1", at: Date(timeIntervalSince1970: 0))
        XCTAssertNil(cache["1"]?.deezerBPM)
        XCTAssertEqual(cache["1"]?.deezerGain, -4.6)
        XCTAssertFalse(cache.needsDeezer("1"), "asked once, never again")
    }

    func testOnlyDeezerIdsAreAsked() {
        let cache = TempoCache()
        XCTAssertTrue(cache.needsDeezer("3648679232"))
        XCTAssertFalse(cache.needsDeezer("yt:abc"))
        XCTAssertFalse(cache.needsDeezer(""))
        XCTAssertFalse(cache.needsDeezer("١٢٣"), "digits of another script are no Deezer id")
    }

    func testReconcilingTheTwoTempos() throws {
        // Deezer alone.
        var t = TrackTempo(deezerBPM: 124)
        XCTAssertEqual(t.bpm?.value, 124)
        XCTAssertEqual(t.bpm?.trust, 0.6)
        // They agree, at double time: the analysis, trusted.
        t.sound = sound(62.5, pulse: 0.5)
        XCTAssertEqual(t.bpm?.value, 62.5)
        XCTAssertEqual(t.bpm?.trust, 0.9)
        // They disagree: a clear pulse wins, else Deezer, both little trusted.
        t.sound = sound(100, pulse: 0.5)
        XCTAssertEqual(t.bpm?.value, 100)
        XCTAssertEqual(t.bpm?.trust, 0.4)
        t.sound = sound(100, pulse: 0.35)
        XCTAssertEqual(t.bpm?.value, 124)
        XCTAssertEqual(t.bpm?.trust, 0.4)
        // The analysis alone: trusted as its pulse, nothing below AutoMix's floor.
        let alone = TrackTempo(sound: sound(128, pulse: 0.5))
        XCTAssertEqual(try XCTUnwrap(alone.bpm?.trust), 0.9, accuracy: 1e-9)
        XCTAssertNil(TrackTempo(sound: sound(128, pulse: 0.2)).bpm)
        XCTAssertEqual(TrackTempo(deezerBPM: 124, sound: sound(128, pulse: 0.2)).bpm?.value, 124)
    }

    func testPaceCountsHalfTimeAsWhole() {
        XCTAssertEqual(TrackTempo(sound: sound(77.5, pulse: 0.6)).pace, 155)
        XCTAssertEqual(TrackTempo(sound: sound(128, pulse: 0.6)).pace, 128)
        XCTAssertNil(TrackTempo(deezerBPM: 124, sound: sound(100, pulse: 0.5)).pace, "the two disagree")
        XCTAssertNil(TrackTempo().pace)
    }

    /// Kicks heard as three every two beats: 103 is 155.
    func testTwoThirdsOfTheTempoIsPutRight() throws {
        let sr = AudioAnalyzer.sampleRate
        func a(_ beats: [Double], read bpm: Double) -> AudioAnalysis {
            var x = [Float](repeating: 0, count: Int(30 * sr))
            for b in beats {
                let i = Int(b * sr)
                for k in 0..<1500 where i + k < x.count {
                    x[i + k] += Float(0.8 * exp(-Double(k) / 400) * sin(2 * .pi * 60 * Double(k) / sr))
                }
            }
            var a = AudioAnalyzer.analyze(x)
            a.bpm = bpm
            return a
        }
        let period = 60.0 / 155
        let danced = AudioAnalyzer.dancedTempo(a((0..<75).map { Double($0) * period }, read: 103.3))
        XCTAssertEqual(try XCTUnwrap(danced), 155, accuracy: 0.7)
        // Really at 104: kept.
        let slow = AudioAnalyzer.dancedTempo(a((0..<50).map { Double($0) * 60 / 104 }, read: 104))
        XCTAssertEqual(try XCTUnwrap(slow), 104, accuracy: 0.7)
    }

    func testExcerptsAreMeasuredOnce() {
        var cache = TempoCache()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(cache.needsExcerpt("1"))
        XCTAssertFalse(cache.needsExcerpt("yt:x"))
        cache.record(deezerBPM: 0, gain: -6, for: "1", at: now)
        XCTAssertTrue(cache.needsExcerpt("1"), "Deezer does not know it")
        cache.record(excerpt: sound(155, pulse: 0.6), for: "1", at: now)
        XCTAssertEqual(cache["1"]?.pace, 155)
        XCTAssertFalse(cache.needsExcerpt("1"))
        cache.record(excerpt: nil, for: "2", at: now)
        XCTAssertFalse(cache.needsExcerpt("2"), "it has none")
        cache.record(sound(128, pulse: 0.6), for: "3")
        cache.record(excerpt: sound(100, pulse: 0.6), for: "3", at: now)
        XCTAssertEqual(cache["3"]?.sound?.bpm, 128, "the file itself is a better source")
        cache.record(deezerBPM: 126, gain: nil, for: "4", at: now)
        XCTAssertFalse(cache.needsExcerpt("4"))
    }

    func testCacheRoundTripAndDamagedFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("track-tempo.json")
        var cache = TempoCache()
        cache.record(deezerBPM: 128, gain: -7.5, for: "42", at: Date(timeIntervalSince1970: 1_800_000_000))
        cache.record(sound(126, pulse: 0.6), for: "42")
        cache.record(sound(nil, pulse: 0), for: "yt:x")
        try cache.save(to: url)
        XCTAssertEqual(TempoCache.load(from: url), cache)

        try Data("{ not json".utf8).write(to: url)
        XCTAssertEqual(TempoCache.load(from: url), TempoCache())
        XCTAssertEqual(TempoCache.load(from: dir.appendingPathComponent("none.json")), TempoCache())
    }

    private func key(_ trust: Double, seconds: Double, tonic: Int = 9) -> TrackKey {
        TrackKey(key: DJKey(tonic: tonic, minor: true), trust: trust, seconds: seconds)
    }

    /// Files saved before keys were looked for lose nothing, and their tracks are heard for one.
    func testCacheSavedWithoutKeysLoadsWhole() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"version":1,"tracks":{"1":{"deezerGain":-6.6,"deezerCheckedAt":1798119096.5,"excerptCheckedAt":1798119097,"sound":{"bpm":152,"pulse":0.66,"loudnessDB":-5.6,"bassDB":-3.2,"onsetRate":4.9}},"2":{"excerptCheckedAt":1798119097},"3":{"deezerBPM":128}}}"#.utf8).write(to: url)
        let cache = TempoCache.load(from: url)
        XCTAssertEqual(cache.tracks.count, 3)
        XCTAssertEqual(cache["1"]?.pace, 152)
        XCTAssertEqual(cache["1"]?.deezerGain, -6.6)
        XCTAssertNil(cache["1"]?.key)
        XCTAssertTrue(cache.needsKey("1"), "its tempo is known, not its key")
        XCTAssertFalse(cache.needsExcerpt("1"))
        XCTAssertFalse(cache.needsKey("2"), "it has no excerpt")
        XCTAssertTrue(cache.needsKey("3"))
        XCTAssertFalse(cache.needsKey("yt:x"))
    }

    func testKeyHeardOnMoreOfTheTrackWins() throws {
        var cache = TempoCache()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        cache.record(excerpt: sound(150, pulse: 0.6), key: key(0.1, seconds: 30), for: "1", at: now)
        XCTAssertNil(cache["1"]?.knownKey, "doubtful: unknown")
        XCTAssertFalse(cache.needsKey("1"), "but not asked again")
        cache.record(key(0.7, seconds: 150, tonic: 2), for: "1")
        cache.record(key(0.9, seconds: 30), for: "1")
        XCTAssertEqual(cache["1"]?.knownKey?.key, DJKey(tonic: 2, minor: true))
        XCTAssertEqual(cache["1"]?.sound?.bpm, 150)
        // A Deezer track heard from its file, then found to have no excerpt.
        cache.record(sound(150, pulse: 0.6), for: "2")
        cache.record(excerpt: nil, for: "2", at: now)
        XCTAssertFalse(cache.needsKey("2"))

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try cache.save(to: url)
        XCTAssertEqual(TempoCache.load(from: url), cache)
    }

    func testKeysAreLearnedAFewADay() {
        var cache = TempoCache()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ids = (1...30).map(String.init)
        cache.record(sound(150, pulse: 0.6), for: "1")
        XCTAssertEqual(cache.keysToLearn(ids + ids, limit: 4, daily: 10, now: now), ["2", "3", "4", "5"], "those without a tempo first")
        for id in 2...9 { cache.record(excerpt: sound(150, pulse: 0.6), key: key(0.5, seconds: 30), for: "\(id)", at: now) }
        XCTAssertEqual(cache.keysToLearn(ids, limit: 4, daily: 10, now: now.addingTimeInterval(3600)), ["10", "11"])
        XCTAssertEqual(cache.keysToLearn(ids, limit: 4, daily: 8, now: now.addingTimeInterval(3600)), [])
        XCTAssertEqual(cache.keysToLearn(ids, limit: 4, daily: 8, now: now.addingTimeInterval(90000)).count, 4)
    }

    func testMeasureFindsTheKey() throws {
        let sr = AudioAnalyzer.sampleRate
        func chords(_ chords: [[Int]]) -> [Float] {
            (0..<Int(30 * sr)).map { i in
                let t = Double(i) / sr
                return Float(chords[Int(t / 2) % chords.count].reduce(0) { $0 + 0.1 * sin(2 * .pi * 440 * pow(2, Double($1 - 69) / 12) * t) })
            }
        }
        // A minor, D minor, E minor, A minor.
        let clear = try XCTUnwrap(TrackKey(notes: TrackKey.notes(chords([[57, 60, 64], [62, 65, 69], [64, 67, 71], [57, 60, 64]])), seconds: 30))
        XCTAssertEqual(TrackKey.steps(clear.key, DJKey(tonic: 9, minor: true)), 0)
        XCTAssertGreaterThan(clear.trust, 0.4)
        // All twelve notes alike: no key.
        let vague = TrackKey(notes: TrackKey.notes(chords([Array(57...68)])), seconds: 30)
        XCTAssertLessThan(vague?.trust ?? 0, TrackKey.minTrust)
        XCTAssertNil(TrackKey(notes: TrackKey.notes([Float](repeating: 0, count: Int(30 * sr))), seconds: 30), "silence")
        XCTAssertNil(TrackKey(notes: TrackKey.notes([0.1]), seconds: 0))

        // From a file, as AutoMix and the excerpts read it.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let samples = chords([[60, 64, 67], [65, 69, 72], [67, 71, 74]])
        do {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
            buffer.frameLength = AVAudioFrameCount(samples.count)
            for (i, x) in samples.enumerated() { buffer.floatChannelData![0][i] = x }
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        }
        let read = try XCTUnwrap(AudioAnalyzer.analyze(file: url, from: 0, seconds: 30)).analysis
        let key = try XCTUnwrap(TrackKey([read, read]))
        XCTAssertEqual(TrackKey.steps(key.key, DJKey(tonic: 0, minor: false)), 0)
        XCTAssertEqual(key.seconds, 60, accuracy: 1)
    }

    func testMeasureFindsTempoAndEnergy() throws {
        let sr = AudioAnalyzer.sampleRate
        let beat = try XCTUnwrap(TrackSound.measure(AudioAnalyzer.analyze(loop(bpm: 128, seconds: 30))))
        XCTAssertEqual(try XCTUnwrap(beat.bpm), 128, accuracy: 1.5)
        XCTAssertGreaterThan(beat.pulse, TrackTempo.minPulse)
        // A soft hum, slowly swelling.
        let hum = (0..<Int(30 * sr)).map { i -> Float in
            let x = Double(i) / sr
            return Float(0.05 * sin(2 * .pi * 220 * x) * (0.6 + 0.4 * sin(2 * .pi * 0.5 * x)))
        }
        let soft = try XCTUnwrap(TrackSound.measure(AudioAnalyzer.analyze(hum)))
        XCTAssertGreaterThan(beat.energy, soft.energy + 0.3)
        // The same beat played quietly is calmer.
        let quiet = try XCTUnwrap(TrackSound.measure(AudioAnalyzer.analyze(loop(bpm: 128, seconds: 30, gain: 0.2))))
        XCTAssertLessThan(quiet.energy, beat.energy)
        // Too short to say anything.
        XCTAssertNil(TrackSound.measure(AudioAnalyzer.analyze(loop(bpm: 128, seconds: 5))))
    }
}
