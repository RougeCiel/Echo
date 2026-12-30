import Accelerate
import Foundation

/// What a DJ marks on a track once its beat is known: the drops, the lines
/// of voice, the loops that sum it up, the key.
struct DJCues {
    let e: DJEnvelopes
    let grid: DJGrid
    /// Beats that fit whole in the file.
    let count: Int
    /// Mean power of each beat, per band and in all.
    let bands: [[Float]]
    let level: [Float]
    let groove: Float
    let kick: [Bool]
    /// Voice per beat, 0…1.
    private(set) var vocal: [Float]

    init(_ finder: DJGridFinder, _ grid: DJGrid) {
        let e = finder.e
        self.e = e
        self.grid = grid
        let count = max(0, Int(grid.beat(at: e.duration)))
        self.count = count
        func each(_ x: DJSamples, _ share: Double = 1) -> [Float] {
            (0..<count).map { e.mean(x, from: grid.time(Double($0)), to: grid.time(Double($0) + share)) }
        }
        bands = e.bands.map { each($0) }
        level = each(e.full)
        groove = level.djPercentile(0.8)
        // A kick: an attack on the beat and its lows behind it.
        let lows = each(e.bands[0], 0.6), loud = lows.djPercentile(0.8) * 0.126
        let hits = (0..<count).map { n -> Float in
            let c = Int(grid.time(Double(n)) * e.rate), a = max(0, c - 5), z = min(finder.attack.count, c + 14)
            return z > a ? vDSP.maximum(finder.attack[a..<z]) : 0
        }
        let usual = (0..<count).filter { lows[$0] > loud * 2 }.map { hits[$0] }.djPercentile(0.5)
        // Lows 14 dB under the music are not a kick's: hats alone also make a steady beat.
        let deep = lows.djPercentile(0.8) > groove * 0.04
        kick = (0..<count).map { deep && lows[$0] > loud && hits[$0] > 0.35 * usual }
        vocal = [Float](repeating: 0, count: count)
    }

    /// Lays what the voice detector heard on the beats.
    mutating func hear(_ voice: [DJVocals.Window]) {
        vocal = (0..<count).map { n in
            let t = time(Double(n) + 0.5)
            let over = voice.filter { $0.start <= t && t < $0.start + $0.duration }.map(\.score)
            return over.isEmpty ? 0 : over.reduce(0, +) / Float(over.count)
        }
    }

    func time(_ beat: Double) -> Double { grid.time(beat) }

    // MARK: Drops

    private func kicks(_ range: Range<Int>) -> Int { range.clamped(to: 0..<count).count { kick[$0] } }

    /// The kick back for good after a break of 8 beats or more, on the grid.
    func drops() -> [DJDrop] {
        // A break can have a few stray kicks, a groove a hole or two.
        var starts: [Int] = [], n = 8
        while n + 16 <= count {
            guard kick[n], kicks(n..<(n + 4)) >= 3, kicks(n..<(n + 16)) >= 13, kicks((n - 8)..<n) <= 3, kicks((n - 16)..<n) <= 8 else { n += 1; continue }
            starts.append(n)
            n += 8
        }
        return onPhrase(starts.map { ($0, full($0)) }).compactMap { first, n in
            // Moved to its phrase: the kicks of the pickup are not the end of the break.
            var before = first, after = n
            while before > 0, kicks((before - 4)..<before) < 3 { before -= 1 }
            while before > 0, !kick[before - 1] { before -= 1 }
            // The bar without a kick that ends a phrase does not end the run.
            while after < count, kicks(after..<(after + 8)) > 1 { after += 1 }
            guard n + 16 <= count else { return nil }
            let against = djDecibels(vDSP.mean(level[n..<(n + 16)])) - djDecibels(groove)
            // Its attack, on four kicks: the first alone may have a crash on it.
            guard let late = DJAttack.offset(e, (0..<4).map { time(Double(n + $0)) }, reach: 0.02), abs(late) <= 0.012, against > -3 else { return nil }
            // A grid that hundreds of kicks agree on is surer than these four.
            return DJDrop(time: time(Double(n)) + (grid.spread < 0.001 ? 0 : late), breakBeats: n - before, kickBeats: after - n, level: against)
        }
    }

    /// Where the full sound comes in, within two bars of the first kick: some
    /// tracks open the drop with a bar or two of filtered kicks.
    private func full(_ start: Int) -> Int {
        (start...(start + 8)).first { n in
            guard n + 16 <= count, kick[n], kicks(n..<(n + 4)) >= 3, kicks(n..<(n + 16)) >= 13 else { return false }
            // No beat of the first bar 3 dB under the sixteen, its lows neither.
            return [level, bands[0]].allSatisfy { x in vDSP.minimum(x[n..<(n + 4)]) >= 0.5 * vDSP.mean(x[n..<(n + 16)]) }
        } ?? start
    }

