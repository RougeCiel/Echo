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

// MARK: Wide gaps

extension DJStretch {
    /// Moved in time and in pitch apart: played at `pitch` times its speed first, as a turntable
    /// would, then given the time wanted by `wsola`, or by `splice` when `wide` (its sample rate).
    static func tuned(_ channels: [DJSamples], count: Int, attacks: [Int], wide: Double?, pitch: (Double) -> Double, source: (Double) -> Double) -> [DJSamples] {
        // The same moments in the file and once its speed has changed, every 64 samples of output, straight lines between.
        let step = 64.0, first = -4096.0, n = (count + 8192) / 64 + 2
        let file = (0..<n).map { source(first + Double($0) * step) }, pitches = (0..<n).map { pitch(first + (Double($0) - 0.5) * step) }
        var played = [0.0]
        for i in 1..<n { played.append(played[i - 1] + (file[i] - file[i - 1]) / pitches[i]) }
        var at = 0
        func place(_ x: Double, _ from: [Double], _ to: [Double]) -> Double {
            while at > 0, from[at] > x { at -= 1 }
            while at < n - 2, from[at + 1] <= x { at += 1 }
            return to[at] + (x - from[at]) * (to[at + 1] - to[at]) / (from[at + 1] - from[at])
        }
        let bent = varispeed(channels, count: Int(played[n - 1]), cutoff: min(1, 1 / (pitches.max() ?? 1))) { place($0, played, file) }
        let kicks = attacks.map { Int(place(Double($0), file, played)) }
        let back = { (t: Double) -> Double in
            let i = min(n - 2, max(0, Int((t - first) / step)))
            return played[i] + ((t - first) / step - Double(i)) * (played[i + 1] - played[i])
        }
        if let wide { return splice(bent, count: count, beats: kicks.filter { $0 > 0 }, rate: wide, source: back) }
        return wsola(bent, count: count, attacks: kicks, source: back)
    }

    /// Keeps the pitch over a wide change of tempo. A bass note swings slower
    /// than a grain of `wsola` lasts: moved that often, it wavers from 5 % on.
    /// Here the audio runs untouched but for a few cuts between two `beats`
    /// (source samples), where what goes on looks most like what was: a period
    /// or two of the bass more or less. Each beat falls on the curve to the
    /// sample, its attack whole.
    static func splice(_ channels: [DJSamples], count: Int, beats: [Int], rate: Double, source: (Double) -> Double) -> [DJSamples] {
        let n = channels[0].count, first = Int(source(0).rounded()), last = Int(source(Double(count)).rounded()), fade = Int(0.015 * rate) / 8 * 8
        // Half a beat at least from both ends.
        let apart = zip(beats, beats.dropFirst()).map { $1 - $0 }.sorted(), half = apart.isEmpty ? 0 : apart[apart.count / 2] / 2
        let marks = [first] + beats.filter { $0 > first + half && $0 < last - half } + [last]
        let places = marks.map { mark -> Int in
            var a = -1.0, b = Double(count) + 1
            while b - a > 0.1 { if source((a + b) / 2) < Double(mark) { a = (a + b) / 2 } else { b = (a + b) / 2 } }
            return Int(((a + b) / 2).rounded())
        }
        /// From the output sample `at` on, the source is `shift` further.
        var cuts: [(at: Int, shift: Int)] = [], shift = first
        for start in stride(from: 0, to: marks.count - 1, by: 8) {
            let end = min(marks.count - 1, start + 8)
            let ear = Ear(channels, from: marks[start] - Int(0.25 * rate), to: marks[end] + Int(0.25 * rate), fade: fade, rate: rate)
            for k in start..<end {
                let next = marks[k + 1] - places[k + 1]
                // Under half a millisecond, it can wait for the next beat.
                guard abs(next - shift) > Int(0.0005 * rate) else { continue }
                cuts += ear.cuts(from: places[k], to: places[k + 1], shift: shift, next: next) { source($0) - $0 }
                shift = next
            }
        }
        return channels.map { x in
            var y = DJSamples(zeros: count)
            x.withUnsafeBufferPointer { x in y.withUnsafeMutableBufferPointer { y in
                var at = 0, shift = first
                func copy(to end: Int) {
                    let from = max(at, -shift), to = min(end, n - shift)
                    if to > from { (y.baseAddress! + from).update(from: x.baseAddress! + from + shift, count: to - from) }
                    at = end
                }
                for cut in cuts where cut.at >= at && cut.at + fade <= count && cut.at + min(shift, cut.shift) >= 0 && cut.at + max(shift, cut.shift) + fade <= n {
                    copy(to: cut.at)
                    let a = x.baseAddress! + at + shift, b = x.baseAddress! + at + cut.shift
                    var ab: Float = 0, aa: Float = 0, bb: Float = 0
                    vDSP_dotpr(a, 1, b, 1, &ab, vDSP_Length(fade))
                    vDSP_svesq(a, 1, &aa, vDSP_Length(fade))
                    vDSP_svesq(b, 1, &bb, vDSP_Length(fade))
                    // As loud halfway as at both ends, however alike the two are.
                    let alike = max(0, min(1, ab / max(1e-9, (aa * bb).squareRoot())))
                    for i in 0..<fade {
                        let w = 0.5 - 0.5 * cos(Float.pi * (Float(i) + 0.5) / Float(fade)), v = 1 - w
                        y[at + i] = (v * a[i] + w * b[i]) / (v * v + w * w + 2 * v * w * alike).squareRoot()
                    }
                    at += fade
                    shift = cut.shift
                }
                copy(to: count)
            } }
            return y
        }
    }

