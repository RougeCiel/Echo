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
