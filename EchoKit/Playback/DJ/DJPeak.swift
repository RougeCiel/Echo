import Accelerate
import Foundation

/// The moment both tracks play, measured on the render against each alone
/// just before and just after: a meeting that adds nothing is not one.
enum DJPeak {
    /// How far it should stand over the louder of the two alone, in LU, and
    /// how much the outgoing may be turned up for it once it rides on the incoming, in dB.
    static let wanted = 1.5, mostPush = 5.0

    /// How far under the outgoing's usual level nobody hears it: a beat is measured to that, not better.
    static let unheard = 0.3
    /// Over the outgoing by that much, nobody doubts it; under, other places may do better.
    static let clear = 0.8

    static let lostBeat = "the beat lost in the meeting"

    struct Moment {
        /// LU, strikes per beat, dB above 600 Hz, each against the better of the two alone.
        var louder: Double, hits: Double, fuller: Double
        /// LU over the outgoing alone: the rise one hears as it comes.
        var risen: Double

        /// At least as loud as the louder of the two, louder than what was playing by more than what
        /// nobody hears, and more than both in one way that is no mere loudness: one more strike every eight beats, or
        /// half a decibel above 600 Hz. Less than that, nobody could tell. What
        /// it gains there it must not lose in the other: a wall of sound that
        /// hides the beat is no peak, nor a beat with nothing left around it.
        var fault: String? {
            if louder < 0 { return String(format: "the meeting %.1f LU under one track alone", -louder) }
            // Once for what `risen` owes to a level measured to `unheard`, once for the rise itself.
            if risen < 2 * unheard { return String(format: "the meeting hardly over the outgoing (%+.1f LU)", risen) }
            if hits < -0.5 { return String(format: "\(DJPeak.lostBeat) (%+.2f strikes a beat, %+.1f dB above)", hits, fuller) }
            if fuller < -1.5 { return String(format: "the meeting %.1f dB duller than one track alone", -fuller) }
            return hits >= 0.125 || fuller >= 0.5 ? nil : String(format: "the meeting adds nothing (%+.2f strikes a beat, %+.1f dB above)", hits, fuller)
        }

        /// To choose between two that are both good: as many LU, four decibels above 600 Hz for one, and no beat lost.
        var strength: Double { risen + min(4, fuller) / 4 + min(0, hits) / 2 }
    }

    /// Both channels summed one by one, or a track alone (one channel) as loud as in them.
    private struct Listener {
        let clock: DJClock, drop: Int, from: Int
        let sides: [DJSamples], top: DJSamples

        init(_ x: [DJSamples], clock: DJClock, drop: Int, beats: Range<Int>) {
            (self.clock, self.drop) = (clock, drop)
            let from = max(0, drop + Int(clock.sample(Double(beats.lowerBound)))), to = min(x[0].count, drop + Int(clock.sample(Double(beats.upperBound))))
            self.from = from
            sides = x.map { DJEffects.weighted(DJSamples($0[from..<to]), rate: clock.rate) }
            var both = DJSamples(x[0][from..<to])
            vDSP.add(both, x[x.count - 1][from..<to], result: &both)
            top = DJEffects.filter(both, DJEffects.section(highPass: true, cutoff: 600, q: 0.7071, rate: clock.rate))
        }

        private func at(_ beat: Double) -> Int { max(0, min(top.count, drop + Int(clock.sample(beat)) - from)) }
        private func energy(_ x: DJSamples, _ beats: Range<Int>) -> Float { DJEffects.energy(x, at(Double(beats.lowerBound)), at(Double(beats.upperBound))) }
        func loud(_ beats: Range<Int>) -> Double { DJEffects.dB(energy(sides[0], beats) + energy(sides[sides.count - 1], beats)) }
        func high(_ beats: Range<Int>) -> Double { DJEffects.dB(energy(top, beats)) }
        /// Strikes per beat: sixteenths where what is above 600 Hz rises by 3 dB.
        func hits(_ beats: Range<Int>) -> Double {
            let wide = Int(0.035 * clock.rate), early = Int(0.0045 * clock.rate)
            let found = (4 * beats.lowerBound..<4 * beats.upperBound).count { n in
                let s = at(Double(n) / 4) - early
                guard s >= wide, s + wide + early < top.count else { return false }
                return DJEffects.dB(DJEffects.energy(top, s, s + wide + early) + 4e-7) - DJEffects.dB(DJEffects.energy(top, s - wide, s) + 4e-7) > 3
            }
            return Double(found) / Double(beats.count)
        }
    }

    /// The beats of the outgoing alone, of the moment, of the incoming alone.
    /// `rests`: the incoming has a break of its own just after, or opens up there, no measure of it: its part in the moment, then.
    private static func beats(_ plan: DJPlan, _ match: DJMatch, clock: DJClock, drop: Int) -> (ours: Range<Int>, peak: Range<Int>, theirs: Range<Int>, rests: Bool) {
        let first = max(Int(clock.beats(at: Double(-drop)).rounded(.up)), -match.entry - 16), last = min(match.ride + 20, DJPlanner.tail(.meeting))
        let there = Int(plan.incoming.beat(at: plan.drop).rounded()), rests = plan.pays || plan.incoming.loudness(there + match.ride + 2..<there + last) < plan.incoming.usualLoudness - 2
        // The incoming's first beats are a hint only.
        return (first..<max(-match.entry, first + 6), 0..<match.ride, match.ride + 2..<last, rests)
    }

