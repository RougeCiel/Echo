import XCTest
@testable import MonochromeKit

final class AudioEffectsTests: XCTestCase {
    private func flac(_ comments: [String]) -> Data {
        func le32(_ n: Int) -> [UInt8] { [UInt8(n & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 24 & 0xFF)] }
        var body = le32(4) + Array("test".utf8) + le32(comments.count)
        for c in comments { body += le32(c.utf8.count) + Array(c.utf8) }
        let streamInfo: [UInt8] = [0x00, 0, 0, 34] + Array(repeating: 0, count: 34)
        let comment: [UInt8] = [0x84, UInt8(body.count >> 16), UInt8(body.count >> 8 & 0xFF), UInt8(body.count & 0xFF)] + body
        return Data(Array("fLaC".utf8) + streamInfo + comment)
    }

    func testReadsFLACVorbisComments() throws {
        let tags = try XCTUnwrap(ReplayGainTags.read(flac(["TITLE=One More Time", "REPLAYGAIN_TRACK_GAIN=-7.20 dB",
                                                           "REPLAYGAIN_TRACK_PEAK=0.988", "replaygain_album_gain=-8.1 dB"])))
        XCTAssertEqual(tags.trackGain, -7.2)
        XCTAssertEqual(tags.trackPeak, 0.988)
        XCTAssertEqual(tags.albumGain, -8.1)
        XCTAssertNil(ReplayGainTags.read(flac(["TITLE=x"])))
    }

    func testReadsID3TXXXFrames() throws {
        func frame(_ desc: String, _ value: String) -> [UInt8] {
            let body: [UInt8] = [3] + Array(desc.utf8) + [0] + Array(value.utf8)
            let n = body.count
            return Array("TXXX".utf8) + [UInt8(n >> 21 & 0x7F), UInt8(n >> 14 & 0x7F), UInt8(n >> 7 & 0x7F), UInt8(n & 0x7F), 0, 0] + body
        }
        let frames = frame("REPLAYGAIN_TRACK_GAIN", "+2.50 dB") + frame("REPLAYGAIN_TRACK_PEAK", "1.000000") + Array(repeating: 0, count: 16)
        let n = frames.count
        let header: [UInt8] = Array("ID3".utf8) + [4, 0, 0, UInt8(n >> 21 & 0x7F), UInt8(n >> 14 & 0x7F), UInt8(n >> 7 & 0x7F), UInt8(n & 0x7F)]
        let tags = try XCTUnwrap(ReplayGainTags.read(Data(header + frames + [0xFF, 0xFB])))
        XCTAssertEqual(tags.trackGain, 2.5)
        XCTAssertEqual(tags.trackPeak, 1)
    }

    func testGainHonoursModeAndPeak() {
        let tags = ReplayGainTags(trackGain: -6, trackPeak: 0.5, albumGain: -3, albumPeak: 0.9)
        XCTAssertEqual(AudioEffects().gain(for: tags), 1)
        XCTAssertEqual(AudioEffects(replayGain: .track).gain(for: tags), Float(pow(10, -6.0 / 20)), accuracy: 1e-6)
        XCTAssertEqual(AudioEffects(replayGain: .album).gain(for: tags), Float(pow(10, -3.0 / 20)), accuracy: 1e-6)
        // +12 dB would clip a 0.5 peak: limited to 2×.
        XCTAssertEqual(AudioEffects(replayGain: .track, replayGainPreamp: 18).gain(for: tags), 2, accuracy: 1e-6)
        XCTAssertEqual(AudioEffects(replayGain: .track).gain(for: nil), 1)
    }

    func testMonoAndCrossfeed() {
        var l: [Float] = [1, 1, 1, 1], r: [Float] = [0, 0, 0, 0]
        let mono = EffectsChain(sampleRate: 44_100)
        mono.configure(AudioEffects(mono: true))
        l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
            mono.process([lp.baseAddress!, rp.baseAddress!], frames: 4, gain: 1)
        } }
        XCTAssertEqual(l, [0.5, 0.5, 0.5, 0.5])
        XCTAssertEqual(r, l)

        // Crossfeed: some of the left channel reaches the right, nothing exceeds the input.
        var cl = [Float](repeating: 1, count: 2_000), cr = [Float](repeating: 0, count: 2_000)
        let cross = EffectsChain(sampleRate: 44_100)
        cross.configure(AudioEffects(crossfeed: .medium))
        cl.withUnsafeMutableBufferPointer { lp in cr.withUnsafeMutableBufferPointer { rp in
            cross.process([lp.baseAddress!, rp.baseAddress!], frames: 2_000, gain: 1)
        } }
        XCTAssertGreaterThan(cr.last!, 0.15)
        XCTAssertLessThan(cr.first!, 0.05) // low-passed: rises gradually
        XCTAssertTrue(cl.allSatisfy { $0 <= 1 })
    }
}
