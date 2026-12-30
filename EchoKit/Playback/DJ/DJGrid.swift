import Accelerate
import Foundation

/// The beat of a whole track: one tempo, one phase, and how far to trust them.
struct DJGrid {
    var bpm: Double
    /// The first beat of the file, in seconds.
    var first: Double
    /// How far the kicks of each loud passage of 16 beats strike from it, in seconds.
    var offsets: [Double]
    /// Loud passages, those without a kick anywhere near the grid included.
    var passages: Int
    /// The share of the loud beats with a kick on the grid.
    var kicked: Double
    /// The share of the loud passages whose most kick-like moment is on it.
    var sections: Double
    /// Times the lows come back after a break: with a beat of the grid, and all.
    var agreeing: Int
    var returns: Int
    /// The file opens on a beat, as an exported track does.
    var opens: Bool

    var period: Double { 60 / bpm }
    /// The typical offset, and the worst that three passages in a row agree
    /// on: a clap or a crash hides the kick of one now and then.
    var spread: Double { offsets.isEmpty ? 1 : offsets.map { abs($0) }.median }
    var drift: Double {
        guard offsets.count >= 3 else { return offsets.map { abs($0) }.max() ?? 1 }
        return (0...(offsets.count - 3)).map { i in
            let three = offsets[i..<(i + 3)].sorted()
            return three[2] - three[0] < 0.003 ? abs(three[1]) : 0
        }.max() ?? 0
    }

    /// Why cuts made on this grid would not be safe, nil when they would.
    var refusal: String? {
        let placed = Double(offsets.count { abs($0) <= 0.004 }) / Double(max(1, passages))
        if spread > 0.003 { return String(format: "loose beat (%.1f ms)", spread * 1000) }
        if drift > 0.006 { return String(format: "the beat moves (%.1f ms)", drift * 1000) }
        if placed < 0.75 || kicked < 0.8 { return String(format: "kick off the beat (%.0f %% on it)", min(placed, kicked) * 100) }
        // On the beat, or on the off-beat? Three witnesses, two are enough,
        // or one without a doubt.
        let against = returns - agreeing
        if agreeing >= 2, agreeing > against { return nil }
        if against < 2, sections >= 0.9 || (sections >= 0.6 && (agreeing == 1 || opens)) || (agreeing == 1 && opens) { return nil }
        if opens, against <= agreeing, sections >= 0.3 { return nil }
        return String(format: "beat or off-beat? (%d of %d returns, %.0f %% of passages)", agreeing, returns, sections * 100)
    }
}

/// Finds the grid from the onsets of the kick: a rise of the lows and of the
/// body at once. The tempo comes from the whole file, the phase from the kicks
/// that come back after a break: an off-beat bass can be as loud as the kick,
/// but the beat restarts on the kick.
struct DJGridFinder {
    let e: DJEnvelopes
    /// Onsets of the lows and the body: 1 is a loud kick's.
    let low: [Float], mid: [Float]
    /// The kick's attack: body and highs at once. Its lows swell later, by a time of their own.
    let attack: [Float]
    /// Levels of the lows, the body and the highs, in dB, from 30 under their loud moments.
    let levels: [[Float]]
    /// The low end's level in its loud moments.
    let loud: Float
    private let strong: Float
    /// The audio under 600 Hz, one sample in two of `wave`, to compare passages.
    private let body: [Float]

    init(_ envelopes: DJEnvelopes) {
        e = envelopes
        low = Self.rise(e.bands[0], 6)
        mid = Self.rise(e.bands[1], 4)
        attack = vDSP.add(mid, vDSP.multiply(Float(0.7), Self.rise(e.bands[3], 3)))
        levels = [0, 1, 3].map { Self.level(envelopes.bands[$0]) }
        strong = 0.3 * attack.djPercentile(0.99)
        let under600 = DJLowPass(600, e.waveRate).both(e.wave)
        body = stride(from: 0, to: under600.count, by: 2).map { under600[$0] }
        loud = e.bands[0].djPercentile(0.95) + 1e-12
    }

    /// How fast the level climbs over 2 × `width` steps, from a floor 30 dB under the loud moments.
    static func rise(_ power: [Float], _ width: Int) -> [Float] {
        guard power.count > 4 * width else { return [Float](repeating: 0, count: power.count) }
        let level = level(power)
        let climb = vDSP.threshold(vDSP.subtract(level[(2 * width)...], level[..<(level.count - 2 * width)]), to: 0, with: .clampToThreshold)
        let pad = [Float](repeating: 0, count: width)
        let scaled = vDSP.divide(climb, climb.djPercentile(0.99) + 1e-6)
        return pad + vDSP.clip(scaled, to: 0...1.5) + pad
    }