    /// `incoming`: its part alone, one channel. `usual`: how loud the outgoing's beat was before anyone touched it, by the mean of its channels.
    /// What it plays just before may be a softer, duller or barer bar: it counts for what one had in the ear, or anything after a hollow would be a peak.
    static func moment(_ mix: [DJSamples], incoming: DJSamples, usual: Double, plan: DJPlan, clock: DJClock, drop: Int) -> Moment? {
        guard let match = plan.match else { return nil }
        let (ours, peak, theirs, rests) = beats(plan, match, clock: clock, drop: drop)
        let all = Listener(mix, clock: clock, drop: drop, beats: ours.lowerBound..<theirs.upperBound)
        let own = rests ? Listener([incoming], clock: clock, drop: drop, beats: -1..<peak.upperBound + 1) : all, after = rests ? peak : theirs
        let there = Int(plan.outgoing.beat(at: plan.target).rounded()), short = plan.outgoing.short(there + ours.lowerBound..<there + ours.upperBound)
        let together = all.loud(peak), before = max(all.loud(ours), all.loud(ours) + short.loud - unheard, usual + 3 - unheard)
        return Moment(louder: together - max(before, own.loud(after)), hits: all.hits(peak) - max(all.hits(ours) + short.hits, own.hits(after)),
                      fuller: all.high(peak) - max(all.high(ours) + short.high, own.high(after)), risen: together - before)
    }

    /// Turns the outgoing up while it rides on the incoming, until the two stand over either alone, and makes it give way
    /// where both would hit the limiter: the beat itself must not move. `riding`: its part from the drop on, both channels.
    static func balance(_ mix: inout [DJSamples], _ stems: inout [DJSamples], _ riding: inout [DJSamples], usual: Double, under ceiling: Float, plan: DJPlan, clock: DJClock, drop: Int) {
        guard let match = plan.match else { return }
        var left = pow(10, mostPush / 20)
        // What makes way is given back once, where there is room.
        for turn in 0..<2 {
            guard let moment = moment(mix, incoming: stems[1], usual: usual, plan: plan, clock: clock, drop: drop) else { break }
            let gain = moment.louder < wanted ? min(left, push(mix, riding, by: wanted - moment.louder, until: Int(clock.sample(Double(match.ride))), clock: clock, drop: drop)) : 1
            if turn > 0, gain < 1.02 { break }
            left /= gain
            var faded = riding
            for c in 0..<2 { vDSP.multiply(Float(gain), faded[c], result: &faded[c]) }
            let room = room(mix, riding, faded, under: ceiling, clock: clock, drop: drop)
            for c in 0..<2 {
                if let room { DJEffects.fade(&faded[c], gainDB: room, start: 0, clock: clock) }
                var change = faded[c]
                vDSP.subtract(change, riding[c], result: &change)
                for i in 0..<min(512, change.count) { change[i] *= Float(i) / 512 }
                mix[c].add(change, at: drop)
                stems[0].add(change, at: drop, gain: 0.5)
            }
            riding = faded
        }
    }

    /// How many times louder `riding` must be for the first `to` samples after the drop to gain that many LU: |mix + g × riding|².
    private static func push(_ mix: [DJSamples], _ riding: [DJSamples], by lift: Double, until to: Int, clock: DJClock, drop: Int) -> Double {
        let to = min(riding[0].count, to)
        var now = 0.0, cross = 0.0, own = 0.0
        for c in 0..<2 {
            let m = DJEffects.weighted(DJSamples(mix[c][drop..<drop + to]), rate: clock.rate), r = DJEffects.weighted(DJSamples(riding[c][0..<to]), rate: clock.rate)
            now += Double(vDSP.sumOfSquares(m))
            cross += Double(vDSP.dot(m, r))
            own += Double(vDSP.sumOfSquares(r))
        }
        guard own > 0 else { return 1 }
        return 1 + max(0, (-cross + (cross * cross + own * now * (pow(10, lift / 10) - 1)).squareRoot()) / own)
    }

    /// The outgoing's way of breathing with the incoming's beat, a sixteenth at a time, where `faded` instead of `riding` would go over the ceiling.
    private static func room(_ mix: [DJSamples], _ riding: [DJSamples], _ faded: [DJSamples], under ceiling: Float, clock: DJClock, drop: Int) -> DJCurve? {
        let sixteenth = clock.beat / 4, count = Int(Double(riding[0].count) / sixteenth)
        guard count > 4 else { return nil }
        let need = (0..<count).map { n -> Double in
            let a = Int(Double(n) * sixteenth), b = min(riding[0].count, Int(Double(n + 1) * sixteenth))
            var peak: Float = 0
            for c in 0..<2 { for i in a..<b { peak = max(peak, abs(mix[c][drop + i] - riding[c][i] + faded[c][i])) } }
            let over = 20 * log10(Double(peak / ceiling)) - 2
            return over > 0 ? max(-9, -3 * over) : 0
        }
        guard need.contains(where: { $0 < 0 }) else { return nil }
        return DJCurve(need.enumerated().map { ((Double($0.offset) + 0.5) / 4, $0.element) })
    }
}
