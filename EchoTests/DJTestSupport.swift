import Accelerate
import AVFoundation
@testable import EchoKit

/// A made-up techno track whose truth is known: a kick on every beat of
/// `kicks`, a bass and a hat between them, a soft chord all along.
struct DJFixture {
    /// Half the usual one: the tests take half as long.
    static let rate = 22_050.0

    var track: DJTrack
    var url: URL

    /// `drop`: the beat its kick comes back on. `note`: its bass, in Hz.
    /// `key`: the one it is said to be in, its chord being the same everywhere. `isKnown`: its notes, its rhythm and its phrases are too, for `DJMeeting`.
    /// `shaker`: how loud its hats are on the sixteenths the other has none on. `bare`: beats that only have their kick and bass.
    init(bpm: Double, beats: Int, kicks: [Range<Int>], drop: Int, note: Double, key: DJKey? = nil, isKnown: Bool = false, shaker: Double = 0, bare: Range<Int> = 0..<0,
         in directory: URL, name: String) throws {
        let rate = Self.rate, beat = 60 / bpm * rate, count = Int(Double(beats) * beat)
        let pattern = Self.pattern(note: note, shaker: shaker, count: Int(beat) - 8)
        var x = (0..<2205).map { i in
            Float([440.0, 880, 1320, 2640].reduce(0) { $0 + 0.025 * sin(2 * .pi * $1 * Double(i) / rate) })
        }
        // The chord: whole periods, repeated.
        x = Array(repeating: x, count: count / x.count + 1).flatMap { $0 }
        x.removeLast(x.count - count)
        var played = [Bool](repeating: false, count: beats)
        for n in kicks.flatMap({ Array($0) }) {
            played[n] = true
            let at = Int((Double(n) * beat).rounded())
            let sum = vDSP.add(x[at..<at + pattern.count], pattern)
            x.replaceSubrange(at..<at + pattern.count, with: sum)
        }
        if !bare.isEmpty {
            let from = Int((Double(bare.lowerBound) * beat).rounded()), to = Int((Double(bare.upperBound) * beat).rounded())
            x.replaceSubrange(from..<to, with: DJEffects.low(DJSamples(x[from..<to]), cutoff: 600, rate: rate))
        }
        let level = (0..<beats).map { n in
            Float(DJEffects.dB(DJEffects.energy(x, Int(Double(n) * beat), Int(Double(n + 1) * beat))))
        }
        let after = kicks.first { $0.contains(drop) }.map { $0.upperBound - drop } ?? 0
        let silent = played[..<drop].reversed().prefix { !$0 }.count
        track = DJTrack(sampleRate: rate, duration: Double(count) / rate, musicStart: 0, musicEnd: Double(count) / rate, bpm: bpm, firstBeat: 0,
                        drops: [DJDrop(time: Double(drop) * beat / rate, breakBeats: silent, kickBeats: after, level: 0)],
                        kick: played, bands: level.enumerated().map { n, level in
                            bare.contains(n) ? [level, level, level, level - 20, level - 20] : (0..<5).map { isKnown && $0 == 3 && n / 16 % 2 == 1 ? level - 3 : level }
                        }, level: level,
                        vocal: [Float](repeating: 0, count: beats), groove: level.sorted()[beats * 8 / 10], peak: vDSP.maximumMagnitude(x),
                        hooks: [DJClip(start: Double(drop) * beat / rate, beats: 4, score: 0.9)], key: key,
                        notes: isKnown ? Data((0..<beats).flatMap { _ in [0, 0, 0, 0, 40, 0, 0, 0, 0, 90, 0, 0] as [UInt8] }) : Data(),
                        rhythm: isKnown ? Data((0..<beats).flatMap { _ in [60, 0, 60, 0] as [UInt8] }) : Data(),
                        attacks: isKnown ? Data(repeating: 125, count: 4 * beats) : Data())
        url = directory.appendingPathComponent(name + ".caf")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
                                       AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        for c in 0..<2 { x.withUnsafeBufferPointer { buffer.floatChannelData![c].update(from: $0.baseAddress!, count: count) } }
        try file.write(from: buffer)
    }

    private static func pattern(note: Double, shaker: Double, count: Int) -> [Float] {
        var random = DJRandom(7)
        return (0..<count).map { i in
            let t = Double(i) / rate, half = Double(count) / rate / 2
            // Distorted: heard above the bass too.
            var v = 0.6 * tanh(5 * sin(2 * .pi * (50 * t + 4 * (1 - exp(-t * 40)))) * exp(-t * 12))
            v += 0.3 * (random.unit() - 0.5) * exp(-t * 400)
            if t > half {
                v += 0.25 * sin(2 * .pi * note * t) * min(1, (t - half) * 200) * min(1, (2 * half - t) * 200)
                v += 0.4 * (random.unit() - 0.5) * exp(-(t - half) * 60)
            }
            if shaker > 0 { v += shaker * (random.unit() - 0.5) * exp(-(t - (t < half ? 0.5 : 1.5) * half) * 40) * (t.truncatingRemainder(dividingBy: half) < half / 2 ? 0 : 1) }
            return Float(v)
        }
    }

    /// Two that go together: a groove to leave, then a long break and its drop.
    static func pair(in directory: URL) throws -> (outgoing: DJFixture, incoming: DJFixture) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (try DJFixture(bpm: 154, beats: 264, kicks: [0..<32, 64..<264], drop: 64, note: 55, in: directory, name: "outgoing"),
                try DJFixture(bpm: 156, beats: 240, kicks: [64..<240], drop: 64, note: 65, in: directory, name: "incoming"))
    }
}