    /// Some beats of a source as `splice` compares them.
    private struct Ear {
        /// The source sample at index 0.
        let start: Int
        let rate: Double, fade: Int
        /// The lows as they are, the rest louder: a hat cut in two is heard as much as a bass.
        let heard: [Float]
        /// The same, one sample in `step`.
        let small: [Float]
        let step: Int
        /// How much has struck above 2500 Hz up to each sample of `small`.
        let struck: [Float]

        init(_ channels: [DJSamples], from: Int, to: Int, fade: Int, rate: Double) {
            let a = max(0, min(from, channels[0].count)), b = max(a, min(to, channels[0].count))
            var mono = DJSamples(channels[0][a..<b])
            if channels.count > 1 { vDSP.add(mono, channels[1][a..<b], result: &mono) }
            let low = DJEffects.low(mono, cutoff: 300, rate: rate), body = DJEffects.low(mono, cutoff: 2500, rate: rate)
            let heard = zip(mono, low).map { $1 + 2.5 * ($0 - $1) }, smooth = DJEffects.low(heard, cutoff: 4500, rate: rate)
            let step = max(1, Int(rate / 11_000)), n = heard.count / step
            let tops = DJSamples(vDSP.subtract(mono, body)), hop = max(1, Int(rate / 1000)), m = heard.count / hop
            let level = (0..<m).map { log(DJEffects.energy(tops, $0 * hop, ($0 + 1) * hop) + 1e-7) }, loud = level.sorted().dropLast(m / 10).last ?? 0
            var sum: Float = 0
            let rises = (0..<m).map { k -> Float in
                if k >= 4, level[k] > loud - 3 { sum += max(0, level[k] - level[k - 4..<k].max()! - 0.7) }
                return sum
            }
            start = a
            self.rate = rate
            self.fade = fade
            self.heard = heard
            self.step = step
            small = (0..<n).map { smooth[$0 * step] }
            struck = (0..<n).map { rises.isEmpty ? 0 : rises[min(m - 1, $0 * step / hop)] }
        }

