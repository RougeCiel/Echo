import Accelerate
import Foundation

/// The key of a track and how far to trust it, from the notes that stand out
/// in what was heard of it. Techno often has none that is clear: a doubtful
/// one is kept, never to be looked for again, but counts as unknown.
public struct TrackKey: Codable, Equatable, Sendable {
    public var key: DJKey
    /// 0…1.
    public var trust: Double
    /// How much of the track was heard: 30 for Deezer's excerpt.
    public var seconds: Double

    public init(key: DJKey, trust: Double, seconds: Double) {
        self.key = key
        self.trust = trust
        self.seconds = seconds
    }

    /// Below this, unknown. Half of 257 excerpts of techno are above; of 30 s
    /// windows above, eight in ten go with the key of the whole track, and
    /// six in ten of those below.
    static let minTrust = 0.2

    /// The key AutoMix DJ found in a whole file: it says none when unsure,
    /// and is trusted as those it finds are here, by the median.
    public init(whole key: DJKey, seconds: Double) {
        self.init(key: key, trust: 0.5, seconds: seconds)
    }

    /// nil: nothing to hear. `notes`: as `notes(_:)` gives them, several
    /// parts of a track added up.
    public init?(notes: [Double], seconds: Double) {
        guard notes.count == 12, notes.contains(where: { $0 > 0 }) else { return nil }
        let all = (0..<12).flatMap { tonic -> [(key: DJKey, fit: Double)] in
            let turned = (0..<12).map { notes[($0 + tonic) % 12] }
            return [(DJKey(tonic: tonic, minor: false), Self.correlation(turned, Self.major)),
                    (DJKey(tonic: tonic, minor: true), Self.correlation(turned, Self.minor))]
        }.sorted { $0.fit > $1.fit }
        let best = all[0]
        // Its relative or a neighbour next in line changes little: only the
        // best key that would clash with it makes it doubtful.
        let rival = all.first { Self.steps($0.key, best.key) > 1 }?.fit ?? 0
        func unit(_ x: Double) -> Double { min(1, max(0, x)) }
        self.init(key: best.key, trust: unit((best.fit - 0.5) / 0.3) * unit((best.fit - rival) / 0.25), seconds: seconds)
    }

    /// Steps between two keys on the circle of fifths, a minor counted as its
    /// relative major: 0 the same notes, 1 all but one. As AutoMix DJ counts them.
    public static func steps(_ a: DJKey, _ b: DJKey) -> Int {
        func place(_ key: DJKey) -> Int { ((key.tonic + (key.minor ? 3 : 0)) * 7) % 12 }
        let d = abs(place(a) - place(b))
        // A fifth apart and one minor, the other major: further than it looks.
        return min(d, 12 - d) + (d != 0 && a.minor != b.minor ? 1 : 0)
    }

    // Krumhansl and Kessler's profiles of how much each degree is heard.
    private static let major = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    private static let minor = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    private static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let ma = a.reduce(0, +) / 12, mb = b.reduce(0, +) / 12
        let c = zip(a, b).reduce(0) { $0 + ($1.0 - ma) * ($1.1 - mb) }
        return c / ((a.reduce(0) { $0 + ($1 - ma) * ($1 - ma) } * b.reduce(0) { $0 + ($1 - mb) * ($1 - mb) }).squareRoot() + 1e-12)
    }

    /// How much each of the twelve notes stands out from 110 to 1800 Hz in
    /// audio at `AudioAnalyzer.sampleRate`, each moment counting the same, as
    /// `DJCues.key` hears a whole file. Empty: too short.
    static func notes(_ samples: [Float]) -> [Double] {
        let size = 16384, bins = size / 2, width = AudioAnalyzer.sampleRate / Double(size)
        guard samples.count >= size * 4, let fft = vDSP.FFT(log2n: 14, radix: .radix2, ofType: DSPSplitComplex.self) else { return [] }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        let low = Int(110 / width), high = Int(1800 / width)
        var out = [Double](repeating: 0, count: 12)
        var real = [Float](repeating: 0, count: bins), imaginary = real, power = real
        for start in stride(from: 0, through: samples.count - size, by: size / 2) {
            let x = vDSP.multiply(samples[start..<(start + size)], window)
            real.withUnsafeMutableBufferPointer { re in
                imaginary.withUnsafeMutableBufferPointer { im in
                    var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                    x.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(bins)) }
                    fft.forward(input: split, output: &split)
                    vDSP.squareMagnitudes(split, result: &power)
                }
            }
            let top = vDSP.maximum(power[low...high])
            guard top > 1e-5 else { continue }
            var heard = [Double](repeating: 0, count: 12)
            for b in low...high where power[b] > 0.0025 * top && power[b] > power[b - 1] && power[b] >= power[b + 1] {
                let (l, m, r) = (Double(power[b - 1]).squareRoot(), Double(power[b]).squareRoot(), Double(power[b + 1]).squareRoot())
                let note = 69 + 12 * log2((Double(b) + 0.5 * (l - r) / (l - 2 * m + r)) * width / 440), nearest = note.rounded()
                if abs(note - nearest) < 0.35 { heard[((Int(nearest) % 12) + 12) % 12] += m }
            }
            let sum = heard.reduce(0, +)
            if sum > 0 { for i in 0..<12 { out[i] += heard[i] / sum } }
        }
        return out
    }
}

public extension TrackKey {
    /// The key told by several windows of one track; nil: nothing to hear.
    init?(_ windows: [AudioAnalysis]) {
        let heard = windows.filter { $0.notes.count == 12 }
        self.init(notes: (0..<12).map { i in heard.reduce(0) { $0 + $1.notes[i] } }, seconds: heard.reduce(0) { $0 + $1.end - $1.start })
    }
}
