import Accelerate
import Foundation

/// Two faults that levels and attacks do not show: a click where something
/// was cut, and a track laid half a beat off, whose bass then strikes where
/// its kick should.
enum DJClicks {
    static func faults(_ take: DJTake) -> [String] {
        [clicks(take), offBeat(take)].flatMap { $0 }
    }

    // MARK: Clicks

    /// How sharp a corner the wave turns at each sample.
    private static func corners(_ x: DJSamples) -> DJSamples {
        var out = DJSamples(zeros: x.count)
        guard x.count > 2 else { return out }
        out.withUnsafeMutableBufferPointer { y in
            x.withUnsafeBufferPointer { x in for i in 1..<(x.count - 1) { y[i] = abs(x[i - 1] - 2 * x[i] + x[i + 1]) } }
        }
        return out
    }

    private static func clicks(_ take: DJTake) -> [String] {
        let mix = DJWindow(start: 0, channels: take.mix).mono
        var sum = DJSamples(zeros: mix.count)
        for stem in [take.outgoing, take.incoming, take.voice, take.effects] where stem.count == sum.count { vDSP.add(sum, stem, result: &sum) }
        if let new = stranger(mix, sum) { return [at(new, take, "click")] }
        let made = corners(sum)
        // Where two pieces join, 5 to 2 ms before a beat: a corner far above those
        // around it (faded, 2.2 times at most on 400 joins; cut dead, up to 70).
        let reach = Int((take.clock.lead + take.clock.fade).rounded()) + 4, stop = Int(take.clock.lead) - 4, around = Int(0.008 * take.clock.rate)
        for edit in take.edits where edit - reach - around > 0 && edit < made.count {
            let join = vDSP.maximum(made[(edit - reach)..<(edit - stop)])
            let near = max(vDSP.maximum(made[(edit - reach - around)..<(edit - reach)]), vDSP.maximum(made[(edit - stop)..<(edit - stop / 2)]))
            if join > 0.02, join > 3.5 * near { return [at(edit, take, "hard cut")] }
        }
        return []
    }

    /// The first place where the mix is not the sum of what was mixed, at some gain of the limiter.
    private static func stranger(_ mix: DJSamples, _ sum: DJSamples) -> Int? {
        let step = DJCurve.step
        return mix.withUnsafeBufferPointer { m in
            sum.withUnsafeBufferPointer { s in
                stride(from: 0, to: m.count - step, by: step).first { i in
                    var both: Float = 0, own: Float = 0, all: Float = 0
                    vDSP_dotpr(m.baseAddress! + i, 1, s.baseAddress! + i, 1, &both, vDSP_Length(step))
                    vDSP_svesq(s.baseAddress! + i, 1, &own, vDSP_Length(step))
                    vDSP_svesq(m.baseAddress! + i, 1, &all, vDSP_Length(step))
                    // What no gain explains; the gain itself moves a little within a step.
                    return max(own, all) > 0.003 && all - (own > 0 ? both * both / own : 0) > 0.05 * max(all, own * 0.25)
                }
            }
        }
    }

    private static func at(_ sample: Int, _ take: DJTake, _ what: String) -> String {
        String(format: "%@ at beat %.1f", what, take.clock.beats(at: Double(sample - take.drop)))
    }

    // MARK: Half a beat off

    private static func offBeat(_ take: DJTake) -> [String] {
        let clock = take.clock
        let theirs = (0..<16).map { clock.sample(Double($0)) + Double(take.drop) }
        if sureness(take.incoming, theirs, clock) < -0.5 { return ["the incoming is on the off-beat"] }
        return []
    }

    /// Over 0: these beats fall on kicks; under: half a beat from them. A kick
    /// makes a hole in the lows, jumps in every band and falls in pitch; an
    /// off-beat bass or hat does one of the three at most.
    static func sureness(_ x: DJSamples, _ beats: [Double], _ clock: DJClock) -> Double {
        guard let first = beats.first, let last = beats.last else { return 0 }
        let rate = clock.rate, ms = rate / 1000, from = max(0, Int(first - 0.1 * rate)), to = min(x.count, Int(last + clock.beat + 0.2 * rate))
        guard to - from > Int(4 * clock.beat) else { return 0 }
        let piece = DJSamples(x[from..<to])
        func under(_ cutoff: Double) -> DJSamples { DJEffects.low(piece, cutoff: cutoff, rate: rate) }
        let lows = under(100), to200 = under(200), to600 = under(600), to2500 = under(2500)
        func between(_ high: DJSamples, _ low: DJSamples) -> DJSamples {
            var out = high
            vDSP.subtract(high, low, result: &out)
            return out
        }
        let bands = [between(to600, to200), between(to2500, to600), between(piece, to2500)], thump = between(under(400), under(30))
        func power(_ x: DJSamples, _ at: Double, _ a: Double, _ b: Double) -> Double { Double(DJEffects.energy(x, Int(at + a * ms), Int(at + b * ms))) }
        func places(_ off: Double) -> [Double] { beats.map { $0 + off * clock.beat - Double(from) } }
        /// The lowest the lows go just after.
        func hole(_ off: Double) -> Double {
            stride(from: 0.0, to: 85, by: 4).map { d in places(off).reduce(0) { $0 + power(lows, $1, d, d + 25) } }.min() ?? 0
        }
        /// How much all bands jump, at the best place around, in dB.
        func jump(_ off: Double) -> Double {
            stride(from: -15.0, through: 25, by: 2.5).map { d in
                bands.reduce(0) { sum, band in
                    var after = 1e-6, before = 1e-6
                    for place in places(off) {
                        let all = power(band, place + d * ms, -20, 20) + 1e-9
                        after += power(band, place + d * ms, 1, 13) / all
                        before += power(band, place + d * ms, -20, -3) / all
                    }
                    return sum + 10 * log10(after / before)
                }
            }.max() ?? 0
        }
        /// The pitch of the first 30 ms over that of the tail.
        func fall(_ off: Double) -> Double {
            func pitch(_ a: Double, _ b: Double) -> Double {
                places(off).reduce(0) { sum, place in
                    let i = max(1, Int(place + a * ms)), j = min(thump.count, Int(place + b * ms))
                    guard j > i else { return sum }
                    var slope: Float = 0, level: Float = 0
                    thump.withUnsafeBufferPointer { p in for k in i..<j { slope += (p[k] - p[k - 1]) * (p[k] - p[k - 1]); level += p[k] * p[k] } }
                    return sum + Double((slope / (level + 1e-9)).squareRoot())
                }
            }
            return pitch(0, 30) / (pitch(70, 140) + 1e-9)
        }
        let holes = 10 * log10((hole(0.5) + 1e-9) / (hole(0) + 1e-9))
        return holes / 3 + (jump(0) - jump(0.5)) / 6 + 2 * log2((fall(0) + 1e-9) / (fall(0.5) + 1e-9))
    }
}
