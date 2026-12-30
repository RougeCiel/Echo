import Accelerate
import Foundation

/// The beat of a whole track: one tempo, one phase, and how far to trust them.
struct DJGrid {
    var bpm: Double
    /// The first beat of the file, in seconds.
    var first: Double
    /// Where the beats strike when the tempo sways, empty when it does not.
    var anchors: [DJAnchor] = []
    /// How far the kick strikes from the grid, in seconds, in each passage of
    /// 8 beats where it is clear. A blurred one says nothing of the beat.
    var offsets: [Double]
    /// Passages of 8 beats, blurred ones included.
    var passages: Int
    /// Those whose kick keeps the same wave from beat to beat.
    var alike: Int
    /// Its tempo changes at once: two tracks in one, or an edit.
    var jumps = false
    /// The share of the loud beats with a kick on the grid.
    var kicked: Double
    /// The share of the loud passages whose most kick-like moment is on it.
    var sections: Double
    /// Times the lows come back after a break: with a beat of the grid, and all.
    var agreeing: Int
    var returns: Int
    /// The file opens on a beat, as an exported track does.
    var opens: Bool
    /// How much further the lows fall just after the beat than after the
    /// off-beat, in dB: a kick starts high while the bass is ducked for it.
    var dip: Double

    var period: Double { 60 / bpm }
    /// The typical offset.
    var spread: Double { offsets.isEmpty ? 1 : offsets.map { abs($0) }.median }

    func time(_ beat: Double) -> Double { anchors.time(ofBeat: beat, first: first, beat: period) }
    func beat(at time: Double) -> Double { anchors.beat(at: time, first: first, beat: period) }

