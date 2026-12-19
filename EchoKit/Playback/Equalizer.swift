import Foundation

/// The equalizer's settings, as the web app has them (js/equalizer.js): 3 to
/// 32 peaking bands spaced logarithmically from 20 Hz to 20 kHz, ±12 dB each,
/// a preamp of ±20 dB, presets defined on 16 bands and interpolated.
public struct EqualizerSettings: Codable, Equatable, Sendable {
    public static let bandRange = 3...32
    public static let gainRange: ClosedRange<Double> = -12...12
    public static let preampRange: ClosedRange<Double> = -20...20

    public var enabled: Bool
    /// dB per band; its count is the number of bands.
    public var gains: [Double]
    public var preamp: Double
    /// The preset the gains come from, nil once edited by hand.
    public var preset: String?

    public init(enabled: Bool = false, bandCount: Int = 16, preamp: Double = 0, preset: String? = "flat") {
        self.enabled = enabled
        self.gains = Array(repeating: 0, count: Self.clampBands(bandCount))
        self.preamp = preamp
        self.preset = preset
    }

    public var bandCount: Int { gains.count }
    public var frequencies: [Double] { Self.frequencies(count: bandCount) }
    /// Nothing to do: off, or flat with no preamp.
    public var isNeutral: Bool { !enabled || (preamp == 0 && gains.allSatisfy { $0 == 0 }) }

    /// Changes the number of bands, keeping the curve's shape.
    public mutating func setBandCount(_ count: Int) {
        let n = Self.clampBands(count)
        guard n != bandCount else { return }
        gains = Self.interpolate(gains, to: n)
    }

    public mutating func apply(_ preset: EqualizerPreset) {
        gains = Self.interpolate(preset.gains, to: bandCount)
        self.preset = preset.id
    }

    public mutating func setGain(_ db: Double, band: Int) {
        guard gains.indices.contains(band) else { return }
        gains[band] = min(max(db, Self.gainRange.lowerBound), Self.gainRange.upperBound)
        preset = nil
    }

    /// Log-spaced centre frequencies from 20 Hz to 20 kHz (`generateFrequencies`).
    public static func frequencies(count: Int, min: Double = 20, max: Double = 20_000) -> [Double] {
        guard count > 1 else { return [sqrt(min * max)] }
        return (0..<count).map { i in (min * pow(max / min, Double(i) / Double(count - 1))).rounded() }
    }

    /// Q of every band: 2.5 at 16 bands, wider with fewer (`_calculateQ`).
    public static func q(bandCount: Int) -> Double { 2.5 * sqrt(16 / Double(Swift.max(bandCount, 1))) }

    /// Linear resampling of a curve to another number of bands (`interpolatePreset`).
    public static func interpolate(_ gains: [Double], to count: Int) -> [Double] {
        guard !gains.isEmpty else { return Array(repeating: 0, count: count) }
        guard gains.count != count else { return gains }
        guard count > 1 else { return [gains.reduce(0, +) / Double(gains.count)] }
        return (0..<count).map { i in
            let position = Double(i) / Double(count - 1) * Double(gains.count - 1)
            let low = Int(position.rounded(.down)), high = Swift.min(low + 1, gains.count - 1)
            let t = position - Double(low)
            return gains[low] + (gains[high] - gains[low]) * t
        }
    }

    static func clampBands(_ n: Int) -> Int { Swift.min(Swift.max(n, bandRange.lowerBound), bandRange.upperBound) }
}

public struct EqualizerPreset: Identifiable, Sendable {
    public let id: String
    public let name: String
    /// dB on 16 bands.
    public let gains: [Double]

    /// The web app's presets.
    public static let all: [EqualizerPreset] = [
        .init(id: "flat", name: "Neutre", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        .init(id: "bass_boost", name: "Basses +", gains: [6, 5, 4.5, 4, 3, 2, 1, 0.5, 0, 0, 0, 0, 0, 0, 0, 0]),
        .init(id: "bass_reducer", name: "Basses −", gains: [-6, -5, -4, -3, -2, -1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        .init(id: "treble_boost", name: "Aigus +", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 3, 4, 5, 5.5, 6]),
        .init(id: "treble_reducer", name: "Aigus −", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, -1, -2, -3, -4, -5, -5.5, -6]),
        .init(id: "vocal_boost", name: "Voix", gains: [-2, -1, 0, 0, 1, 2, 3, 4, 4, 3, 2, 1, 0, 0, -1, -2]),
        .init(id: "loudness", name: "Loudness", gains: [5, 4, 3, 1, 0, -1, -1, 0, 0, 1, 2, 3, 4, 4.5, 4, 3]),
        .init(id: "rock", name: "Rock", gains: [4, 3.5, 3, 2, -1, -2, -1, 1, 2, 3, 3.5, 4, 4, 3, 2, 1]),
        .init(id: "pop", name: "Pop", gains: [-1, 0, 1, 2, 3, 3, 2, 1, 0, 1, 2, 2, 2, 2, 1, 0]),
        .init(id: "classical", name: "Classique", gains: [3, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 3, 3, 2]),
        .init(id: "jazz", name: "Jazz", gains: [3, 2, 1, 1, -1, -1, 0, 1, 2, 2, 2, 2, 2, 2, 2, 2]),
        .init(id: "electronic", name: "Électronique", gains: [4, 3.5, 3, 1, 0, -1, 0, 1, 2, 3, 3, 2, 2, 3, 4, 3.5]),
        .init(id: "hip_hop", name: "Hip-hop", gains: [5, 4.5, 4, 3, 1, 0, 0, 1, 1, 1, 1, 1, 1, 2, 2, 2]),
        .init(id: "r_and_b", name: "R&B", gains: [3, 5, 4, 2, 1, 0, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1]),
        .init(id: "acoustic", name: "Acoustique", gains: [3, 2, 1, 1, 2, 2, 1, 0, 0, 1, 1, 2, 3, 3, 2, 1]),
        .init(id: "podcast", name: "Voix parlée", gains: [-3, -2, -1, 0, 1, 2, 3, 4, 4, 3, 2, 1, 0, -1, -2, -3]),
    ]

    public static func named(_ id: String?) -> EqualizerPreset? { all.first { $0.id == id } }
}

/// Normalised biquad coefficients (a0 = 1).
public struct Biquad: Equatable, Sendable {
    public var b0, b1, b2, a1, a2: Float

