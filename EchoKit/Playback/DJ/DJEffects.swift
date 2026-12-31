import Accelerate
import Foundation

// AutoMix DJ: the mixer's effects, on whole buffers rendered in advance.

/// A value that moves with the beats, straight lines between its points. Two
/// points on the same beat make a step, done just before it (`DJClock`).
struct DJCurve: Equatable {
    var points: [(beat: Double, value: Double)]

    init(_ points: [(Double, Double)]) { self.points = points.map { (beat: $0.0, value: $0.1) } }

    static func == (a: DJCurve, b: DJCurve) -> Bool {
        a.points.count == b.points.count && zip(a.points, b.points).allSatisfy { $0.beat == $1.beat && $0.value == $1.value }
    }

    /// Its value every `DJCurve.step` samples of a buffer that starts at `start`.
    func values(start: Int, count: Int, clock: DJClock, log: Bool = false) -> [Double] {
        var at = points.map { clock.sample($0.beat) - clock.lead }
        for i in at.indices.dropLast() where points[i].beat == points[i + 1].beat { at[i] -= clock.fade }
        var out = [Double](), i = 0
        out.reserveCapacity(count / Self.step + 2)
        for block in 0...(count / Self.step + 1) {
            let t = Double(start + block * Self.step)
            while i < at.count, at[i] <= t { i += 1 }
            if i == 0 { out.append(points.first?.value ?? 0); continue }
            if i == at.count { out.append(points[i - 1].value); continue }
            let x = (t - at[i - 1]) / max(1e-9, at[i] - at[i - 1]), a = points[i - 1].value, b = points[i].value
            out.append(log ? a * pow(b / a, x) : a + (b - a) * x)
        }
        return out
    }

    static let step = 32
}

/// Beats to samples, 0 the incoming drop's attack.
struct DJClock: Equatable {
    var rate: Double
    /// Samples per beat.
    var beat: Double
    /// Before the beat `pivot`, those of the outgoing track when it keeps its own tempo.
    var before: Double?
    var pivot = 0.0
    /// Both tracks go together from the outgoing's tempo to the incoming's (`meeting`).
    var slide: Slide?

    struct Slide: Equatable {
        /// The beat it ends on, and how many it lasts.
        var end: Double, beats: Double
        /// Samples per beat of the outgoing before it.
        var from: Double
    }

    /// Cuts end this much before the beat, so that a kick's attack is always whole.
    var lead: Double { 0.002 * rate }
    var fade: Double { 0.003 * rate }

    func sample(_ beats: Double) -> Double {
        if let slide, beats < slide.end {
            // The outgoing's speed goes from 1 to `rate` in a straight line, as in `DJRenderer.Warp`.
            let rate = slide.from / beat, length = 2 * slide.beats * slide.from / (1 + rate), left = min(slide.end - beats, slide.beats), a = (rate - 1) / (2 * length)
            let back = abs(a) < 1e-12 ? left * beat : 2 * left * slide.from / (rate + max(0, rate * rate - 4 * a * left * slide.from).squareRoot())
            return slide.end * beat - back - max(0, slide.end - beats - slide.beats) * slide.from
        }
        guard let before, beats < pivot else { return beats * beat }
        return pivot * beat + (beats - pivot) * before
    }

    func beats(at sample: Double) -> Double {
        if let slide, sample < slide.end * beat {
            let rate = slide.from / beat, length = 2 * slide.beats * slide.from / (1 + rate), back = slide.end * beat - sample, t = min(back, length)
            return slide.end - (rate * t - (rate - 1) * t * t / (2 * length) + max(0, back - length)) / slide.from
        }
        guard let before, sample < pivot * beat else { return sample / beat }
        return pivot + (sample - pivot * beat) / before
    }
}

enum DJEffects {
    static func gain(_ dB: Double) -> Float { Float(pow(10, dB / 20)) }
    static func dB(_ energy: Float) -> Double { 10 * log10(Double(energy) + 1e-12) }

    // MARK: Filters