    private static func level(_ power: [Float]) -> [Float] {
        vDSP.multiply(10, vForce.log10(vDSP.add(1e-3, vDSP.divide(power, power.djPercentile(0.98) + 1e-12))))
    }

    // MARK: Tempo

    /// Every tempo worth a try, the likeliest first: 126 can look like 189.
    func tempos() -> [Double] {
        let step = 10, small = vDSP.downsample(vDSP.add(multiplication: (mid, Float(0.7)), low), decimationFactor: step,
                                               filter: [Float](repeating: 0.1, count: step))
        let rate = e.rate / Double(step), block = Int(20 * rate)
        guard small.count > block else { return [] }
        let ramp = vDSP.ramp(withInitialValue: Float(0), increment: 1, count: block)
        // Magnitudes of 20 s blocks added up: a break that moves the phase cancels nothing.
        func score(_ bpm: Double) -> Double {
            let angle = vDSP.multiply(Float(2 * .pi * bpm / 60 / rate), ramp), c = vForce.cos(angle), s = vForce.sin(angle)
            return stride(from: 0, through: small.count - block, by: block / 2).reduce(0) { sum, k in
                let x = small[k..<(k + block)]
                return sum + Double(hypot(vDSP.dot(x, c), vDSP.dot(x, s)))
            }
        }
        let coarse = stride(from: 100.0, through: 200, by: 0.5).map { (bpm: $0, score: score($0)) }.sorted { $0.score > $1.score }
        var kept: [Double] = []
        for c in coarse where c.score > 0.55 * coarse[0].score && kept.count < 5 {
            if kept.allSatisfy({ abs($0 - c.bpm) > 4 }) { kept.append(c.bpm) }
        }
        return kept.map { rough in
            stride(from: rough - 0.6, through: rough + 0.6, by: 0.05).map { ($0, score($0)) }.max { $0.1 < $1.1 }!.0
        }
    }

    /// `x` averaged over the beats of `period` steps, loud lows counting most
    /// (a break's rumble says little).
    private func fold(_ x: [Float], _ period: Double, from: Int = 0, to: Int? = nil, weights: [Float]? = nil) -> [Float] {
        let bins = Int(period), end = to ?? x.count
        var sum = [Float](repeating: 0, count: bins), t = Double(from), all: Float = 0
        x.withUnsafeBufferPointer { p in
            while Int(t.rounded()) + bins <= end {
                let i = Int(t.rounded())
                var w = weights.map { $0[min($0.count - 1, i / Self.weightStep)] } ?? 1
                vDSP_vsma(p.baseAddress! + i, 1, &w, sum, 1, &sum, 1, vDSP_Length(bins))
                all += w
                t += period
            }
        }
        return vDSP.divide(sum, all + 1e-9)
    }

    private static let weightStep = 4000

    private func loudness() -> [Float] {
        stride(from: 0, to: e.count, by: Self.weightStep).map { a in
            let z = min(e.count, a + Self.weightStep)
            return pow(min(1.2, vDSP.mean(e.bands[0][a..<z]) / loud * 3), 2)
        }
    }

    /// The exact tempo near `rough`: the one whose folded onsets are sharpest,
    /// a whole or half number when it does about as well (music is made on a clock).
    private func exact(_ rough: Double, _ weights: [Float]) -> (bpm: Double, round: Bool) {
        func sharpness(_ bpm: Double) -> Float {
            let p = 60 / bpm * e.rate
            // Energy of the profile over its mean's.
            func one(_ x: [Float]) -> Float { let f = fold(x, p, weights: weights); return vDSP.meanSquare(f) / (pow(vDSP.mean(f), 2) + 1e-12) }
            return one(low) + 0.7 * one(mid)
        }
        func best(_ x: some Sequence<Double>) -> (bpm: Double, value: Float) { x.map { ($0, sharpness($0)) }.max { $0.1 < $1.1 }! }
        let near = best(stride(from: rough - 0.5, through: rough + 0.5, by: 0.02))
        let free = best(stride(from: near.bpm - 0.02, through: near.bpm + 0.02, by: 0.002))
        let halves = best(stride(from: ((rough - 0.8) * 2).rounded() / 2, through: ((rough + 0.8) * 2).rounded() / 2, by: 0.5))
        return halves.value > 0.93 * free.value ? (halves.bpm, true) : (free.bpm, false)
    }

    // MARK: Phase