    /// Why cuts made on this grid would not be safe, nil when they would.
    var refusal: String? {
        if offsets.count < 8 || offsets.count * 6 < passages || alike < 4 { return "no clear kick (\(offsets.count) of \(passages) passages, \(alike) alike)" }
        // A clock falls right from end to end; here and there a layer strikes some milliseconds before the kick.
        // A last part at another tempo is left aside: no beat of it has a kick, so no cue lands there.
        let placed = Double(offsets.count { abs($0) <= 0.003 }) / Double(offsets.count)
        if jumps { return "the tempo jumps" }
        if spread > 0.003 { return String(format: "loose beat (%.1f ms)", spread * 1000) }
        if placed < 2.0 / 3 { return String(format: "the beat moves (%.0f %% on it)", placed * 100) }
        if kicked < 0.8 { return String(format: "kick off the beat (%.0f %% on it)", kicked * 100) }
        // On the beat, or on the off-beat? The lows say it best, then three
        // witnesses: two are enough, or one without a doubt.
        let against = returns - agreeing
        if agreeing >= 2, agreeing > against { return nil }
        if dip < -3 { return String(format: "beat or off-beat? (lows %.1f dB)", dip) }
        if dip > 4, against <= agreeing + 1 { return nil }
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
    let low: DJSamples, mid: DJSamples
    /// The kick's attack: body and highs at once. Its lows swell later, by a time of their own.
    let attack: DJSamples
    /// Levels of the lows, the body and the highs, in dB, from 30 under their loud moments.
    let levels: [DJSamples]
    /// The low end's level in its loud moments.
    let loud: Float
    private let strong: Float
    /// The audio under 600 Hz, one sample in two of `wave`, to compare passages.
    private let body: DJSamples

    init(_ envelopes: DJEnvelopes) {
        e = envelopes
        low = Self.rise(e.bands[0], 6)
        let bodies = Self.rise(e.bands[1], 4)
        mid = bodies
        var sharp = Self.rise(e.bands[3], 3), share: Float = 0.7
        sharp.withUnsafeMutableBufferPointer { x in
            bodies.withUnsafeBufferPointer { if let p = $0.baseAddress { vDSP_vsma(x.baseAddress!, 1, &share, p, 1, x.baseAddress!, 1, vDSP_Length(x.count)) } }
        }
        attack = sharp
        levels = [0, 1, 3].map { Self.level(envelopes.bands[$0]) }
        strong = 0.3 * attack.djPercentile(0.99)
        var under600 = e.wave
        let filter = DJLowPass(600, e.waveRate)
        under600.withUnsafeMutableBufferPointer { x in if let p = x.baseAddress { filter.both(p, x.count) } }
        var half = DJSamples(zeros: (under600.count + 1) / 2)
        half.withUnsafeMutableBufferPointer { y in under600.withUnsafeBufferPointer { x in for i in y.indices { y[i] = x[2 * i] } } }
        body = half
        loud = e.bands[0].djPercentile(0.95) + 1e-12
    }

    /// How fast the level climbs over 2 × `width` steps, from a floor 30 dB under the loud moments.
    static func rise(_ power: DJSamples, _ width: Int) -> DJSamples {
        var climb = DJSamples(zeros: power.count)
        let n = power.count - 2 * width
        guard n > 2 * width else { return climb }
        let level = level(power)
        // Its loud moments, counted without the edges.
        var inner = DJSamples(zeros: n)
        inner.withUnsafeMutableBufferPointer { y in
            level.withUnsafeBufferPointer { vDSP_vsub($0.baseAddress!, 1, $0.baseAddress! + 2 * width, 1, y.baseAddress!, 1, vDSP_Length(n)) }
            var zero: Float = 0
            vDSP_vthr(y.baseAddress!, 1, &zero, y.baseAddress!, 1, vDSP_Length(n))
        }
        var scale = inner.djPercentile(0.99) + 1e-6, none: Float = 0, most: Float = 1.5
        climb.withUnsafeMutableBufferPointer { y in
            let to = y.baseAddress! + width
            inner.withUnsafeBufferPointer { vDSP_vsdiv($0.baseAddress!, 1, &scale, to, 1, vDSP_Length(n)) }
            vDSP_vclip(to, 1, &none, &most, to, 1, vDSP_Length(n))
        }
        return climb
    }

    private static func level(_ power: DJSamples) -> DJSamples {
        var y = power, loud = power.djPercentile(0.98) + 1e-12, floor: Float = 1e-3, ten: Float = 10, count = Int32(power.count)
        y.withUnsafeMutableBufferPointer { y in
            guard let p = y.baseAddress else { return }
            let n = vDSP_Length(y.count)
            vDSP_vsdiv(p, 1, &loud, p, 1, n)
            vDSP_vsadd(p, 1, &floor, p, 1, n)
            vvlog10f(p, p, &count)
            vDSP_vsmul(p, 1, &ten, p, 1, n)
        }
        return y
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
    private func fold(_ x: DJSamples, _ period: Double, from: Int = 0, to: Int? = nil, weights: [Float]? = nil) -> [Float] {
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
            func one(_ x: DJSamples) -> Float { let f = fold(x, p, weights: weights); return vDSP.meanSquare(f) / (pow(vDSP.mean(f), 2) + 1e-12) }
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

    /// A passage of 8 beats: its middle beat, how far from the grid its kick strikes, in steps.
    struct Passage {
        var beat: Double
        var offset: Double
        /// The kick stands alone there: nothing else says as much of where the beat is.
        var clear: Bool
    }

    /// Beat 0 is the file's first, even when it cuts into it by a few milliseconds.
    private func opening(_ t0: Double, _ period: Double) -> Double {
        var t = t0.truncatingRemainder(dividingBy: period)
        if t < 0 { t += period }
        return period - t < 15 ? t - period : t
    }

    /// What the attacks say `every` so many beats, laid over each other: what
    /// differs from one beat to the next fades out.
    private func passages(_ period: Double, _ t0: Double, every: Int, reach: Double, louder: Float = 0) -> [Passage] {
        let level = beatLevels(period, t0), least = level.djPercentile(0.8) * louder
        return stride(from: 0, to: level.count - every + 1, by: every).compactMap { s in
            guard louder == 0 || vDSP.mean(level[s..<(s + every)]) > least else { return nil }
            let first = s + (every - 8) / 2, times = (first..<(first + 8)).map { (t0 + Double($0) * period) / e.rate }
            return DJAttack.strike(e, times, reach: reach / e.rate).map {
                Passage(beat: Double(first) + 3.5, offset: $0.offset * e.rate, clear: $0.clear)
            }
        }
    }

    /// Lays the grid on the attacks themselves.
    private func refine(_ period: Double, _ t0: Double, _ back: [Double]) -> DJGrid? {
        var period = period, t0 = t0
        for reach in [22.0, 12] {
            let all = passages(period, t0, every: 16, reach: reach, louder: 0.3), sure = all.filter(\.clear), heard = sure.count >= 6 ? sure : all
            guard heard.count >= 3 else { return nil }
            let middle = heard.map(\.offset).median
            // The slope between all pairs, the odd passage weighing nothing.
            let far = heard.last!.beat - heard.first!.beat
            var slopes: [Double] = []
            for (i, a) in heard.enumerated() { for b in heard[(i + 1)...] where b.beat - a.beat >= far / 3 { slopes.append((b.offset - a.offset) / (b.beat - a.beat)) } }
            let half = (60 * e.rate / period * 2).rounded() / 2
            if abs(60 * e.rate / period - half) > 1e-6, !slopes.isEmpty {
                let center = heard.map(\.beat).median, exact = period + slopes.median, whole = 60 * e.rate / half
                // Music is made on a clock: a whole or half tempo when it moves the ends by under 4 ms.
                let next = abs(whole - exact) * far / 2 < 4 ? whole : exact
                t0 += middle + center * (period - next)
                period = next
            } else {
                t0 += middle
            }
        }
        return judge(period, opening(t0, period), back)
    }

    /// Level of the lows in each beat.
    private func beatLevels(_ period: Double, _ t0: Double) -> [Float] {
        (0..<max(0, Int((Double(e.count) - t0) / period))).map { n in
            let a = max(0, Int(t0 + Double(n) * period))
            return vDSP.mean(e.bands[0][a..<min(e.count, a + Int(period))])
        }
    }

    private func judge(_ period: Double, _ start: Double, _ back: [Double]) -> DJGrid {
        var t0 = start, heard = passages(period, t0, every: 8, reach: 60), sure = heard.filter(\.clear)
        // The kicks all strike at the same place beside the grid: it was laid on something else.
        let usual = sure.map(\.offset).median
        if sure.count >= 8, abs(usual) > 2.5, sure.count(where: { abs($0.offset - usual) < 2.5 }) * 4 >= sure.count * 3 {
            t0 = opening(t0 + usual, period)
            heard = passages(period, t0, every: 8, reach: 60)
        }
        var agreeing = back.count { follows($0, t0, period) }, dip = dip(period, t0)
        if dip < -5, agreeing < 2 {
            // On the off-beat, if the kicks are as clear half a beat away.
            let other = opening(t0 + period / 2, period), there = passages(period, other, every: 8, reach: 60)
            if there.count(where: \.clear) * 4 >= heard.count(where: \.clear) * 3 {
                t0 = other
                heard = there
                dip = -dip
                agreeing = back.count { follows($0, t0, period) }
            }
        }
        sure = heard.filter(\.clear)
        let waves = waves(period, t0), anchors = sways(sure, waves) ? anchors(sure, period, t0) : []
        let jumps = zip(anchors, anchors.dropFirst()).contains {
            abs(($1.time - $0.time) * e.rate / ($1.beat - $0.beat) - period) > 0.0025 * period
        }
        func place(_ beat: Double) -> Double { anchors.time(ofBeat: beat, first: t0 / e.rate, beat: period / e.rate) * e.rate }
        let offsets = sure.map { passage in
            guard !anchors.isEmpty else { return passage.offset }
            let times = (0..<8).map { place(passage.beat - 3.5 + Double($0)) / e.rate }
            return (DJAttack.offset(e, times, reach: 0.02) ?? 0.02) * e.rate
        }

        let level = beatLevels(period, t0), groove = level.djPercentile(0.8)
        let loudBeats = level.indices.filter { level[$0] > groove * 0.25 }
        let kicks = loudBeats.count { onset(near: place(Double($0)), within: 12) != nil }
        var right = 0, loudPassages = 0
        for s in stride(from: 0, to: level.count - 15, by: 16) where vDSP.mean(level[s..<(s + 16)]) > groove * 0.3 {
            loudPassages += 1
            let a = max(0, Int(place(Double(s)))), k = shape(period, from: a, to: min(e.count, a + Int(16.5 * period)))
            let top = Int(vDSP.indexOfMaximum(k).0)
            // The body can come up to 50 ms after the click.
            if top <= 50 || k.count - top <= 15 { right += 1 }
        }
        // To the millionth: 160, not 159.99999999999997.
        return DJGrid(bpm: (60 * e.rate / period * 1e6).rounded() / 1e6, first: t0 / e.rate, anchors: anchors, offsets: offsets.map { $0 / e.rate },
                      passages: heard.count, alike: waves.count, jumps: jumps,
                      kicked: Double(kicks) / Double(max(1, loudBeats.count)), sections: Double(right) / Double(max(1, loudPassages)),
                      agreeing: agreeing, returns: back.count, opens: t0 < 5, dip: dip)
    }

    /// The lowest the bass goes within a tenth of a second of the off-beat, over the same after the beat, in dB.
    private func dip(_ period: Double, _ t0: Double) -> Double {
        // Below 90 Hz, steeper than the lows of the bands: the kick's own start must not fill the hole.
        let every = 4, rate = e.waveRate / 2 / Double(every) / e.rate, filter = DJLowPass(90, e.waveRate / 2)
        var deep = body
        let level = beatLevels(period, t0), least = level.djPercentile(0.8) * 0.4, bins = Int(period * rate), n = deep.count / every
        guard bins > 60, n > bins else { return 0 }
        var lows = [Float](repeating: 0, count: bins)
        deep.withUnsafeMutableBufferPointer { x in
            let p = x.baseAddress!
            for _ in 0..<2 { filter.both(p, x.count) }
            vDSP_vsq(p, 1, p, 1, vDSP_Length(x.count))
            for (beat, own) in level.enumerated() where own > least {
                let a = Int(((t0 + Double(beat) * period) * rate).rounded())
                guard a >= 0, a + bins <= n else { continue }
                for i in 0..<bins { for k in 0..<every { lows[i] += p[(a + i) * every + k] } }
            }
        }
        let width = max(1, Int(25 * rate)), last = Int(85 * rate)
        func lowest(_ from: Int) -> Float { (from...(from + last)).map { a in (a..<(a + width)).reduce(0) { $0 + lows[$1 % bins] } }.min() ?? 0 }
        return Double(10 * log10((lowest(bins / 2) + 1e-9) / (lowest(0) + 1e-9)))
    }

    // MARK: Sway

    /// Where the kick's own wave falls in each passage of 8 beats against the
    /// others, in steps by first beat, where it is the same from beat to beat.
    /// The attack moves when a layer comes in, the wave only with the beat.
    private func waves(_ period: Double, _ t0: Double) -> [Double: Double] {
        let rate = e.waveRate / 2 / e.rate, before = Int(30 * rate), length = Int(200 * rate), reach = Int(25 * rate), whole = length + 2 * reach
        guard body.count > whole else { return [:] }
        var found: [(beat: Double, wave: [Float])] = []
        for s in stride(from: 0, to: Int((Double(e.count) - t0) / period) - 7, by: 8) {
            var sum = [Float](repeating: 0, count: whole), power: Float = 0
            for n in s..<(s + 8) {
                let a = Int(((t0 + Double(n) * period) * rate).rounded()) - before - reach
                guard a >= 0, a + whole <= body.count else { continue }
                body.withUnsafeBufferPointer { x in
                    var own: Float = 0
                    vDSP_vadd(sum, 1, x.baseAddress! + a, 1, &sum, 1, vDSP_Length(whole))
                    vDSP_svesq(x.baseAddress! + a + reach, 1, &own, vDSP_Length(length))
                    power += own
                }
            }
            if vDSP.sumOfSquares(sum[reach..<(reach + length)]) > 4 * power, power > 1e-4 { found.append((Double(s) + 3.5, sum)) }
        }
        func likeness(_ x: ArraySlice<Float>, _ y: ArraySlice<Float>) -> Float {
            vDSP.dot(x, y) / ((vDSP.sumOfSquares(x) * vDSP.sumOfSquares(y)).squareRoot() + 1e-9)
        }
        let middles = found.map { $0.wave[reach..<(reach + length)] }
        guard let usual = middles.max(by: { a, b in
            middles.reduce(0) { $0 + max(0, likeness(a, $1)) } < middles.reduce(0) { $0 + max(0, likeness(b, $1)) }
        }) else { return [:] }
        var lags: [Double: Double] = [:]
        for (beat, wave) in found {
            let match = (0...(2 * reach)).map { likeness(usual, wave[$0..<($0 + length)]) }, top = Int(vDSP.indexOfMaximum(match).0)
            guard match[top] > 0.8, top > 0, top < 2 * reach else { continue }
            let bend = match[top - 1] - 2 * match[top] + match[top + 1]
            lags[beat] = (Double(top - reach) + (bend < 0 ? Double(0.5 * (match[top - 1] - match[top + 1]) / bend) : 0)) / rate
        }
        return lags
    }

    /// Whether the beat really comes and goes: attacks and waves must move together.
    private func sways(_ sure: [Passage], _ waves: [Double: Double]) -> Bool {
        let both = sure.compactMap { p in waves[p.beat].map { (attack: p.offset, wave: $0) } }
        let attack = both.map(\.attack).median, wave = both.map(\.wave).median
        let away = both.filter { abs($0.wave - wave) > 2 }
        return away.count >= 4 && away.count { abs($0.wave - wave - $0.attack + attack) < 1.6 } * 5 >= away.count * 3
    }

    /// The beats of a tempo that sways: each clear passage, the middle
    /// one of three when they follow each other: past a break, the tempo has moved on.
    private func anchors(_ sure: [Passage], _ period: Double, _ t0: Double) -> [DJAnchor] {
        func smooth(_ found: [(anchor: DJAnchor, off: Double)]) -> [DJAnchor] {
            found.indices.map { i in
                let near = found[max(0, i - 1)...min(found.count - 1, i + 1)].filter { abs($0.anchor.beat - found[i].anchor.beat) <= 16 }.map(\.off)
                return DJAnchor(beat: found[i].anchor.beat, time: found[i].anchor.time + (near.count == 3 ? near.median : found[i].off))
            }
        }
        var line = smooth(sure.map { (DJAnchor(beat: $0.beat, time: (t0 + $0.beat * period) / e.rate), $0.offset / e.rate) })
        /// How long a beat lasts around an anchor, by its neighbours on this side of a break.
        func beat(_ i: Int) -> Double {
            let a = i > 0 && line[i].beat - line[i - 1].beat <= 16 ? line[i - 1] : line[i]
            let b = i + 1 < line.count && line[i + 1].beat - line[i].beat <= 16 ? line[i + 1] : line[i]
            return b.beat > a.beat ? (b.time - a.time) / (b.beat - a.beat) : period / e.rate
        }
        // Laid over each other at the usual tempo, 8 kicks that drift are heard
        // at the earliest of them: again, along the beats just found.
        for _ in 0..<2 {
            line = smooth(line.indices.map { i in
                let step = beat(i), times = (0..<8).map { line[i].time + (Double($0) - 3.5) * step }
                return (line[i], DJAttack.offset(e, times, reach: 0.02) ?? 0)
            })
        }
        // Up to the very edge of a break: that is where a drop falls.
        return line.indices.flatMap { i -> [DJAnchor] in
            let step = beat(i), at = line[i]
            var out = [at]
            if i == 0 || at.beat - line[i - 1].beat > 16 { out.insert(DJAnchor(beat: at.beat - 3.5, time: at.time - 3.5 * step), at: 0) }
            if i + 1 == line.count || line[i + 1].beat - at.beat > 16 { out.append(DJAnchor(beat: at.beat + 3.5, time: at.time + 3.5 * step)) }
            return out
        }
    }

    /// The share of 8-beat passages whose very waveform comes back 64 beats
    /// later: at a wrong tempo, nothing does.
    private func repeats(_ period: Double) -> Double {
        let x = body, rate = e.waveRate / 2, p = period / e.rate * rate, n = Int(8 * p), reach = Int(0.03 * rate)
        var tried = 0, same = 0
        for a in stride(from: reach, to: x.count - Int(72 * p) - 2 * reach - 2, by: max(1, Int(32 * p))) {
            let b = a + Int((64 * p).rounded()) - reach
            let one = [Float](x[a..<(a + n)]), two = [Float](x[b..<(b + n + 2 * reach)]), power = vDSP.sumOfSquares(one)
            let match = vDSP.correlate(two, withKernel: one), at = Int(vDSP.indexOfMaximum(match).0)
            tried += 1
            if match[at] > 0.8 * (power * vDSP.sumOfSquares(two[at..<(at + n)])).squareRoot(), power > 0 { same += 1 }
        }
        return Double(same) / Double(max(1, tried))
    }

    /// The best grid of all tempos, nil without a steady beat.
    func grid() throws -> DJGrid? {
        var best: (period: Double, first: Double, score: Double, returns: [Double])?
        for tempo in tempos() {
            try Task.checkCancellation()
            if let f = fit(tempo), f.score > best?.score ?? 0 { best = f }
        }
        guard let best else { return nil }
        // A free tempo a hair from a whole or half one is that one, if it holds as well.
        let half = 60 * e.rate / ((60 * e.rate / best.period * 2).rounded() / 2), center = Double(e.count) / best.period / 2
        let free = refine(best.period, best.first, best.returns)
        guard abs(half - best.period) > 1e-9, abs(half - best.period) * center < 12 else { return free }
        let whole = refine(half, best.first + center * (best.period - half), best.returns)
        guard let whole, let free else { return whole ?? free }
        return whole.spread <= free.spread + 0.0005 ? whole : free
    }
}

/// The very start of a kick: the click above 600 Hz that opens it.
enum DJAttack {
    /// How far after `times` (all the same kick, on average) the click falls,
    /// within `reach`, in seconds; nil when nothing jumps there.
    static func offset(_ e: DJEnvelopes, _ times: [Double], reach: Double) -> Double? { strike(e, times, reach: reach)?.offset }

    /// The same, and whether it is a sharp attack with no other like it.
    static func strike(_ e: DJEnvelopes, _ times: [Double], reach: Double) -> (offset: Double, clear: Bool)? {
        let rate = e.clickRate, before = Int(0.012 * rate), after = max(1, Int(0.003 * rate)), half = Int(reach * rate), count = 2 * half + before + after
        var sum = [Float](repeating: 0, count: count)
        e.click.withUnsafeBufferPointer { x in
            for t in times {
                let from = Int((t * rate).rounded()) - half - before, a = max(0, from), z = min(x.count, from + count)
                guard z > a else { continue }
                var all: Float = 0
                vDSP_meanv(x.baseAddress! + a, 1, &all, vDSP_Length(z - a))
                guard all > 1e-10 else { continue }
                var share = 1 / all
                sum.withUnsafeMutableBufferPointer { vDSP_vsma(x.baseAddress! + a, 1, &share, $0.baseAddress! + a - from, 1, $0.baseAddress! + a - from, 1, vDSP_Length(z - a)) }
            }
        }
        var total: [Float] = [0]
        total.reserveCapacity(count + 1)
        for v in sum { total.append(total[total.count - 1] + v) }
        let values = (before..<(before + 2 * half)).map { u -> Float in
            let rise = (total[u + after] - total[u]) / Float(after), rest = (total[u] - total[u - before]) / Float(before)
            return log10((rise + 1e-3) / (rest + 1e-3)) * rise.squareRoot()
        }
        guard let top = values.indices.max(by: { values[$0] < values[$1] }), values[top] > 0.3 else { return nil }
        let apart = Int(0.008 * rate), rival = values.indices.lazy.filter { abs($0 - top) > apart }.map { values[$0] }.max() ?? 0
        return (Double(top - half) / rate, values[top] > 1.5 && rival < 0.6 * values[top])
    }
}

extension [Double] {
    var median: Double { isEmpty ? 0 : sorted()[count / 2] }
}