    /// b0 b1 b2 a1 a2, the cookbook formulas.
    static func section(highPass: Bool, cutoff: Double, q: Double, rate: Double) -> [Double] {
        let w = 2 * Double.pi * min(cutoff, rate * 0.45) / rate, alpha = sin(w) / (2 * q), c = cos(w), a0 = 1 + alpha
        let edge = highPass ? (1 + c) / 2 : (1 - c) / 2
        return [edge / a0, (highPass ? -2 : 2) * edge / a0, edge / a0, -2 * c / a0, (1 - alpha) / a0]
    }

    static func filter(_ x: some AccelerateBuffer<Float>, _ sections: [Double]) -> DJSamples {
        var y = DJSamples(x)
        filter(&y, sections)
        return y
    }

    private static func filter(_ x: inout DJSamples, _ sections: [Double]) {
        guard !x.isEmpty, let setup = vDSP_biquad_CreateSetup(sections, vDSP_Length(sections.count / 5)) else { return }
        defer { vDSP_biquad_DestroySetup(setup) }
        var state = [Float](repeating: 0, count: 2 * (sections.count / 5) + 2)
        x.withUnsafeMutableBufferPointer { vDSP_biquad(setup, &state, $0.baseAddress!, 1, $0.baseAddress!, 1, vDSP_Length($0.count)) }
    }

    /// Low-pass without any delay (forward then backward, 48 dB/octave): what is
    /// left, `x - low`, sums back to `x` exactly.
    static func low(_ x: some AccelerateBuffer<Float>, cutoff: Double, rate: Double) -> DJSamples {
        let sections = section(highPass: false, cutoff: cutoff, q: 0.5412, rate: rate)
            + section(highPass: false, cutoff: cutoff, q: 1.3066, rate: rate)
        var y = DJSamples(x)
        for _ in 0..<2 {
            filter(&y, sections)
            y.withUnsafeMutableBufferPointer { if let p = $0.baseAddress { vDSP_vrvrs(p, 1, vDSP_Length($0.count)) } }
        }
        return y
    }

    /// The three knobs of a DJ mixer, in dB (-60 and below: off). Untouched where all are at 0.
    static func equalize(_ x: inout DJSamples, low lowKnob: DJCurve?, mid midKnob: DJCurve?, high highKnob: DJCurve?, start: Int, clock: DJClock) {
        guard lowKnob != nil || midKnob != nil || highKnob != nil, !x.isEmpty else { return }
        let n = x.count, flat = DJCurve([(0, 0)])
        let knobs = [lowKnob ?? flat, midKnob ?? flat, highKnob ?? flat].map { curve in
            curve.values(start: start, count: n, clock: clock).map { $0 <= -60 ? 0 : gain($0) }
        }
        if knobs.allSatisfy({ $0.allSatisfy { $0 == 1 } }) { return }
        // Whole, not piece by piece: filtered backwards too, a piece would round otherwise than its neighbours.
        let lows = low(x, cutoff: 150, rate: clock.rate)
        let body = midKnob == nil && highKnob == nil ? nil : low(x, cutoff: 2500, rate: clock.rate)
        x.withUnsafeMutableBufferPointer { x in
            for block in 0...(n - 1) / DJCurve.step {
                let a = knobs.map { $0[block] }, b = knobs.map { $0[block + 1] }
                if a == [1, 1, 1], b == a { continue }
                for i in block * DJCurve.step..<min(n, (block + 1) * DJCurve.step) {
                    let t = Float(i - block * DJCurve.step) / Float(DJCurve.step)
                    let gl = a[0] + (b[0] - a[0]) * t, gm = a[1] + (b[1] - a[1]) * t, gh = a[2] + (b[2] - a[2]) * t
                    if let body { x[i] = gl * lows[i] + gm * (body[i] - lows[i]) + gh * (x[i] - body[i]) } else { x[i] += (gl - 1) * lows[i] }
                }
            }
        }
    }

