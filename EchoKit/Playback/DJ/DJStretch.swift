import Accelerate
import Foundation

/// Two channels of a file's samples, `start` the file's sample at index 0.
struct DJWindow {
    var start: Int
    var channels: [DJSamples]
    var count: Int { channels[0].count }

    var mono: DJSamples {
        guard channels.count > 1 else { return channels[0] }
        var out = DJSamples(zeros: count)
        vDSP.add(channels[0], channels[1], result: &out)
        vDSP.multiply(0.5, out, result: &out)
        return out
    }
}

/// Changes the outgoing track's tempo along a curve: `source(t)` is the source
/// sample wanted at output sample t.
enum DJStretch {
    /// As a turntable does, pitch and tempo together: exact to a fraction of a
    /// sample. `cutoff` under 1 also takes a higher sample rate down.
    static func varispeed(_ channels: [DJSamples], count: Int, cutoff: Double = 1, source: (Double) -> Double) -> [DJSamples] {
        let half = 16, phases = 512, taps = 2 * half
        var table = [Float](repeating: 0, count: (phases + 2) * taps)
        for p in 0...(phases + 1) {
            for k in 0..<taps {
                let t = Double(k - half + 1) - Double(p) / Double(phases)
                guard abs(t) < Double(half) else { continue }
                let sinc = abs(t) < 1e-9 ? cutoff : sin(.pi * t * cutoff) / (.pi * t)
                table[p * taps + k] = Float(sinc * (0.5 + 0.5 * cos(.pi * t / Double(half))))
            }
        }
        let n = channels[0].count
        var out = channels.map { _ in DJSamples(zeros: count) }
        table.withUnsafeBufferPointer { table in
            for c in channels.indices {
                channels[c].withUnsafeBufferPointer { x in
                    out[c].withUnsafeMutableBufferPointer { y in
                        for i in 0..<count {
                            let s = source(Double(i)), whole = Int(s.rounded(.down)), phase = (s - Double(whole)) * Double(phases)
                            let p = Int(phase), from = whole - half + 1
                            guard from >= 0, from + taps <= n else { continue }
                            var a: Float = 0, b: Float = 0
                            vDSP_dotpr(x.baseAddress! + from, 1, table.baseAddress! + p * taps, 1, &a, vDSP_Length(taps))
                            vDSP_dotpr(x.baseAddress! + from, 1, table.baseAddress! + (p + 1) * taps, 1, &b, vDSP_Length(taps))
                            y[i] = a + Float(phase - Double(p)) * (b - a)
                        }
                    }
                }
            }
        }
        return out
    }

    private static let grain = 1024
    private static let radius = 256

    /// Keeps the pitch (WSOLA): overlapped grains, each moved a little to join
    /// the last one in phase, but never around a kick (`attacks`, source samples).
    static func wsola(_ channels: [DJSamples], count: Int, attacks: [Int], source: (Double) -> Double) -> [DJSamples] {
        let hop = grain / 2, n = channels[0].count
        guard n > 2 * grain else { return channels.map { _ in DJSamples(zeros: count) } }
        var out = channels.map { _ in DJSamples(zeros: count + grain) }
        let window = (0..<grain).map { Float(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(grain))) }
        var mono = channels[0]
        if channels.count > 1 { vDSP.add(channels[0], channels[1], result: &mono) }
        var previous: Int?, o = 0, next = 0
        var scratch = [Float](repeating: 0, count: grain)
        while o < count {
            let wanted = Int(source(Double(o)).rounded())
            var at = wanted
            if let previous {
                // What would follow without any stretch: no seam at all.
                let natural = previous + hop
                while next < attacks.count, attacks[next] < wanted - grain { next += 1 }
                let nearAttack = next < attacks.count && attacks[next] < wanted + grain + radius
                if abs(natural - wanted) <= 24 || (!nearAttack && abs(natural - wanted) <= radius) {
                    at = natural
                } else {
                    // Before an attack the grain may hardly move, so that the attack itself falls right.
                    at = closest(mono, natural, wanted, radius: nearAttack ? 48 : radius)
                }
            }
            at = max(0, min(n - grain, at))
            for c in channels.indices {
                channels[c].withUnsafeBufferPointer { s in
                    out[c].withUnsafeMutableBufferPointer { d in
                        let from = s.baseAddress! + at, to = d.baseAddress! + o
                        if previous == nil {
                            to.update(from: from, count: hop)
                            vDSP_vma(from + hop, 1, Array(window[hop...]), 1, to + hop, 1, to + hop, 1, vDSP_Length(hop))
                        } else {
                            vDSP_vmul(from, 1, window, 1, &scratch, 1, vDSP_Length(grain))
                            vDSP_vadd(to, 1, scratch, 1, to, 1, vDSP_Length(grain))
                        }
                    }
                }
            }
            previous = at
            o += hop
        }
        for c in out.indices { out[c].keep(count) }
        return out
    }

    /// Around `wanted`, the grain that looks most like what follows the last one.
    private static func closest(_ x: DJSamples, _ natural: Int, _ wanted: Int, radius r: Int) -> Int {
        let length = grain / 2, from = wanted - r
        guard natural >= 0, natural + length <= x.count, from >= 0, from + 2 * r + length <= x.count else { return wanted }
        var match = [Float](repeating: 0, count: 2 * r + 1)
        return x.withUnsafeBufferPointer { p in
            vDSP_conv(p.baseAddress! + from, 1, p.baseAddress! + natural, 1, &match, 1, vDSP_Length(2 * r + 1), vDSP_Length(length))
            var energy: Float = 0, best = r, bestValue = -Float.infinity
            vDSP_svesq(p.baseAddress! + from, 1, &energy, vDSP_Length(length))
            for i in 0...(2 * r) {
                let value = match[i] / max(energy, 1e-9).squareRoot()
                if value > bestValue { bestValue = value; best = i }
                if i < 2 * r { energy += p[from + i + length] * p[from + i + length] - p[from + i] * p[from + i] }
            }
            return from + best
        }
    }
}