    public static let identity = Biquad(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    /// RBJ Audio EQ Cookbook peaking filter, as Web Audio's `peaking` type.
    public static func peaking(frequency: Double, q: Double, gainDB: Double, sampleRate: Double) -> Biquad {
        guard gainDB != 0, sampleRate > 0, frequency > 0, frequency < sampleRate / 2 else { return .identity }
        let a = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w0) / (2 * q)
        let cosw = cos(w0)
        let a0 = 1 + alpha / a
        return Biquad(b0: Float((1 + alpha * a) / a0), b1: Float(-2 * cosw / a0), b2: Float((1 - alpha * a) / a0),
                      a1: Float(-2 * cosw / a0), a2: Float((1 - alpha / a) / a0))
    }

    /// RBJ Audio EQ Cookbook high-pass (AutoMix sweeps one over the outgoing track).
    public static func highPass(frequency: Double, q: Double = 0.707, sampleRate: Double) -> Biquad {
        guard sampleRate > 0, frequency > 0, frequency < sampleRate / 2, q > 0 else { return .identity }
        let w0 = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w0) / (2 * q)
        let cosw = cos(w0)
        let a0 = 1 + alpha
        return Biquad(b0: Float((1 + cosw) / 2 / a0), b1: Float(-(1 + cosw) / a0), b2: Float((1 + cosw) / 2 / a0),
                      a1: Float(-2 * cosw / a0), a2: Float((1 - alpha) / a0))
    }

    /// Gain in dB at `frequency` (for tests and a response curve).
    public func response(at frequency: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        func mag(_ c0: Double, _ c1: Double, _ c2: Double) -> Double {
            let re = c0 + c1 * cos(w) + c2 * cos(2 * w)
            let im = -(c1 * sin(w) + c2 * sin(2 * w))
            return sqrt(re * re + im * im)
        }
        return 20 * log10(mag(Double(b0), Double(b1), Double(b2)) / mag(1, Double(a1), Double(a2)))
    }
}

/// The filter chain for one stream: coefficients from the settings, and the
/// state of each band per channel. Processes non-interleaved Float32 buffers
/// in place. Not thread-safe: one per audio stream, on its render thread.
public final class EqualizerChain {
    public private(set) var sampleRate: Double
    public private(set) var channels: Int
    private var filters: [Biquad] = []
    private var preampGain: Float = 1
    private var bypass = true
    /// (z1, z2) per channel and band, flat: [(c * bands + b) * 2], transposed
    /// direct form II. Raw memory: the render thread neither allocates nor
    /// goes through generic collections.
    private var state: UnsafeMutablePointer<Float>
    private var stateCount = 0

    public init(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = max(channels, 1)
        state = .allocate(capacity: 1)
    }

    deinit { state.deallocate() }

    public func configure(_ settings: EqualizerSettings) {
        let q = EqualizerSettings.q(bandCount: settings.bandCount)
        configure(filters: zip(settings.frequencies, settings.gains)
                    .map { Biquad.peaking(frequency: $0, q: q, gainDB: $1, sampleRate: sampleRate) },
                  preampDB: settings.preamp, enabled: !settings.isNeutral)
    }

    /// Any filters (a headphone correction, say), after a preamp.
    public func configure(filters: [Biquad], preampDB: Double, enabled: Bool) {
        let next = filters.filter { $0 != .identity }
        bypass = !enabled || (next.isEmpty && preampDB == 0)
        preampGain = Float(pow(10, preampDB / 20))
        let count = channels * next.count * 2
        if next.count != self.filters.count || count != stateCount {
            state.deallocate()
            state = .allocate(capacity: max(count, 1))
            state.initialize(repeating: 0, count: max(count, 1))
            stateCount = count
        }
        self.filters = next
    }

    /// `buffers`: one pointer per channel, `frames` samples each.
    public func process(_ buffers: [UnsafeMutablePointer<Float>], frames: Int) {
        var c = 0
        while c < buffers.count {
            process(channel: c, buffers[c], frames: frames)
            c += 1
        }
    }

    /// One channel's samples, in place.
    public func process(channel c: Int, _ samples: UnsafeMutablePointer<Float>, frames: Int) {
        guard !bypass, c < channels, frames > 0 else { return }
        if preampGain != 1 {
            let g = preampGain
            var i = 0
            while i < frames { samples[i] *= g; i += 1 }
        }
        filters.withUnsafeBufferPointer { bands in
            let base = state + c * bands.count * 2
            var b = 0
            while b < bands.count {
                let f = bands[b]
                var z1 = base[b * 2], z2 = base[b * 2 + 1]
                var i = 0
                while i < frames {
                    let x = samples[i]
                    let y = f.b0 * x + z1
                    z1 = f.b1 * x - f.a1 * y + z2
                    z2 = f.b2 * x - f.a2 * y
                    samples[i] = y
                    i += 1
                }
                // Flush denormals so silence does not slow the CPU down.
                if abs(z1) < 1e-15 { z1 = 0 }
                if abs(z2) < 1e-15 { z2 = 0 }
                base[b * 2] = z1
                base[b * 2 + 1] = z2
                b += 1
            }
        }
    }
}
