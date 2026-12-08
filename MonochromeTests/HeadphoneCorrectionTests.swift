import XCTest
@testable import MonochromeKit

final class HeadphoneCorrectionTests: XCTestCase {
    private let parametric = """
    Preamp: -6.3 dB
    Filter 1: ON LSC Fc 105 Hz Gain 6.5 dB Q 0.70
    Filter 2: ON PK Fc 125 Hz Gain -2.7 dB Q 0.55
    Filter 3: OFF PK Fc 8445 Hz Gain 3.3 dB Q 1.61
    Filter 6: ON HSC Fc 10000 Hz Gain -3.1 dB Q 0.70
    """

    private let index = """
    # Index
    This is a list of all equalization profiles.

    - [1MORE Aero (ANC Off)](./HypetheSonics/GRAS%20RA0045%20in-ear/1MORE%20Aero%20(ANC%20Off)) by HypetheSonics on GRAS RA0045
    - [Sennheiser HD 600](./Super%20Review/over-ear/Sennheiser%20HD%20600) by Super Review
    - [Sennheiser HD 600](./oratory1990/over-ear/Sennheiser%20HD%20600) by oratory1990
    - [Sennheiser HD 600](./crinacle/GRAS%2043AG-7%20over-ear/Sennheiser%20HD%20600) by crinacle on GRAS 43AG-7
    - [Sennheiser HD 6XX](./oratory1990/over-ear/Sennheiser%20HD%206XX) by oratory1990
    - [Koss Porta Pro Sennheiser HD 600 pads](./x/over-ear/Koss) by x
    """

    func testParsesParametricEQ() throws {
        let profile = try XCTUnwrap(HeadphoneProfile.parse(parametric, name: "HD 600", source: "oratory1990"))
        XCTAssertEqual(profile.preamp, -6.3)
        XCTAssertEqual(profile.filters.count, 3, "the OFF filter is skipped")
        XCTAssertEqual(profile.filters[0], ParametricFilter(kind: .lowShelf, frequency: 105, gain: 6.5, q: 0.7))
        XCTAssertEqual(profile.filters[2].kind, .highShelf)
        XCTAssertNil(HeadphoneProfile.parse("<html>404</html>", name: "x", source: "y"))
    }

    func testShelvesReachTheirGain() {
        let low = Biquad.shelf(low: true, frequency: 105, q: 0.7, gainDB: 6.5, sampleRate: 48_000)
        XCTAssertEqual(low.response(at: 20, sampleRate: 48_000), 6.5, accuracy: 0.3)
        XCTAssertEqual(low.response(at: 5_000, sampleRate: 48_000), 0, accuracy: 0.1)
        XCTAssertEqual(low.response(at: 105, sampleRate: 48_000), 3.25, accuracy: 0.2, "half the gain at the corner")
        let high = Biquad.shelf(low: false, frequency: 10_000, q: 0.7, gainDB: -3.1, sampleRate: 48_000)
        XCTAssertEqual(high.response(at: 20_000, sampleRate: 48_000), -3.1, accuracy: 0.3)
        XCTAssertEqual(high.response(at: 200, sampleRate: 48_000), 0, accuracy: 0.1)
    }

    func testCorrectionChainAppliesPreamp() {
        let chain = EqualizerChain(sampleRate: 48_000, channels: 1)
        chain.configure(filters: [], preampDB: -6, enabled: true)
        var samples: [Float] = [1, 1, 1]
        samples.withUnsafeMutableBufferPointer { chain.process([$0.baseAddress!], frames: 3) }
        XCTAssertEqual(samples[0], 0.501, accuracy: 0.001)
        chain.configure(filters: [], preampDB: -6, enabled: false)
        var untouched: [Float] = [1]
        untouched.withUnsafeMutableBufferPointer { chain.process([$0.baseAddress!], frames: 1) }
        XCTAssertEqual(untouched[0], 1)
    }

    func testParsesIndex() throws {
        let entries = AutoEQIndex.parse(index)
        XCTAssertEqual(entries.count, 6)
        let aero = entries[0]
        XCTAssertEqual(aero.name, "1MORE Aero (ANC Off)")
        XCTAssertEqual(aero.source, "HypetheSonics")
        XCTAssertEqual(aero.rig, "GRAS RA0045")
        XCTAssertEqual(aero.profileURL?.absoluteString,
                       "https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/HypetheSonics/GRAS%20RA0045%20in-ear/1MORE%20Aero%20(ANC%20Off)/1MORE%20Aero%20(ANC%20Off)%20ParametricEQ.txt")
        XCTAssertNil(entries[1].rig)
    }

    func testSearchRanksNameThenSource() {
        let results = AutoEQIndex.search("hd 600", in: AutoEQIndex.parse(index))
        XCTAssertEqual(results.map(\.source), ["oratory1990", "crinacle", "Super Review", "x"])
        XCTAssertTrue(AutoEQIndex.search("  ", in: AutoEQIndex.parse(index)).isEmpty)
    }

    func testOldSavedEffectsStillDecode() throws {
        let saved = #"{"replayGain":"track","replayGainPreamp":3,"mono":false,"crossfeed":"light"}"#
        let effects = try JSONDecoder().decode(AudioEffects.self, from: Data(saved.utf8))
        XCTAssertNil(effects.headphone)
        XCTAssertEqual(effects.crossfeed, .light)
    }
}