    /// How much a kick starts at each step of the beat, in dB: the body and the
    /// highs jump, the lows, at their lowest, swell. A hat has no body, and
    /// an off-beat bass no attack.
    private func shape(_ period: Double, from: Int = 0, to: Int? = nil, weights: [Float]? = nil) -> [Float] {
        let f = levels.map { fold($0, period, from: from, to: to, weights: weights) }, n = f[0].count
        // Mean level from `a` to `b` steps after each step, around the beat.
        func mean(_ x: [Float], _ a: Int, _ b: Int) -> [Float] {
            let padded = x[(n - 60)...] + x + x[..<140]
            let slid = vDSP.convolve(padded, withKernel: [Float](repeating: 1 / Float(b - a), count: b - a))
            return Array(slid[(60 + a)..<(60 + a + n)])
        }
        func jump(_ x: [Float], _ after: Range<Int>, _ before: Range<Int>) -> [Float] {
            vDSP.clip(vDSP.subtract(mean(x, after.lowerBound, after.upperBound), mean(x, before.lowerBound, before.upperBound)), to: -15...15)
        }
        let body = jump(f[1], 2..<37, -40 ..< -4), highs = jump(f[2], 1..<16, -25 ..< -4), lows = jump(f[0], 15..<120, -25..<0)
        return vDSP.add(vDSP.add(body, lows), vDSP.multiply(Float(0.7), highs))
    }

    /// Where the lows come back after 14 beats or more without them, in
    /// steps. Found without a phase: this is what judges it.
    func returns(_ period: Double) -> [Double] {
        let quarter = period / 4, n = Int(Double(e.count) / quarter) - 4
        guard n > 160 else { return [] }
        // Level of the beat that starts on each quarter.
        let level = (0..<n).map { q in vDSP.mean(e.bands[0][Int(Double(q) * quarter)..<Int(Double(q + 4) * quarter)]) }
        let groove = level.djPercentile(0.8), on = level.map { $0 > groove * 0.126 }
        func beatsOn(_ from: Int, _ step: Int) -> Int { (0..<16).count { let q = from + $0 * step; return q >= 0 && q < n && on[q] } }
        var found: [Double] = [], q = 32
        while q < n - 64 {
            guard on[q], !on[q - 1], beatsOn(q, 4) >= 15, beatsOn(q - 4, -4) <= 2 else { q += 1; continue }
            let a = max(90, Int(Double(q - 1) * quarter)), z = min(e.count - 20, a + Int(period * 2.2))
            if let hit = (a..<z).first(where: { vDSP.mean(e.bands[0][$0..<($0 + 12)]) > groove * 0.5 }) {
                found.append(Double(hit))
                q += 64
            } else {
                q += 4
            }
        }
        return found
    }

    /// The centre of the strongest onset around a step, finer than a step.
    func onset(near t: Double, within reach: Double) -> Double? {
        let a = max(1, Int(t - reach)), z = min(attack.count - 2, Int(t + reach))
        guard z > a + 1 else { return nil }
        let p = a + Int(vDSP.indexOfMaximum(attack[a...z]).0)
        guard attack[p] > strong, p > a, p < z else { return nil }
        var sum = 0.0, weight = 0.0
        for q in max(0, p - 5)...min(attack.count - 1, p + 5) {
            sum += Double(attack[q]) * Double(q)
            weight += Double(attack[q])
        }
        return sum / weight
    }

    /// Where the kick is in the beat: how kick-like each place is, and the returns after a break.
    private func phase(_ period: Double, _ weights: [Float], _ returns: [Double]) -> Double {
        let k = shape(period, weights: weights), n = k.count
        // An exported track opens on a beat (YouTube takes 10 ms off its start).
        func total(_ i: Int) -> Float {
            k[i] + 4 * Float(returns.count { follows($0, Double(i), period) }) + (min(i, n - i) <= 15 ? 6 : 0)
        }
        return Double((0..<n).max { total($0) < total($1) } ?? 0)
    }

    /// Whether lows heard at `t` are those of a kick on the beat: they swell
    /// up to 90 ms after its attack (the off-beat is 170 ms away or more).
    private func follows(_ t: Double, _ beat: Double, _ period: Double) -> Bool {
        let late = (t + 25 - beat).truncatingRemainder(dividingBy: period)
        return (late < 0 ? late + period : late) < 115
    }

    // MARK: Fit

