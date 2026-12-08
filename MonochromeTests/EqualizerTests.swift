import XCTest
@testable import MonochromeKit

final class EqualizerTests: XCTestCase {
    func testFrequenciesSpanTheAudibleRangeLogarithmically() {
        let f = EqualizerSettings.frequencies(count: 16)
        XCTAssertEqual(f.first, 20)
        XCTAssertEqual(f.last, 20_000)
        XCTAssertEqual(f[8], 796, accuracy: 1)
        XCTAssertEqual(EqualizerSettings.q(bandCount: 16), 2.5, accuracy: 1e-9)
        XCTAssertEqual(EqualizerSettings.q(bandCount: 4), 5, accuracy: 1e-9)
    }

    func testPresetsAreResampledToTheBandCount() {
        var s = EqualizerSettings(bandCount: 10)
        s.apply(EqualizerPreset.named("bass_boost")!)
        XCTAssertEqual(s.gains.count, 10)
        XCTAssertEqual(s.gains.first, 6)
        XCTAssertEqual(s.gains.last, 0)
        XCTAssertEqual(s.preset, "bass_boost")
        s.setGain(30, band: 3)
        XCTAssertEqual(s.gains[3], 12)
        XCTAssertNil(s.preset)
        s.setBandCount(40)
        XCTAssertEqual(s.bandCount, 32)
        XCTAssertEqual(s.gains.first, 6)
    }

    func testPeakingFilterHasItsGainAtTheCentreAndNoneFarAway() {
        let f = Biquad.peaking(frequency: 1000, q: 2.5, gainDB: 6, sampleRate: 44_100)
        XCTAssertEqual(f.response(at: 1000, sampleRate: 44_100), 6, accuracy: 0.01)
        XCTAssertEqual(f.response(at: 50, sampleRate: 44_100), 0, accuracy: 0.1)
        XCTAssertEqual(Biquad.peaking(frequency: 1000, q: 2.5, gainDB: 0, sampleRate: 44_100), .identity)
        // Above Nyquist: left out rather than unstable.
        XCTAssertEqual(Biquad.peaking(frequency: 30_000, q: 2.5, gainDB: 6, sampleRate: 44_100), .identity)
    }

    func testChainBoostsASineAtABandAndLeavesNeutralAudioUntouched() {
        let rate = 44_100.0
        func rms(after settings: EqualizerSettings, frequency: Double) -> Double {
            let chain = EqualizerChain(sampleRate: rate, channels: 2)
            chain.configure(settings)
            let n = 44_100
            var left = (0..<n).map { Float(0.25 * sin(2 * Double.pi * frequency * Double($0) / rate)) }
            var right = left
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    // In blocks, as the tap receives them.
                    var offset = 0
                    while offset < n {
                        let frames = min(1024, n - offset)
                        chain.process([l.baseAddress! + offset, r.baseAddress! + offset], frames: frames)
                        offset += frames
                    }
                }
            }
            let tail = left[(n / 2)...] // past the filter's settling
            return sqrt(tail.reduce(0) { $0 + Double($1 * $1) } / Double(tail.count))
        }
        let reference = 0.25 / sqrt(2)
        var neutral = EqualizerSettings(enabled: true, bandCount: 16)
        XCTAssertEqual(rms(after: neutral, frequency: 796), reference, accuracy: 1e-4)

        var boosted = neutral
        boosted.setGain(6, band: 8) // 796 Hz
        let gain = 20 * log10(rms(after: boosted, frequency: 796) / reference)
        XCTAssertEqual(gain, 6, accuracy: 0.3)

        neutral.preamp = -6
        let attenuated = 20 * log10(rms(after: neutral, frequency: 440) / reference)
        XCTAssertEqual(attenuated, -6, accuracy: 0.05)

        var off = boosted
        off.enabled = false
        XCTAssertEqual(rms(after: off, frequency: 796), reference, accuracy: 1e-4)
    }
}
