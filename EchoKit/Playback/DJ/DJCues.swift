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
        return onPhrase(starts).compactMap { n in
            var before = n, after = n
            // Moved to its phrase: the kicks of the pickup are not the end of the break.
            while before > n - 4, before > 0, kick[before - 1] { before -= 1 }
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

    /// Music goes by 16 beats. A start out of step with the track's other
    /// starts and ends of the kick is the pickup of the phrase that opens
    /// within a bar, or a fill.
    private func onPhrase(_ starts: [Int]) -> [Int] {
        let edges = (8..<max(8, count - 8)).filter { n in
            let before = kicks((n - 8)..<n), after = kicks(n..<(n + 8))
            return (before <= 1 && after >= 7 && kick[n]) || (before >= 7 && after <= 1 && kick[n - 1])
        }
        // An exported track opens on a phrase too: worth one more.
        func support(_ n: Int) -> Int { edges.count { $0 != n && ($0 - n) % 16 == 0 } + (grid.opens && n % 16 == 0 ? 1 : 0) }
        // Many tracks turn on half phrases: a start in step with those is no pickup.
        func halves(_ n: Int) -> Int { edges.count { $0 != n && ($0 - n) % 8 == 0 } + (grid.opens && n % 8 == 0 ? 1 : 0) }
        let best = starts.map(support).max() ?? 0
        return starts.compactMap { n in
            if support(n) >= 1 || halves(n) >= 2 { return n }
            if let next = ((n + 1)...(n + 4)).first(where: { support($0) >= 1 && $0 < count && kick[$0] }) { return next }
            return best < 2 ? n : nil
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
        let size = 4096, bins = size / 2, rate = e.waveRate
        guard e.wave.count > size * 8, let fft = vDSP.FFT(log2n: 12, radix: .radix2, ofType: DSPSplitComplex.self) else { return nil }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        var chroma = [Double](repeating: 0, count: 12)
        var real = [Float](repeating: 0, count: bins), imaginary = real, power = real
        for start in stride(from: 0, to: e.wave.count - size, by: size) {
            let x = vDSP.multiply(e.wave[start..<(start + size)], window)
            real.withUnsafeMutableBufferPointer { re in
                imaginary.withUnsafeMutableBufferPointer { im in
                    var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                    x.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(bins)) }
                    fft.forward(input: split, output: &split)
                    vDSP.squareMagnitudes(split, result: &power)
                }
            }
            let low = Int(110 * Double(size) / rate), high = min(bins - 2, Int(1800 * Double(size) / rate))
            let top = vDSP.maximum(power[low...high])
            guard top > 1e-6 else { continue }
            var notes = [Double](repeating: 0, count: 12)
            for b in low...high where power[b] > 0.0025 * top && power[b] > power[b - 1] && power[b] >= power[b + 1] {
                let (l, m, r) = (Double(power[b - 1]).squareRoot(), Double(power[b]).squareRoot(), Double(power[b + 1]).squareRoot())
                let at = Double(b) + 0.5 * (l - r) / (l - 2 * m + r)
                let note = 69 + 12 * log2(at * rate / Double(size) / 440), nearest = note.rounded()
                if abs(note - nearest) < 0.35 { notes[((Int(nearest) % 12) + 12) % 12] += m }
            }
            let sum = notes.reduce(0, +)
            if sum > 0 { for i in 0..<12 { chroma[i] += notes[i] / sum } }
        }
        // Krumhansl and Kessler's profiles of how much each degree is heard.
        let major = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
        let minor = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
        func correlation(_ a: [Double], _ b: [Double]) -> Double {
            let ma = a.reduce(0, +) / 12, mb = b.reduce(0, +) / 12
            let c = zip(a, b).reduce(0) { $0 + ($1.0 - ma) * ($1.1 - mb) }
            return c / ((a.reduce(0) { $0 + ($1 - ma) * ($1 - ma) } * b.reduce(0) { $0 + ($1 - mb) * ($1 - mb) }).squareRoot() + 1e-12)
        }
        let all = (0..<12).flatMap { tonic -> [(key: DJKey, fit: Double)] in
            let turned = (0..<12).map { chroma[($0 + tonic) % 12] }
            return [(DJKey(tonic: tonic, minor: false), correlation(turned, major)), (DJKey(tonic: tonic, minor: true), correlation(turned, minor))]
        }.sorted { $0.fit > $1.fit }
        return all[0].fit > 0.6 && all[0].fit - all[1].fit > 0.03 ? all[0].key : nil
    }
}