    /// The grid at about `rough` and how well it holds, nil without enough kicks on it.
    private func fit(_ rough: Double) -> (period: Double, first: Double, score: Double, returns: [Double])? {
        let weights = loudness(), (bpm, round) = exact(rough, weights)
        var period = 60 / bpm * e.rate
        let back = returns(period)
        var t0 = phase(period, weights, back)
        var points: [(n: Double, t: Double)] = []
        for reach in [30.0, 20, 12, 10] {
            points = stride(from: 0.0, to: (Double(e.count) - t0) / period, by: 1).compactMap { n in
                onset(near: t0 + n * period, within: reach).map { (n, $0) }
            }
            guard points.count > 16 else { return nil }
            // Straight line, far points counting little (a clap, a fill).
            for _ in 0..<10 {
                var w = 0.0, wn = 0.0, wr = 0.0, wnn = 0.0, wnr = 0.0
                for p in points {
                    let r = p.t - t0 - p.n * period, k = 1 / (1 + (r / 3) * (r / 3))
                    w += k; wn += k * p.n; wr += k * r; wnn += k * p.n * p.n; wnr += k * p.n * r
                }
                if round { t0 += wr / w; continue }
                let d = w * wnn - wn * wn
                guard d > 1e-9 else { break }
                let slope = (w * wnr - wn * wr) / d
                period += slope
                t0 += (wr - slope * wn) / w
            }
        }
        t0.formTruncatingRemainder(dividingBy: period)
        let spread = points.map { abs($0.t - t0 - $0.n * period) }.sorted()
        return (period, t0, Double(points.count) / (Double(e.count) / period) / max(0.5, spread[spread.count / 2]) * (1 + 4 * repeats(period)), back)
    }

    // MARK: Attacks

    /// A passage of 16 beats: its middle beat, how far from the grid its kick strikes, in steps.
    struct Passage {
        var beat: Double
        var offset: Double
    }

    /// Lays the grid on the attacks themselves, heard at full rate, eight
    /// beats at a time: what differs from one beat to the next fades out.
    private func refine(_ period: Double, _ t0: Double, _ back: [Double], _ source: DJAudioSource) -> DJGrid? {
        var period = period, t0 = t0, passages: [Passage] = []
        let groove = beatLevels(period, t0).djPercentile(0.8)
        for reach in [22.0, 12] {
            let level = beatLevels(period, t0)
            passages = stride(from: 0, to: level.count - 15, by: 16).filter { vDSP.mean(level[$0..<($0 + 16)]) > groove * 0.3 }.compactMap { s in
                let times = (4..<12).map { (t0 + Double(s + $0) * period) / e.rate }
                return DJAttack.offset(source, times, reach: reach / e.rate).map { Passage(beat: Double(s) + 8, offset: $0 * e.rate) }
            }
            guard passages.count >= 3 else { return nil }
            let middle = passages.map(\.offset).median
            // The slope between all pairs, the odd passage weighing nothing.
            let far = passages.last!.beat - passages.first!.beat
            var slopes: [Double] = []
            for (i, a) in passages.enumerated() { for b in passages[(i + 1)...] where b.beat - a.beat >= far / 3 { slopes.append((b.offset - a.offset) / (b.beat - a.beat)) } }
            let half = (60 * e.rate / period * 2).rounded() / 2
            if abs(60 * e.rate / period - half) > 1e-6, !slopes.isEmpty {
                let center = passages.map(\.beat).median, exact = period + slopes.median, whole = 60 * e.rate / half
                // Music is made on a clock: a whole or half tempo when it moves the ends by under 4 ms.
                let next = abs(whole - exact) * far / 2 < 4 ? whole : exact
                t0 += middle + center * (period - next)
                period = next
            } else {
                t0 += middle
            }
        }
        t0.formTruncatingRemainder(dividingBy: period)
        if t0 < 0 { t0 += period }
        // A beat the file cuts into by a few milliseconds is still its first.
        if period - t0 < 15 { t0 -= period }
        return judge(period, t0, back, source)
    }

    /// Level of the lows in each beat.
    private func beatLevels(_ period: Double, _ t0: Double) -> [Float] {
        (0..<max(0, Int((Double(e.count) - t0) / period))).map { n in
            let a = max(0, Int(t0 + Double(n) * period))
            return vDSP.mean(e.bands[0][a..<min(e.count, a + Int(period))])
        }
    }