    /// Music goes by 16 beats. A start out of step with the places where the
    /// track's kick comes back after a fill or a break, or stops, is the pickup of the
    /// phrase that opens within a bar. One such place proves nothing: two at least.
    private func onPhrase(_ starts: [(first: Int, full: Int)]) -> [(first: Int, full: Int)] {
        let loud = bands[0].djPercentile(0.8) * 0.25
        // A kick with all its lows: those of a pickup or a fill are thinner.
        let solid = (0..<count).map { kick[$0] && bands[0][$0] > loud }
        var marks: [(beat: Int, weight: Double)] = []
        for n in 1..<max(1, count - 7) {
            if solid[n], !solid[n - 1], solid[n..<(n + 8)].count(where: { $0 }) >= 7 {
                // A single hole may be in any bar.
                marks.append((n, n > 1 && !solid[n - 2] ? 1 : 0.5))
            }
            if n >= 8, kick[n - 1], !kick[n], kicks((n - 8)..<n) >= 7, kicks(n..<(n + 8)) <= 1 { marks.append((n, 0.5)) }
        }
        /// Marks in step with `beat`, the one made by the start itself aside.
        func support(_ beat: Int, but own: Int, every step: Int, within reach: Int = .max) -> Double {
            marks.filter { $0.beat != own && ($0.beat - beat) % step == 0 && abs($0.beat - beat) <= reach }.reduce(0) { $0 + $1.weight }
        }
        // The marks around it come first: a track may turn by half phrases, or lose a beat in a long break.
        func near(_ beat: Int, but own: Int) -> Double { support(beat, but: own, every: 8, within: 160) }
        // An exported track opens on a phrase too.
        func phrase(_ beat: Int, but own: Int) -> Double { support(beat, but: own, every: 16) + (grid.opens && beat % 16 == 0 ? 1 : 0) }
        let best = starts.map { phrase($0.full, but: $0.full) }.max() ?? 0
        return starts.compactMap { first, n in
            let later = ((n + 1)...(n + 4)).filter { $0 < count && kick[$0] }
            let agreeing = near(n, but: n)
            if agreeing < 1, let next = later.max(by: { near($0, but: n) < near($1, but: n) }), near(next, but: n) >= 2 { return (first, next) }
            // Many tracks turn on half phrases: a start in step with those is no pickup.
            if agreeing >= 2 || phrase(n, but: n) >= 1 || support(n, but: n, every: 8) + (grid.opens && n % 8 == 0 ? 1 : 0) >= 2 { return (first, n) }
            if let next = later.first(where: { phrase($0, but: n) >= 2 || support($0, but: n, every: 8) >= 3 }) { return (first, next) }
            return best < 2 ? (first, n) : nil
        }
    }

    // MARK: Voice

    /// Lines of voice, one to eight beats, the most exposed first. Cut where
    /// the voice pauses: the classifier says about where, the level of its
    /// band exactly where.
    func phrases() -> [DJClip] {
        guard vocal.contains(where: { $0 > 0.6 }) else { return [] }
        let step = 10, seconds = Double(step) / e.rate
        // Level of the voice band every 10 ms.
        let voice = vDSP.downsample(e.voice, decimationFactor: step, filter: [Float](repeating: 1 / Float(2 * step), count: 2 * step)).map(djDecibels)
        func at(_ t: Double) -> Int { min(voice.count - 1, max(0, Int(t / seconds))) }
        var found: [DJClip] = [], n = 0
        while n < count {
            guard vocal[n] > 0.6 else { n += 1; continue }
            var end = n
            while end < count, vocal[end] > 0.3 { end += 1 }
            let a = at(time(Double(n) - 1)), z = at(time(Double(end) + 1))
            defer { n = end + 1 }
            guard z - a > 20 else { continue }
            let loud = Array(voice[a...z]).djPercentile(0.8)
            // Where a word starts: quiet, then loud within a tenth of a second.
            let starts = (a + 1..<max(a + 2, z - 12)).filter { i in
                voice[i] < loud - 7 && voice[i] <= voice[i - 1] + 1 && vDSP.maximum(voice[(i + 1)...(i + 12)]) > loud - 2 && voice[i + 1] > voice[i] + 1
            }
            for i in starts {
                let start = Double(i) * seconds
                for beats in [1.0, 2, 3, 4, 6, 8] {
                    let stop = start + beats * grid.period
                    guard stop < time(Double(end) + 1), stop < e.duration - 0.1 else { break }
                    let j = at(stop)
                    let line = Array(voice[i...j]), own = line.djPercentile(0.8), edge = vDSP.maximum(voice[max(0, j - 2)...min(voice.count - 1, j + 2)])
                    guard own - edge > 7 else { continue }
                    let first = max(0, Int(grid.beat(at: start))), last = min(count - 1, Int(grid.beat(at: stop) - 0.05))
                    guard last >= first else { continue }
                    let over = first...last, sure = vocal[over].reduce(0, +) / Float(over.count)
                    guard sure > 0.5 else { continue }
                    let bare = 1 - Float(over.count { kick[$0] }) / Float(over.count)
                    let full = Float(line.count { $0 > own - 12 }) / Float(line.count), clean = min(1, (own - edge) / 14)
                    let length: Float = beats < 2 ? 0.8 : beats > 4 ? 0.85 : 1
                    found.append(DJClip(start: start, beats: beats, score: sure * (0.4 + 0.6 * bare) * (0.5 + 0.5 * full) * (0.6 + 0.4 * clean) * length))
                }
            }
        }
        return best(found.filter { $0.score > 0.25 }, 8)
    }