    /// The filter knob: 24 dB/octave with some resonance, its cutoff moving (Hz; 20 and below: off, `x` untouched).
    static func highPass(_ x: inout DJSamples, cutoff: DJCurve, start: Int, clock: DJClock) {
        let n = x.count, hz = cutoff.values(start: start, count: n, clock: clock, log: true)
        var s = (0.0, 0.0, 0.0, 0.0), wet = 0.0
        // Turned on and off over 2 ms: its delay in the lows would click.
        let slew = 1 / (0.002 * clock.rate)
        var block = 0
        while block * DJCurve.step < n {
            let f = hz[block], range = block * DJCurve.step..<min(n, (block + 1) * DJCurve.step)
            block += 1
            // Off by the time it says so: the next block is already bypassed.
            let ahead = min(hz.count - 1, block + Int(0.002 * clock.rate) / DJCurve.step)
            let on = f > 20 && hz[ahead] > 20
            if !on, wet <= 0 { s = (0, 0, 0, 0); continue }
            let a = section(highPass: true, cutoff: max(20, f), q: 0.5412, rate: clock.rate)
            let b = section(highPass: true, cutoff: max(20, f), q: 1.3066, rate: clock.rate)
            for i in range {
                let v = Double(x[i])
                let y = a[0] * v + s.0
                s.0 = a[1] * v - a[3] * y + s.1
                s.1 = a[2] * v - a[4] * y
                let z = b[0] * y + s.2
                s.2 = b[1] * y - b[3] * z + s.3
                s.3 = b[2] * y - b[4] * z
                wet = on ? min(1, wet + slew) : max(0, wet - slew)
                x[i] = Float(v + (z - v) * wet)
            }
        }
    }

    static func fade(_ x: inout DJSamples, gainDB: DJCurve, start: Int, clock: DJClock) {
        guard !x.isEmpty else { return }
        let g = gainDB.values(start: start, count: x.count, clock: clock).map { $0 <= -60 ? 0 : gain($0) }
        for block in 0...(x.count - 1) / DJCurve.step where g[block] != 1 || g[block + 1] != 1 {
            for i in block * DJCurve.step..<min(x.count, (block + 1) * DJCurve.step) {
                x[i] *= g[block] + (g[block + 1] - g[block]) * Float(i - block * DJCurve.step) / Float(DJCurve.step)
            }
        }
    }

    // MARK: Drive

    /// A saturation that grows: `amount` in dB, how far the sound is pushed
    /// into a tanh, whatever its level is (0 and below: off, `x` untouched).
    /// Its peaks go, its level stays: denser, not louder. Worked out at four
    /// times the rate, for what it adds above the hearing not to fold back.
    static func drive(_ x: inout DJSamples, amount: DJCurve, start: Int, clock: DJClock) {
        let step = DJCurve.step, push = amount.values(start: start, count: x.count, clock: clock)
        guard let first = push.firstIndex(where: { $0 > 0 }), let last = push.lastIndex(where: { $0 > 0 }) else { return }
        let a = max(0, first - 1) * step, b = min(x.count, (last + 1) * step), times = 4, half = 12 * times
        guard b > a else { return }
        // A windowed sinc, both to draw the samples between and to come back.
        let taps = (-half...half).map { k -> Float in
            let t = Double(k) / Double(times) * 0.9, window = 0.5 + 0.5 * cos(.pi * Double(k) / Double(half + 1))
            return Float((t == 0 ? 1 : sin(.pi * t) / (.pi * t)) * 0.9 / Double(times) * window)
        }
        // Its level over a tenth of a second, that the curve is set to.
        let hop = max(step, Int(0.05 * clock.rate) / step * step), count = (b - a - 1) / hop + 1
        func levels(_ y: some AccelerateBuffer<Float>, from: Int) -> [Float] {
            (0...count).map { (energy(y, from + ($0 - 1) * hop, from + ($0 + 1) * hop) + 1e-10).squareRoot() }
        }
        func smooth(_ l: [Float], _ i: Int) -> Float {
            let k = i / hop, t = Float(i % hop) / Float(hop)
            return l[k] + (l[min(count, k + 1)] - l[k]) * t
        }
        let level = levels(x, from: a)
        // Once at a level of 1, times what it is pushed by; -15: where the curve begins to be heard.
        func gain(_ i: Int) -> Float {
            let k = (a + i) / step, t = Double((a + i) % step) / Double(step)
            return Self.gain(max(0, push[k] + (push[min(push.count - 1, k + 1)] - push[k]) * t) - 15)
        }
        var wide = DJSamples(zeros: (b - a) * times + 2 * half), wet = DJSamples(zeros: b - a)
        for i in 0..<b - a { wide[half + i * times] = x[a + i] * Float(times) / smooth(level, i) * gain(i) }
        wide = convolved(wide, taps)
        wide.withUnsafeMutableBufferPointer { p in
            var n = Int32(p.count)
            vvtanhf(p.baseAddress!, p.baseAddress!, &n)
        }
        wide = convolved(wide, taps)
        for i in 0..<b - a { wet[i] = wide[half + i * times] / gain(i) * smooth(level, i) }
        let after = levels(wet, from: 0)
        for i in 0..<b - a {
            let k = (a + i) / step, t = Double((a + i) % step) / Double(step)
            // In over its first 3 dB.
            let mix = Float(min(1, max(0, push[k] + (push[min(push.count - 1, k + 1)] - push[k]) * t) / 3))
            if mix > 0 { x[a + i] += mix * (wet[i] * smooth(level, i) / smooth(after, i) - x[a + i]) }
        }
    }