    private func judge(_ period: Double, _ t0: Double, _ back: [Double], _ source: DJAudioSource) -> DJGrid {
        let level = beatLevels(period, t0), groove = level.djPercentile(0.8)
        let loudBeats = level.indices.filter { level[$0] > groove * 0.25 }
        let kicks = loudBeats.count { onset(near: t0 + Double($0) * period, within: 12) != nil }
        var offsets: [Double] = [], right = 0, passages = 0
        for s in stride(from: 0, to: level.count - 15, by: 16) where vDSP.mean(level[s..<(s + 16)]) > groove * 0.3 {
            passages += 1
            if let o = DJAttack.offset(source, (4..<12).map { (t0 + Double(s + $0) * period) / e.rate }, reach: 0.03) { offsets.append(o) }
            let a = max(0, Int(t0 + Double(s) * period)), k = shape(period, from: a, to: min(e.count, a + Int(16.5 * period)))
            let top = Int(vDSP.indexOfMaximum(k).0)
            // The body can come up to 50 ms after the click.
            if top <= 50 || k.count - top <= 15 { right += 1 }
        }
        // To the millionth: 160, not 159.99999999999997.
        return DJGrid(bpm: (60 * e.rate / period * 1e6).rounded() / 1e6, first: t0 / e.rate, offsets: offsets, passages: passages, kicked: Double(kicks) / Double(max(1, loudBeats.count)),
                      sections: Double(right) / Double(max(1, passages)), agreeing: back.count { follows($0, t0, period) },
                      returns: back.count, opens: t0 < 5)
    }

    /// The share of 8-beat passages whose very waveform comes back 64 beats
    /// later: at a wrong tempo, nothing does.
    private func repeats(_ period: Double) -> Double {
        let x = body, rate = e.waveRate / 2, p = period / e.rate * rate, n = Int(8 * p), reach = Int(0.03 * rate)
        var tried = 0, same = 0
        for a in stride(from: reach, to: x.count - Int(72 * p) - 2 * reach - 2, by: max(1, Int(32 * p))) {
            let b = a + Int((64 * p).rounded()) - reach
            let one = Array(x[a..<(a + n)]), two = Array(x[b..<(b + n + 2 * reach)]), power = vDSP.sumOfSquares(one)
            let match = vDSP.correlate(two, withKernel: one), at = Int(vDSP.indexOfMaximum(match).0)
            tried += 1
            if match[at] > 0.8 * (power * vDSP.sumOfSquares(two[at..<(at + n)])).squareRoot(), power > 0 { same += 1 }
        }
        return Double(same) / Double(max(1, tried))
    }

    /// The best grid of all tempos, nil without a steady beat.
    func grid(_ source: DJAudioSource) throws -> DJGrid? {
        var best: (period: Double, first: Double, score: Double, returns: [Double])?
        for tempo in tempos() {
            try Task.checkCancellation()
            if let f = fit(tempo), f.score > best?.score ?? 0 { best = f }
        }
        guard let best else { return nil }
        // A free tempo a hair from a whole or half one is that one, if it holds as well.
        let half = 60 * e.rate / ((60 * e.rate / best.period * 2).rounded() / 2), center = Double(e.count) / best.period / 2
        let free = refine(best.period, best.first, best.returns, source)
        guard abs(half - best.period) > 1e-9, abs(half - best.period) * center < 12 else { return free }
        let whole = refine(half, best.first + center * (best.period - half), best.returns, source)
        guard let whole, let free else { return whole ?? free }
        return whole.spread <= free.spread + 0.0005 ? whole : free
    }
}

/// The very start of a kick: the click above 600 Hz that opens it.
enum DJAttack {
    /// How far after `times` (all the same kick, on average) the click falls,
    /// within `reach`, in seconds; nil when nothing jumps there.
    static func offset(_ source: DJAudioSource, _ times: [Double], reach: Double) -> Double? {
        let fs = source.rate, step = max(1, Int(fs / 4000)), before = Int(0.012 * fs), after = Int(0.003 * fs), margin = Int(0.01 * fs)
        let half = Int(reach * fs), count = 2 * half + before + after + 2 * margin, filter = DJLowPass(600, fs)
        var sum = [Float](repeating: 0, count: count)
        for t in times {
            let x = source.samples(from: Int((t * fs).rounded()) - half - before - margin, count: count)
            let power = vDSP.square(vDSP.subtract(x, filter.both(x))), all = vDSP.mean(power)
            if all > 1e-10 { sum = vDSP.add(sum, vDSP.divide(power, all)) }
        }
        let total = vDSP.integrate(sum, using: .runningSum)
        var best = (value: Float(0), at: 0)
        for u in stride(from: margin + before, to: margin + before + 2 * half, by: step) {
            let rise = (total[u + after] - total[u]) / Float(after), rest = (total[u] - total[u - before]) / Float(before)
            let value = log10((rise + 1e-3) / (rest + 1e-3)) * rise.squareRoot()
            if value > best.value { best = (value, u) }
        }
        return best.value > 0.3 ? Double(best.at - margin - before - half) / fs : nil
    }
}

extension [Double] {
    var median: Double { isEmpty ? 0 : sorted()[count / 2] }
}