    /// The best clips, none over another.
    private func best(_ clips: [DJClip], _ most: Int) -> [DJClip] {
        var kept: [DJClip] = []
        for c in clips.sorted(by: { $0.score > $1.score }) where kept.count < most {
            if kept.allSatisfy({ c.start >= $0.start + $0.beats * grid.period - 0.01 || c.start + c.beats * grid.period <= $0.start + 0.01 }) { kept.append(c) }
        }
        return kept
    }

    // MARK: Hooks

    /// Loops of its groove: after a drop, a kick on every beat, no voice, and
    /// the next bars the same as these.
    func hooks(_ drops: [DJDrop]) -> [DJClip] {
        // Levels of the body and above every 10 ms, for the likeness.
        let shapes = e.bands[1...].map { vDSP.downsample($0, decimationFactor: 10, filter: [Float](repeating: 0.1, count: 10)).map(djDecibels) }
        var found: [DJClip] = []
        for drop in drops {
            let first = Int(grid.beat(at: drop.time).rounded())
            for n in stride(from: first, to: min(count - 16, first + min(96, drop.kickBeats) - 16), by: 4) {
                for beats in [4, 8] {
                    guard kicks(n..<(n + beats)) == beats, vocal[n..<(n + beats)].allSatisfy({ $0 < 0.3 }) else { continue }
                    let loud = djDecibels(vDSP.mean(level[n..<(n + beats)])) - djDecibels(groove)
                    guard loud > -2 else { continue }
                    let same = likeness(n, n + beats, beats, shapes)
                    // Eight beats say more than four; the first bars are the ones known.
                    let score = same * (beats == 8 ? 1 : 0.92) * (n - first < 32 ? 1 : 0.95) * min(1, 1 + loud / 10)
                    if same > 0.5 { found.append(DJClip(start: time(Double(n)), beats: Double(beats), score: max(0, min(1, score)))) }
                }
            }
        }
        return best(found, 6)
    }

    /// 0…1, how alike two passages are: their very waveform and the shape of their levels.
    private func likeness(_ a: Int, _ b: Int, _ beats: Int, _ shapes: [[Float]]) -> Float {
        func alike(_ x: [Float], _ y: [Float]) -> Float {
            let n = min(x.count, y.count)
            guard n > 1 else { return 0 }
            let p = vDSP.add(-vDSP.mean(x), x.prefix(n)), q = vDSP.add(-vDSP.mean(y), y.prefix(n))
            return max(0, vDSP.dot(p, q) / ((vDSP.sumOfSquares(p) * vDSP.sumOfSquares(q)).squareRoot() + 1e-9))
        }
        func part<X: RandomAccessCollection>(_ x: X, _ rate: Double, _ beat: Int) -> [Float] where X.Element == Float, X.Index == Int {
            let i = max(0, Int((time(Double(beat)) * rate).rounded())), n = Int(Double(beats) * grid.period * rate)
            return [Float](x[min(i, x.count)..<min(i + n, x.count)])
        }
        let wave = alike(part(e.wave, e.waveRate, a), part(e.wave, e.waveRate, b))
        let shape = shapes.map { alike(part($0, e.rate / 10, a), part($0, e.rate / 10, b)) }.reduce(0, +) / Float(shapes.count)
        return 0.4 * wave + 0.6 * shape
    }

    // MARK: Key

    /// Its key by the notes that stand out, each moment counting the same
    /// so that breaks, where the melody is bare, weigh as much as the drops.
    func key() -> DJKey? {
        guard let chroma = Self.notes(e.wave, rate: e.waveRate) else { return nil }
        // Krumhansl and Kessler's profiles of how much each degree is heard.
        let major = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
        let minor = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
        let all = (0..<12).flatMap { tonic -> [(key: DJKey, fit: Double)] in
            let turned = (0..<12).map { chroma[($0 + tonic) % 12] }
            return [(DJKey(tonic: tonic, minor: false), Self.correlation(turned, major)), (DJKey(tonic: tonic, minor: true), Self.correlation(turned, minor))]
        }.sorted { $0.fit > $1.fit }
        return all[0].fit > 0.6 && all[0].fit - all[1].fit > 0.03 ? all[0].key : nil
    }