        /// The best cuts between two beats of the output, `shift` before them and
        /// `next` after: the cheapest way, never 10 ms off the curve `wanted`.
        func cuts(from a: Int, to b: Int, shift: Int, next: Int, wanted: (Double) -> Double) -> [(at: Int, shift: Int)] {
            // Offsets by steps of `unit`, places by steps of `grid`, all in samples of `small`.
            let unit = 4, grid = 64, reach = Int(0.010 * rate) / step, turn = (next - shift) / step, base = a + shift - start
            let lowest = min(0, turn) - reach, count = (abs(turn) + 2 * reach) / unit + 1, own = -lowest / unit
            let goal = min(count - 1, Int((Double(turn - lowest) / Double(unit)).rounded())), length = fade / step
            // The attack stays whole, and the next one.
            let opening = Int(0.025 * rate) / step, places = ((b - a - Int(0.008 * rate)) / step - length - opening) / grid
            let farthest = min(count - 1, Int(0.030 * rate) / step / unit), late = [(at: b - fade - Int(0.008 * rate), shift: next)]
            let from = base / step + opening + lowest, size = places * grid + count * unit + length
            guard places > 0, farthest > 0, base >= 0, from >= 0, from + size + farthest * unit < small.count else { return late }
            // For each offset between two pieces, how unlike they are, summed along the source.
            let unlike = (1...farthest).map { lag -> [Float] in
                var sum = [Float](repeating: 0, count: size + 1), apart = [Float](repeating: 0, count: size)
                small.withUnsafeBufferPointer { x in
                    vDSP_vsub(x.baseAddress! + from + lag * unit, 1, x.baseAddress! + from, 1, &apart, 1, vDSP_Length(size))
                }
                vDSP_vsq(apart, 1, &apart, 1, vDSP_Length(size))
                var total: Float = 0
                for i in 0..<size { total += apart[i]; sum[i + 1] = total }
                return sum
            }
            let usual = max(1e-9, vDSP.meanSquare(small[from..<from + size])) * Float(length), each: Float = 0.1, hat: Float = 0.15
            /// Going from one offset to another at a place: dear where it is heard, or where a hat would be lost or doubled.
            func price(_ place: Int, _ s: Int, _ t: Int) -> Float {
                let sum = unlike[abs(s - t) - 1], u = place * grid + min(s, t) * unit
                let middle = from + place * grid + length / 2
                return each + (sum[u + length] - sum[u]) / usual + hat * abs(struck[middle + s * unit] - struck[middle + t * unit])
            }
            let blocked = Float.greatestFiniteMagnitude / 4, back = (length + grid - 1) / grid
            var best = [[Float]](repeating: [Float](repeating: blocked, count: count), count: places + 1)
            best[0][own] = 0
            var priced = [Float](repeating: 0, count: count), strikes = priced
            for i in 1...places {
                best[i] = best[i - 1]
                let before = best[max(0, i - back)], middle = from + i * grid + length / 2
                for s in 0..<count { strikes[s] = struck[middle + s * unit] * hat }
                var scale = 1 / usual, one = each
                best[i].withUnsafeMutableBufferPointer { now in before.withUnsafeBufferPointer { before in strikes.withUnsafeBufferPointer { strikes in
                    for lag in 1...farthest {
                        let m = vDSP_Length(count - lag)
                        unlike[lag - 1].withUnsafeBufferPointer { sum in
                            let u = sum.baseAddress! + i * grid
                            vDSP_vsub(u, unit, u + length, unit, &priced, 1, m)
                        }
                        vDSP_vsmsa(priced, 1, &scale, &one, &priced, 1, m)
                        vDSP_vadd(priced, 1, strikes.baseAddress! + lag, 1, &priced, 1, m)
                        vDSP_vsub(strikes.baseAddress!, 1, priced, 1, &priced, 1, m)
                        // Up by `lag`, then down.
                        var sum = [Float](repeating: 0, count: Int(m))
                        vDSP_vadd(before.baseAddress!, 1, priced, 1, &sum, 1, m)
                        vDSP_vmin(sum, 1, now.baseAddress! + lag, 1, now.baseAddress! + lag, 1, m)
                        vDSP_vadd(before.baseAddress! + lag, 1, priced, 1, &sum, 1, m)
                        vDSP_vmin(sum, 1, now.baseAddress!, 1, now.baseAddress!, 1, m)
                    }
                } } }
                let ideal = (wanted(Double(a + (opening + i * grid + length / 2) * step)) - Double(shift)) / Double(step)
                for s in 0..<count {
                    let off = (Double(lowest + s * unit) - ideal) / Double(reach)
                    best[i][s] = abs(off) > 1 ? blocked : best[i][s] + Float(0.3 * off * off) / Float(places)
                }
            }
            guard best[places][goal] < blocked / 2 else { return late }
            // Back from the end, by the same prices.
            var found: [(at: Int, shift: Int)] = [], s = goal, i = places
            while i > 0 {
                let before = best[max(0, i - back)]
                let origin = (max(0, s - farthest)...min(count - 1, s + farthest)).filter { $0 != s && before[$0] < blocked / 2 }
                    .map { (from: $0, price: before[$0] + price(i, $0, s)) }.min { $0.price < $1.price }
                if let origin, origin.price < best[i - 1][s] {
                    found.append((a + (opening + i * grid) * step, shift + (lowest + s * unit) * step))
                    s = origin.from
                    i = max(0, i - back)
                } else { i -= 1 }
            }
            guard !found.isEmpty else { return late }
            found.reverse()
            found[found.count - 1].shift = next
            // To the sample, from what `small` told.
            func distance(_ at: Int, _ s: Int, _ t: Int) -> Float {
                let u = at - start + s, v = at - start + t
                guard min(u, v) >= 0, max(u, v) + fade <= heard.count else { return .infinity }
                return heard.withUnsafeBufferPointer { x in
                    var sum: Float = 0
                    vDSP_distancesq(x.baseAddress! + u, 1, x.baseAddress! + v, 1, &sum, vDSP_Length(fade))
                    return sum
                }
            }
            for j in found.indices.dropLast() {
                let (at, rough) = found[j], old = j > 0 ? found[j - 1].shift : shift, after = found[j + 1]
                var least = Float.infinity
                for shift in rough - 3 * step...rough + 3 * step {
                    let sum = distance(at, old, shift) + distance(after.at, shift, after.shift)
                    if sum < least { least = sum; found[j].shift = shift }
                }
            }
            return found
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

    /// The power of each band at each step: the filters cost the most, and serve with `click` and without.
    struct Bands {
        // Below 150 Hz, 150-600, 600-2000, 2000-6000: weight, and half a window in steps.
        fileprivate static let all = [(150.0, Float(0.6), 16), (600, 0.8, 10), (2000, 1, 8), (6000, 0.8, 8)]
        fileprivate let hop: Int
        fileprivate let energies: [[Float]]

        init(_ mono: DJSamples, rate: Double) {
            let hop = max(1, Int(rate / 2000)), n = mono.count / hop, bands = Self.all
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
            self.hop = hop
            self.energies = energies
        }
    }

    init(_ mono: DJSamples, rate: Double, click: Bool = false) { self.init(Bands(mono, rate: rate), click: click) }

    /// `click`: only the top of the kick, where distorted ones attack apart from their thump.
    init(_ heard: Bands, click: Bool) {
        let n = heard.energies[0].count
        hop = heard.hop
        var total = [Float](repeating: 0, count: n)
        for ((cutoff, weight, w), energy) in zip(Bands.all, heard.energies) {
            if click, cutoff <= 600 { continue }
            var sum = [Float](repeating: 0, count: n + 1)
            for k in 0..<n { sum[k + 1] = sum[k] + energy[k] }
            let loud = n == 0 ? 0 : Self.sorted(energy)[(n - 1) * 95 / 100]
            // A band that is hardly there says nothing.
            let floor = max(loud * 0.01, 1e-6) * Float(w)
            guard n > 2 * w else { continue }
            for k in w...(n - w) where k < n {
                let after = max(0, sum[k + w] - sum[k]), before = max(0, sum[k] - sum[k - w])
                total[k] += weight * max(0, log((after + floor) / (before + floor)))
            }
        }
        let sharp = n == 0 ? 1 : max(1, Self.sorted(total)[(n - 1) * 995 / 1000])
        rise = vDSP.divide(total, sharp)
    }

    private static func sorted(_ x: [Float]) -> [Float] {
        var x = x
        vDSP.sort(&x, sortOrder: .ascending)
        return x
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