    /// Filtered by an odd number of taps, without any delay.
    private static func convolved(_ x: DJSamples, _ taps: [Float]) -> DJSamples {
        let half = taps.count / 2, count = x.count
        var padded = DJSamples(zeros: count + 2 * half), out = DJSamples(zeros: count)
        padded.withUnsafeMutableBufferPointer { p in x.withUnsafeBufferPointer { p.baseAddress!.advanced(by: half).update(from: $0.baseAddress!, count: count) } }
        padded.withUnsafeBufferPointer { p in
            out.withUnsafeMutableBufferPointer { vDSP_conv(p.baseAddress!, 1, taps, 1, $0.baseAddress!, 1, vDSP_Length(count), vDSP_Length(taps.count)) }
        }
        return out
    }

    // MARK: Echo and room

    /// Repeats only, not the input. Each one is duller and thinner than the last.
    static func echo(_ x: DJSamples, delay: Int, feedback: Float, lowCut: Double, highCut: Double, rate: Double) -> DJSamples {
        guard delay > 0 else { return x }
        let hp = section(highPass: true, cutoff: lowCut, q: 0.7071, rate: rate).map(Float.init)
        let lp = section(highPass: false, cutoff: highCut, q: 0.7071, rate: rate).map(Float.init)
        var out = DJSamples(zeros: x.count), s: (Float, Float, Float, Float) = (0, 0, 0, 0)
        guard x.count > delay else { return out }
        for i in delay..<x.count {
            let v = x[i - delay] + feedback * out[i - delay]
            let y = hp[0] * v + s.0
            s.0 = hp[1] * v - hp[3] * y + s.1
            s.1 = hp[2] * v - hp[4] * y
            let z = lp[0] * y + s.2
            s.2 = lp[1] * y - lp[3] * z + s.3
            s.3 = lp[2] * y - lp[4] * z
            out[i] = z
        }
        return out
    }

    /// A short room (four combs, two all-passes), wet only. `side` spreads the two channels.
    static func room(_ x: DJSamples, seconds: Double, side: Int, rate: Double) -> DJSamples {
        var out = DJSamples(zeros: x.count)
        for ms in [29.7, 37.1, 41.1, 43.7] {
            let d = Int(ms / 1000 * rate) + side * 23, g = Float(pow(10, -3 * Double(d) / rate / seconds))
            guard x.count > d else { continue }
            var line = x, damp: Float = 0
            for i in d..<x.count {
                damp += 0.6 * (line[i - d] - damp)
                line[i] = x[i] + g * damp
                out[i] += 0.25 * g * damp
            }
        }
        for ms in [5.0, 1.7] {
            let d = Int(ms / 1000 * rate) + side * 5
            guard x.count > d else { continue }
            var line = out
            for i in d..<x.count {
                line[i] = out[i] + 0.6 * line[i - d]
                out[i] = line[i - d] - 0.6 * line[i]
            }
        }
        return out
    }

    // MARK: Limiter