    /// The notes of each beat, for `DJTrack.notes`: those held, not the strikes.
    func notes() -> Data {
        var sums = [[Double]](repeating: [Double](repeating: 0, count: 12), count: count)
        _ = Self.notes(e.wave, rate: e.waveRate, lowest: 130, step: 1024, held: true) { at, notes in
            let n = Int(grid.beat(at: at / e.waveRate).rounded(.down))
            if sums.indices.contains(n) { for i in 0..<12 { sums[n][i] += notes[i] } }
        }
        // A loud note at the top of the scale, the rare louder ones with it.
        let loud = max(1e-9, sums.map { $0.max() ?? 0 }.sorted()[count * 95 / 100])
        return Data(sums.flatMap { $0.map { UInt8(min(255, 200 * $0 / loud)) } })
    }

    /// The strikes on each sixteenth, for `DJTrack.rhythm`: how much louder the 40 ms after it than the 40 before.
    func rhythm() -> Data {
        Data((0..<4 * count).map { n -> UInt8 in
            let at = grid.time(Double(n) / 4)
            func level(_ a: Double, _ b: Double) -> Float { djDecibels(e.bands[2...].reduce(0) { $0 + e.mean($1, from: a, to: b) } + groove * 1e-4) }
            return UInt8(max(0, min(12, level(at - 0.005, at + 0.035) - level(at - 0.045, at - 0.005))) * 20)
        })
    }

    /// How alike two sets of as many are, -1 to 1.
    static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let ma = a.reduce(0, +) / Double(a.count), mb = b.reduce(0, +) / Double(b.count)
        let c = zip(a, b).reduce(0) { $0 + ($1.0 - ma) * ($1.1 - mb) }
        return c / ((a.reduce(0) { $0 + ($1 - ma) * ($1 - ma) } * b.reduce(0) { $0 + ($1 - mb) * ($1 - mb) }).squareRoot() + 1e-12)
    }

    /// How much each of the twelve notes stands out above `lowest` Hz in audio sampled at about 5500 Hz; nil: too short.
    /// `held`: only what stands far above its surroundings, as a note does and a drum does not. `each`: those of every moment, as loud as they are.
    static func notes(_ wave: DJSamples, rate: Double, lowest: Double = 110, step: Int = 4096, held: Bool = false, each: ((_ at: Double, _ notes: [Double]) -> Void)? = nil) -> [Double]? {
        let size = 4096, bins = size / 2
        guard wave.count > size * 8, let fft = vDSP.FFT(log2n: 12, radix: .radix2, ofType: DSPSplitComplex.self) else { return nil }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        var chroma = [Double](repeating: 0, count: 12)
        var real = [Float](repeating: 0, count: bins), imaginary = real, power = real
        for start in stride(from: 0, to: wave.count - size, by: step) {
            let x = vDSP.multiply(wave[start..<(start + size)], window)
            real.withUnsafeMutableBufferPointer { re in
                imaginary.withUnsafeMutableBufferPointer { im in
                    var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                    x.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(bins)) }
                    fft.forward(input: split, output: &split)
                    vDSP.squareMagnitudes(split, result: &power)
                }
            }
            let low = Int(lowest * Double(size) / rate), high = min(bins - 2, Int(1800 * Double(size) / rate))
            let top = vDSP.maximum(power[low...high])
            guard top > 1e-6 else { continue }
            var notes = [Double](repeating: 0, count: 12)
            for b in low...high where power[b] > 0.0025 * top && power[b] > power[b - 1] && power[b] >= power[b + 1] {
                if held {
                    let around = (vDSP.sum(power[max(0, b - 20)...max(0, b - 8)]) + vDSP.sum(power[min(bins - 1, b + 8)...min(bins - 1, b + 20)])) / 26
                    guard power[b] > 8 * around else { continue }
                }
                let (l, m, r) = (Double(power[b - 1]).squareRoot(), Double(power[b]).squareRoot(), Double(power[b + 1]).squareRoot())
                let at = Double(b) + 0.5 * (l - r) / (l - 2 * m + r)
                let note = 69 + 12 * log2(at * rate / Double(size) / 440), nearest = note.rounded()
                if abs(note - nearest) < 0.35 { notes[((Int(nearest) % 12) + 12) % 12] += m }
            }
            let sum = notes.reduce(0, +)
            guard sum > 0 else { continue }
            for i in 0..<12 { chroma[i] += notes[i] / sum }
            each?(Double(start + size / 2), notes)
        }
        return chroma
    }
}