/// Where kicks attack, finer than the analysis: every half millisecond, how
/// much each band has just risen. A rolling bass hides the thump, a hat the
/// body: only the kick rises everywhere at once.
struct DJAttacks {
    private let hop: Int
    /// 1: as sharp as the sharpest attacks of the excerpt.
    let rise: [Float]

    /// `click`: only the top of the kick, where distorted ones attack apart from their thump.
    init(_ mono: DJSamples, rate: Double, click: Bool = false) {
        let hop = max(1, Int(rate / 2000)), n = mono.count / hop
        self.hop = hop
        var total = [Float](repeating: 0, count: n)
        // Below 150 Hz, 150-600, 600-2000, 2000-6000: weight, and half a window in steps.
        let bands = [(150.0, Float(0.6), 16), (600, 0.8, 10), (2000, 1, 8), (6000, 0.8, 8)]
        var energies = [[Float]](repeating: [Float](repeating: 0, count: n), count: bands.count)
        // Some seconds at a time: whole copies of a minute would weigh too much on a phone.
        let block = 4096, margin = 8192
        for first in stride(from: 0, to: n, by: block) {
            let from = max(0, first * hop - margin), to = min(mono.count, (first + block) * hop + margin)
            let x = DJSamples(mono[from..<to])
            var under = DJSamples(zeros: x.count)
            for (b, band) in bands.enumerated() {
                let upTo = DJEffects.low(x, cutoff: band.0, rate: rate)
                var own = under
                vDSP.subtract(upTo, under, result: &own)
                under = upTo
                for k in first..<min(n, first + block) { energies[b][k] = DJEffects.energy(own, k * hop - from, (k + 1) * hop - from) }
            }
        }
        for ((cutoff, weight, w), energy) in zip(bands, energies) {
            if click, cutoff <= 600 { continue }
            var sum = [Float](repeating: 0, count: n + 1)
            for k in 0..<n { sum[k + 1] = sum[k] + energy[k] }
            let loud = n == 0 ? 0 : energy.sorted()[(n - 1) * 95 / 100]
            // A band that is hardly there says nothing.
            let floor = max(loud * 0.01, 1e-6) * Float(w)
            guard n > 2 * w else { continue }
            for k in w...(n - w) where k < n {
                let after = max(0, sum[k + w] - sum[k]), before = max(0, sum[k] - sum[k - w])
                total[k] += weight * max(0, log((after + floor) / (before + floor)))
            }
        }
        let sharp = n == 0 ? 1 : max(1, total.sorted()[(n - 1) * 995 / 1000])
        rise = vDSP.divide(total, sharp)
    }

    /// The attack nearest to a kick expected at `sample`, nil when none is clear.
    func near(_ sample: Double, within reach: Double) -> Double? {
        let a = max(1, Int((sample - reach) / Double(hop))), b = min(rise.count - 2, Int((sample + reach) / Double(hop)))
        guard b > a, let k = (a...b).max(by: { rise[$0] < rise[$1] }), rise[k] > 0.3, k > a, k < b else { return nil }
        return Self.top(rise[k - 1], rise[k], rise[k + 1], at: k) * Double(hop)
    }

    /// The usual delay of the kicks after the beats given: their attacks laid
    /// over each other, so that what is not on every beat fades away.
    func offset(_ beats: [Double], within reach: Double) -> Double? {
        let r = Int(reach / Double(hop)), (laid, count) = laid(beats, r)
        guard count >= 4, let best = laid.indices.max(by: { laid[$0] < laid[$1] }), best > 0, best < laid.count - 1, laid[best] / count > 0.45 else { return nil }
        // Two attacks as strong on every beat: no telling which is the kick.
        let apart = Int(0.004 * 2000)
        if laid.indices.contains(where: { abs($0 - best) > apart && laid[$0] > 0.8 * laid[best] }) { return nil }
        return (Self.top(laid[best - 1], laid[best], laid[best + 1], at: best) - Double(r)) * Double(hop)
    }

    /// Whether something else strikes 4 to 10 ms before each kick, over half
    /// as hard: the ear follows one or the other, no telling which.
    func doubled(_ beats: [Double], within reach: Double) -> Bool {
        let r = Int(reach / Double(hop)), laid = laid(beats, r).sum
        guard let best = laid.indices.max(by: { laid[$0] < laid[$1] }) else { return false }
        // Well before the beat, the strongest is the one too many: the kick is after it.
        if best < r - 16 { return laid[(best + 8)...].contains { $0 > 0.55 * laid[best] } }
        guard best > 8 else { return false }
        return laid[max(0, best - 20)...(best - 8)].contains { $0 > 0.55 * laid[best] }
    }

    private func laid(_ beats: [Double], _ r: Int) -> (sum: [Float], count: Float) {
        var laid = [Float](repeating: 0, count: 2 * r + 1), count: Float = 0
        for beat in beats {
            let k = Int((beat / Double(hop)).rounded())
            guard k - r >= 0, k + r < rise.count else { continue }
            for i in laid.indices { laid[i] += min(1, rise[k - r + i]) }
            count += 1
        }
        return (laid, count)
    }

    /// Between the steps, where a parabola through three of them peaks.
    private static func top(_ l: Float, _ c: Float, _ r: Float, at k: Int) -> Double {
        let bend = l - 2 * c + r
        return Double(k) + (bend < 0 ? Double(0.5 * (l - r) / bend) : 0)
    }
}