    /// Keeps the sum under a ceiling, given by sample (lower where tracks
    /// meet), and under `top` between the samples too, where the ceiling is
    /// lower than it: elsewhere the files pass untouched. The gain is down 3 ms
    /// before a peak and comes back within 60 ms. Returns it every
    /// `DJCurve.step` samples (the lowest of each).
    static func limit(_ channels: inout [DJSamples], rate: Double, top: Float = .infinity, ceiling: (Int) -> Float) -> [Float] {
        let n = channels[0].count, step = DJCurve.step
        var need = [Float](repeating: 1, count: n / step + 1), fine = [Float](repeating: 0, count: step)
        // What a converter draws a quarter, a half and three quarters of the way to the next sample.
        let between = [0.25, 0.5, 0.75].map { at in
            (-7...8).map { k in let t = Double(k) - at; return Float(sin(.pi * t) / (.pi * t) * (0.5 + 0.5 * cos(.pi * t / 8.5))) }
        }
        for c in channels.indices {
            channels[c].withUnsafeBufferPointer { p in
                for b in need.indices where b * step < n {
                    var peak: Float = 0
                    vDSP_maxmgv(p.baseAddress! + b * step, 1, &peak, vDSP_Length(min(step, n - b * step)))
                    let ceiling = ceiling(b * step)
                    if peak > ceiling { need[b] = min(need[b], ceiling / peak) }
                    guard ceiling < top, peak > 0.75 * top, b * step >= 8, (b + 1) * step + 8 <= n else { continue }
                    let hidden = between.map { taps -> Float in
                        vDSP_conv(p.baseAddress! + b * step - 7, 1, taps, 1, &fine, 1, vDSP_Length(step), vDSP_Length(taps.count))
                        return vDSP.maximumMagnitude(fine)
                    }.max() ?? 0
                    if hidden > top { need[b] = min(need[b], top / hidden) }
                }
            }
        }
        guard need.contains(where: { $0 < 1 }) else { return need }
        let ahead = max(1, Int(0.003 * rate) / step), release = Float(1 - exp(-Double(step) / (0.06 * rate / 3)))
        // Held around each peak, then a mean of as many blocks: smooth, and low enough on the peak itself.
        var held = need
        for b in need.indices where need[b] < 1 {
            for k in max(0, b - 2 * ahead)...min(need.count - 1, b + 1) { held[k] = min(held[k], need[b]) }
        }
        var smooth = held
        for b in held.indices {
            let from = b, to = min(held.count - 1, b + ahead)
            smooth[b] = min(held[b...to].max() ?? 1, max(held[b], held[from...to].reduce(0, +) / Float(to - from + 1)))
        }
        var g: Float = 1
        for b in smooth.indices {
            g = smooth[b] < g ? smooth[b] : g + (smooth[b] - g) * release
            if g > 0.9999 { g = 1 }
            smooth[b] = min(g, need[b])
        }
        for c in channels.indices {
            for b in smooth.indices where b * step < n {
                let a = smooth[b], z = b + 1 < smooth.count ? smooth[b + 1] : a
                if a == 1, z == 1 { continue }
                for i in b * step..<min(n, (b + 1) * step) {
                    // Never above what the block needs.
                    channels[c][i] *= min(a + (z - a) * Float(i - b * step) / Float(step), need[b])
                }
            }
        }
        return smooth
    }

    // MARK: Loudness

    /// Weighted as BS.1770 does: what 0 LU means here is only its difference with another.
    static func weighted(_ x: some AccelerateBuffer<Float>, rate: Double) -> DJSamples {
        let k = tan(Double.pi * 1681.97 / rate), vh = pow(10, 3.99984 / 20), vb = pow(vh, 0.49967), a0 = 1 + k / 0.70718 + k * k
        let shelf = [(vh + vb * k / 0.70718 + k * k) / a0, 2 * (k * k - vh) / a0, (vh - vb * k / 0.70718 + k * k) / a0,
                     2 * (k * k - 1) / a0, (1 - k / 0.70718 + k * k) / a0]
        return filter(x, shelf + section(highPass: true, cutoff: 38.1355, q: 0.50033, rate: rate))
    }

    static func energy(_ x: some AccelerateBuffer<Float>, _ from: Int, _ to: Int) -> Float {
        let a = max(0, from), b = min(x.count, to)
        guard b > a else { return 0 }
        var e: Float = 0
        x.withUnsafeBufferPointer { vDSP_measqv($0.baseAddress! + a, 1, &e, vDSP_Length(b - a)) }
        return e
    }
}

/// A generator that gives the same draws for the same seed, on every device.
struct DJRandom: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func pick<T>(_ items: [T]) -> T { items[Int(next() % UInt64(items.count))] }
}
