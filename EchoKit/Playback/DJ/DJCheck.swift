import Accelerate
import Foundation

/// Listens to a transition before anyone does: what an attentive DJ would
/// not let through. A fault and the pair goes to another recipe, or AutoMix.
enum DJCheck {
    static func faults(_ take: DJTake) -> [String] {
        let sound = Sound(take)
        return [kicks(take), slide(take), loops(take), knocks(take), drop(take), lows(take, sound), levels(take, sound), pulse(take, sound), voices(take, sound), mingled(take), met(take, sound), notes(take), full(take), limiter(take), tails(take), DJClicks.faults(take)]
            .flatMap { $0 }
    }

    /// Levels by beat of the timeline, `first` the bridge's first whole one.
    private struct Sound {
        let first: Int
        let mono: DJSamples
        /// Below 150 Hz, of each side, then of the mix (one channel).
        let outLow: [Double], inLow: [Double], mixLow: [Double]
        /// Loudness of the mix.
        let loud: [Double]
        /// The usual low level of each side's kicks.
        let outGroove: Double, inGroove: Double

        init(_ take: DJTake) {
            let clock = take.clock, start = Double(-take.drop)
            first = Int(clock.beats(at: start).rounded(.up))
            let edges = (first...take.plan.tail).map { Int(clock.sample(Double($0)) - start) }
            // 16 beats at a time, for the memory; `margin` lets the filter settle.
            let margin = 16384
            func beats(_ x: DJSamples, _ filter: (DJSamples) -> DJSamples) -> [Double] {
                stride(from: 0, to: edges.count - 1, by: 16).flatMap { i -> [Double] in
                    let last = min(edges.count - 1, i + 16), from = max(0, edges[i] - margin), to = min(x.count, edges[last] + margin)
                    guard to > from else { return [Double](repeating: -120, count: last - i) }
                    let y = filter(DJSamples(x[from..<to]))
                    return (i..<last).map { DJEffects.dB(DJEffects.energy(y, edges[$0] - from, edges[$0 + 1] - from)) }
                }
            }
            func low(_ x: DJSamples) -> [Double] { beats(x) { DJEffects.low($0, cutoff: 150, rate: clock.rate) } }
            outLow = low(take.outgoing)
            inLow = low(take.incoming)
            mono = DJWindow(start: 0, channels: take.mix).mono
            mixLow = low(mono)
            // Both channels: a wide track is louder than its middle.
            let sides = take.mix.map { beats($0) { DJEffects.weighted($0, rate: clock.rate) }.map { pow(10, $0 / 10) } }
            loud = zip(sides[0], sides[1]).map { 10 * log10(($0 + $1) / 2 + 1e-12) }
            func usual(_ x: ArraySlice<Double>) -> Double { x.isEmpty ? -20 : x.sorted()[x.count * 8 / 10] }
            // Its start may be a break: the loudest quarter up to the drop.
            outGroove = outLow.prefix(1 - first).sorted()[max(0, -first * 3 / 4)]
            inGroove = usual(inLow.suffix(take.plan.tail))
        }

        func index(_ beat: Int) -> Int { beat - first }
    }

    /// Two kicks at once are one, or it is a flam; and the drop comes where the outgoing's next kick would have.
    private static func kicks(_ take: DJTake) -> [String] {
        let plan = take.plan, clock = take.clock, ms = clock.rate / 1000
        // `dropSwap` leaves in a break: it was laid on the kicks of a drop that is not heard.
        guard clock.before == nil, plan.recipe != .dropSwap else { return [] }
        func at(_ beats: [Double]) -> [Double] { beats.map { clock.sample($0) + Double(take.drop) } }
        func at(_ beats: Range<Int>) -> [Double] { at(plan.kicks(in: beats)) }
        let meeting = plan.meeting, after = meeting.theirs.map { clock.sample(Double($0)) + Double(take.drop) }
        let both: [Double]? = switch plan.recipe {
        case .loopRide: plan.kicks(in: -plan.beats..<(-4))
        case .doubleDrop: plan.kicks(in: 0..<28)
        case .hotCueTrade: take.answers
        // The incoming may still be in a break of its own.
        case .meeting: plan.match.map { plan.strikes(in: -max(16, plan.beats)..<$0.ride * 3 / 4) }
        default: nil
        }
        var doubled = 0, compared = both == nil
        for click in [false, true] {
            let a = DJAttacks(take.outgoing, rate: clock.rate, click: click), b = DJAttacks(take.incoming, rate: clock.rate, click: click)
            let reach = 0.02 * clock.rate, most = click ? 3.2 : 2.5
            // In the thump and in the click.
            doubled += a.doubled(at(meeting.ours), within: reach) ? 1 : 0
            if doubled == 2 { return ["two attacks on each kick"] }
            if !click, let ours = a.offset(at(meeting.ours), within: reach) {
                // A third of them elsewhere: a kick with two attacks, or none that is sharp.
                let near = at(meeting.ours).filter { beat in a.near(beat, within: reach).map { abs($0 - beat - ours) < 3 * ms } ?? false }
                if near.count * 3 < at(meeting.ours).count * 2 { return ["the kicks wander"] }
            }
            if let ours = a.offset(at(meeting.ours), within: reach), let theirs = b.offset(after, within: reach), abs(ours - theirs) > most * ms {
                return [String(format: "the beat jumps %.1f ms", (theirs - ours) / ms)]
            }
            guard let both, let ours = a.offset(at(both), within: reach), let theirs = b.offset(at(both), within: reach) else { continue }
            compared = true
            // A beat where either is missing, or far from its place, is one where they do not meet.
            let gaps = at(both).map { beat -> Double in
                guard let x = a.near(beat + ours, within: 10 * ms), let y = b.near(beat + theirs, within: 10 * ms) else { return 20 }
                return abs(x - y) / ms
            }.sorted()
            // One in ten may stray, not far: from 3.6 ms on, by another measure, some are 6 ms apart.
            if let middle = gaps.dropFirst(gaps.count / 2).first, middle > 1.8 || gaps[gaps.count * 9 / 10] > 3.4 {
                return [String(format: "kicks %.1f ms apart, up to %.1f", middle, gaps[gaps.count * 9 / 10])]
            }
        }
        // Two kicks at once that cannot be told apart cannot be passed either.
        return compared ? [] : ["kicks not clear enough to compare"]
    }

    /// While its tempo changes a lot, each kick strikes where the curve puts it: a stray one would be a stumble.
    private static func slide(_ take: DJTake) -> [String] {
        guard take.slid.count >= 8 else { return [] }
        let attacks = DJAttacks(take.outgoing, rate: take.clock.rate), ms = take.clock.rate / 1000
        // One in ten may be hidden by something else.
        let strays = take.slid.count { attacks.near($0, within: 5 * ms) == nil }
        return strays * 10 > take.slid.count ? ["\(strays) kicks of \(take.slid.count) out of place while the tempo changes"] : []
    }

    /// A loop taken from elsewhere strikes where the beats before it did.
    private static func loops(_ take: DJTake) -> [String] {
        let clock = take.clock, ms = clock.rate / 1000
        // Not in the last bar, thinned out by the filter.
        let looped = take.looped.filter { $0 < -4 }
        guard let first = looped.min() else { return [] }
        let before = take.plan.kicks(in: Int(first) - 16..<Int(first)).filter { !take.looped.contains($0) }
        // By the thump or by the click, whichever holds best: the filter blurs one or the other.
        let apart = [false, true].compactMap { click -> Double? in
            let attacks = DJAttacks(take.outgoing, rate: clock.rate, click: click)
            // Looked for far around: a loop can be off by a sixteenth.
            func late(_ beats: [Double]) -> [Double] {
                beats.map { clock.sample($0) + Double(take.drop) }.map { at in attacks.near(at, within: 60 * ms).map { ($0 - at) / ms } ?? 99 }
            }
            let own = late(before).sorted()
            // Kicks not found before the loop compare with nothing: not found in it either would read as right.
            guard !own.isEmpty, own[own.count / 2] < 99 else { return nil }
            return late(looped).map { abs($0 - own[own.count / 2]) }.sorted()[looped.count / 2]
        }.min()
        // Right, 143 loops in 145 are under 6; the 22 that were taken in the ramp were over 8.
        guard let apart, apart > 6 else { return [] }
        return [String(format: "loop %.1f ms off the beat", apart)]
    }

    /// A kick laid alone under the outgoing's break strikes where the incoming's will.
    private static func knocks(_ take: DJTake) -> [String] {
        let clock = take.clock, ms = clock.rate / 1000, beats = take.knocks.filter { $0 >= -16 && $0 < -4 }
        guard !beats.isEmpty else { return [] }
        let apart = [false, true].compactMap { click -> Double? in
            func late(_ x: DJSamples, _ beats: [Double]) -> Double? {
                DJAttacks(x, rate: clock.rate, click: click).offset(beats.map { clock.sample($0) + Double(take.drop) }, within: 0.02 * clock.rate)
            }
            guard let ours = late(take.outgoing.isEmpty ? take.incoming : take.outgoing, beats), let theirs = late(take.incoming, (0..<16).map(Double.init)) else { return nil }
            return abs(ours - theirs) / ms
        }.min()
        guard let apart, apart > 6 else { return [] }
        return [String(format: "knocks %.1f ms off the beat", apart)]
    }

    private static func drop(_ take: DJTake) -> [String] {
        let found = DJAttacks(take.incoming, rate: take.clock.rate).near(Double(take.drop), within: 0.02 * take.clock.rate)
        guard let found else { return ["no attack on the drop"] }
        let late = (found - Double(take.drop)) / take.clock.rate * 1000
        // After a silence the rise shows a little early.
        return abs(late) > 6 ? [String(format: "drop %.1f ms off", late)] : []
    }

    /// One bass at a time.
    private static func lows(_ take: DJTake, _ s: Sound) -> [String] {
        var faults: [String] = [], both = 0
        for i in s.outLow.indices {
            both = s.outLow[i] > s.outGroove - 20 && s.inLow[i] > s.inGroove - 20 ? both + 1 : 0
            if both == 2 { faults.append("two basses at beat \(i + s.first)") }
        }
        let most = max(s.outGroove, s.inGroove) + 3
        // The outgoing alone may do what it likes.
        if let i = s.mixLow.indices.first(where: { $0 >= s.index(-take.plan.beats) && s.mixLow[$0] > most && s.inLow[$0] > s.inGroove - 20 && $0 < s.index(0) }) {
            faults.append("heavy bass at beat \(i + s.first)")
        }
        // Four bars without bass are a tension, more a hole; a break of the outgoing's own is its music.
        let bare = s.mixLow[..<s.index(0)].reversed().prefix { $0 < min(s.outGroove, s.inGroove) - 10 }.count
        if bare > 17, take.plan.recipe != .dropSwap, take.plan.recipe != .doubleDrop { faults.append("no bass for \(bare) beats") }
        return faults
    }

    private static func levels(_ take: DJTake, _ s: Sound) -> [String] {
        var faults: [String] = []
        func mean(_ from: Int, _ to: Int) -> Double {
            10 * log10(s.loud[max(0, s.index(from))..<s.index(to)].map { pow(10, $0 / 10) }.reduce(0, +) / Double(to - from))
        }
        let after = mean(0, 16), before = mean(-4, 0)
        let lift = after - take.groove
        // Two tracks at their fullest are a little louder than one: it is the peak.
        if lift < -0.4 || lift > (take.plan.match == nil ? 1.1 : 2) { faults.append(String(format: "drop %+.1f LU against the outgoing", lift)) }
        // Turned down to meet it, the outgoing must not hide a drop weaker than what was danced to.
        // 2 LU would show; the level of a whole track is known within half of one.
        if after - take.usual < -1.5 { faults.append(String(format: "drop %.1f LU under what was heard", take.usual - after)) }
        // Where two tracks meet nothing gets smaller before (`met`).
        if after - before < 3.3, take.plan.match == nil { faults.append(String(format: "no tension, only %.1f LU under the drop", after - before)) }
        // Its first bar as full as the rest, bass included: an average hides a drop that comes in small.
        let small = mean(0, 4) - after
        func bass(_ to: Int) -> Double { 10 * log10(s.inLow[s.index(0)..<s.index(to)].map { pow(10, $0 / 10) }.reduce(0, +) / Double(to)) }
        if small < -2 { faults.append(String(format: "first bar %.1f LU under the drop", -small)) }
        if bass(4) - bass(16) < -2 { faults.append(String(format: "first bar %.1f dB short of bass", bass(16) - bass(4))) }
        var silent = 0
        let mono = s.mono
        for n in -take.plan.length * 4..<0 {
            let from = take.drop + Int(take.clock.sample(Double(n) / 4)), to = take.drop + Int(take.clock.sample(Double(n + 1) / 4))
            silent = DJEffects.dB(DJEffects.energy(mono, from, to)) < -29 ? silent + 1 : 0
            if silent == 5 { faults.append("silence at beat \(n / 4)"); break }
        }
        // Next to nothing for over a second, against that track's own level: a hole, not a tension.
        // What the outgoing's own break does before anyone touches it is its music.
        let touched = take.plan.recipe == .dropSwap ? 8 : take.plan.length
        let from = max(0, take.drop + Int(take.clock.sample(-Double(touched)))), step = Int(take.clock.beat / 4)
        let sides = take.mix.map { DJEffects.weighted(DJSamples($0[from..<take.drop]), rate: take.clock.rate) }
        var hole = 0
        for a in stride(from: 0, to: take.drop - from - step, by: step) {
            hole = DJEffects.dB((DJEffects.energy(sides[0], a, a + step) + DJEffects.energy(sides[1], a, a + step)) / 2) < take.usual - 12 ? hole + step : 0
            if Double(hole) > take.clock.rate { faults.append("nearly nothing for a second"); break }
        }
        return faults
    }

    /// Dancers lose the beat after two bars without one.
    private static func pulse(_ take: DJTake, _ s: Sound) -> [String] {
        // Two breaks at once are the point of a double drop.
        guard take.plan.recipe != .doubleDrop else { return [] }
        let attacks = DJAttacks(s.mono, rate: take.clock.rate)
        let longest = 8
        var missing = 0
        for n in -take.plan.length..<0 {
            let at = take.clock.sample(Double(n)) + Double(take.drop)
            missing = attacks.near(at, within: 0.02 * take.clock.rate) == nil ? missing + 1 : 0
            if missing > longest { return ["no beat for \(missing) beats"] }
        }
        return []
    }

    private static func voices(_ take: DJTake, _ s: Sound) -> [String] {
        let plan = take.plan, tempo = DJTempo(from: plan.outgoing, to: plan.incoming), clock = take.clock
        func score(_ track: DJTrack, _ time: Double) -> Float {
            let n = Int(track.beat(at: time).rounded(.down))
            return track.vocal.indices.contains(n) ? track.vocal[n] : 0
        }
        var both = 0
        for n in -plan.length..<(plan.recipe == .doubleDrop ? 32 : plan.match?.ride ?? plan.cover) {
            let a = Int(clock.sample(Double(n))) + take.drop, b = a + Int(clock.beat)
            func heard(_ x: DJSamples, _ reference: Double) -> Bool { DJEffects.dB(DJEffects.energy(x, a, b)) > reference }
            let ours = heard(take.outgoing, -30) && score(plan.outgoing, plan.target + plan.source(n < 0 || plan.cover == 0 ? Double(n) + 0.5 : plan.lingering(Double(n) + 0.5)) * tempo.beat) >= DJPlanner.voiced
            // Its loops and cues have no voice: only its own run counts.
            let running = plan.recipe != .loopRide && plan.match?.loop == nil || n >= (plan.match == nil ? -16 : 0)
            let sung = running && heard(take.incoming, -30) && score(plan.incoming, plan.drop + (Double(n) + 0.5) * plan.incoming.beat) >= DJPlanner.voiced
            // Taken out of either track in a long blend: over neither.
            let words = heard(take.voice, -30), alone = plan.recipe != .longBlend || !(words && sung)
            both = ours && (words || sung) || !alone ? both + 1 : 0
            if both == 2 { return ["two voices at beat \(n)"] }
        }
        return []
    }

    /// Where two tracks are meant to be together for long, neither hides the
    /// other: their melodies and voices within 10 dB, for half of the beats at least.
    private static func mingled(_ take: DJTake) -> [String] {
        let plan = take.plan, clock = take.clock
        guard plan.recipe == .longBlend || plan.recipe == .doubleDrop else { return [] }
        let from = max(0, take.drop + Int(clock.sample(-Double(plan.beats)))), beats = plan.beats - 4
        let body = DJEffects.section(highPass: true, cutoff: 400, q: 0.7071, rate: clock.rate) + DJEffects.section(highPass: false, cutoff: 3000, q: 0.7071, rate: clock.rate)
        func levels(_ x: DJSamples) -> [Float] {
            guard !x.isEmpty else { return [Float](repeating: 0, count: beats) }
            let y = DJEffects.filter(x[from..<take.drop], body)
            return (0..<beats).map { DJEffects.energy(y, Int(Double($0) * clock.beat), Int(Double($0 + 1) * clock.beat)) }
        }
        var ours = levels(take.outgoing), theirs = levels(take.incoming)
        // The words count with the track they come from.
        if plan.singer == .outgoing { ours = vDSP.add(ours, levels(take.voice)) } else { theirs = vDSP.add(theirs, levels(take.voice)) }
        let together = zip(ours, theirs).count { abs(DJEffects.dB($0) - DJEffects.dB($1)) <= 10 && DJEffects.dB($0) > -50 }
        return together * 2 >= beats ? [] : ["together for \(together) beats of \(beats) only"]
    }

    /// A meeting is one when nobody comes from nowhere, nobody is bent alone,
    /// both are there once the bass has changed hands, and nothing falls on the way.
    private static func met(_ take: DJTake, _ s: Sound) -> [String] {
        let plan = take.plan, clock = take.clock
        guard let match = plan.match else { return [] }
        let first = -match.entry, last = match.ride + 8, from = max(0, take.drop + Int(clock.sample(Double(first)))), to = min(take.mix[0].count, take.drop + Int(clock.sample(Double(last))))
        let body = DJEffects.section(highPass: true, cutoff: 400, q: 0.7071, rate: clock.rate) + DJEffects.section(highPass: false, cutoff: 6000, q: 0.7071, rate: clock.rate)
        let sides = [take.outgoing, take.incoming].map { x -> [Double] in
            let y = DJEffects.filter(x[from..<to], body)
            return (first..<last).map { n in
                let a = take.drop + Int(clock.sample(Double(n))) - from, b = take.drop + Int(clock.sample(Double(n + 1))) - from
                return DJEffects.dB(DJEffects.energy(y, max(0, a), b))
            }
        }
        func beside(_ beats: Range<Int>, _ most: Double) -> Int { beats.count { n in sides.allSatisfy { $0[n - first] > -50 } && abs(sides[0][n - first] - sides[1][n - first]) <= most } }
        var faults: [String] = []
        // Two bars out of three at least, 16 beats when it comes in from afar.
        let heard = beside(max(first, -24)..<0, 10), after = beside(0..<match.ride, 12)
        if heard < (match.entry >= 32 ? 16 : match.entry * 2 / 3) { faults.append("the incoming heard for \(heard) beats only before it leads") }
        if after * 2 < match.ride { faults.append("the outgoing gone \(after) beats after") }
        // Bent by more than a hair, never alone for more than two bars.
        let sliding = min(first, -plan.beats)..<(-plan.beats), alone = sliding.count - beside(sliding, 18)
        if DJTempo(from: plan.outgoing, to: plan.incoming).glides, alone > 8 { faults.append("\(alone) beats bent alone") }
        func mean(_ from: Int, _ to: Int) -> Double { 10 * log10(s.loud[max(0, s.index(from))..<s.index(to)].map { pow(10, $0 / 10) }.reduce(0, +) / Double(to - from)) }
        // Once both are there, no bar under what the outgoing was alone: a decibel is as far as a groove breathes.
        for bar in stride(from: first, to: match.ride, by: 4) where (bar >= 0 || plan.kicks(in: bar..<bar + 4).count >= 2) && mean(bar, bar + 4) < take.groove - (bar < 0 ? 2.5 : 1) { faults.append(String(format: "%.1f LU under the beat at %d", take.groove - mean(bar, bar + 4), bar)); break }
        // Nobody hears the bass change hands: nothing falls there.
        let sag = mean(-16, 0) - mean(0, 8)
        if sag > 0.5 { faults.append(String(format: "%.1f LU lost at the hand-over", sag)) }
        // Nor the music change: no more than the two tracks do by themselves nearly all the time.
        if let step = step(take), step > mostStep { faults.append(String(format: "the hand-over shows (%.0f %%)", step * 100)) }
        // The point of it all: more than either track alone.
        if let fault = DJPeak.moment(take.mix, incoming: take.incoming, usual: take.usual, plan: plan, clock: clock, drop: take.drop)?.fault { faults.append(fault) }
        return faults
    }

    /// Where the change heard as the bass changes hands stands among those of the two tracks alone (`DJMeeting.Moment`): 0 the least, 1 the most.
    static let mostStep = 0.8

    static func step(_ take: DJTake) -> Double? {
        let clock = take.clock, at = { (beat: Double) in take.drop + Int(clock.sample(beat)) }, from = max(0, at(-17)), to = min(take.mix[0].count, at(17))
        guard let ours = DJMeeting.Passages(take.plan.outgoing), let theirs = DJMeeting.Passages(take.plan.incoming) else { return nil }
        let x = DJWindow(start: 0, channels: take.mix.map { DJSamples($0[from..<to]) }).mono
        var notes = [[Double]](repeating: [Double](repeating: 0, count: 12), count: 2)
        let every = max(1, Int(clock.rate / 5500)), low = DJEffects.low(x, cutoff: 2000, rate: clock.rate)
        _ = DJCues.notes(DJSamples(stride(from: 0, to: low.count, by: every).map { low[$0] }), rate: clock.rate / Double(every), lowest: 160, step: 1024, held: true) { place, heard in
            let beat = clock.beats(at: Double(from - take.drop) + place * Double(every))
            if abs(beat) < 8 { for i in 0..<12 { notes[beat < 0 ? 0 : 1][i] += heard[i] } }
        }
        // Band after band, what is left above each.
        var powers = [[Double]](repeating: [], count: 2), left = x
        for cutoff in [150.0, 600, 2000, 6000, 0] {
            let band = cutoff > 0 ? DJEffects.low(left, cutoff: cutoff, rate: clock.rate) : left
            for side in 0..<2 { powers[side].append(Double(DJEffects.energy(band, at(side == 0 ? -8 : 0) - from, at(side == 0 ? 0 : 8) - from))) }
            if cutoff > 0 { vDSP.subtract(DJSamples(left), band, result: &left) }
        }
        let high = DJEffects.filter(x, DJEffects.section(highPass: true, cutoff: 600, q: 0.7071, rate: clock.rate)), wide = Int(0.035 * clock.rate), early = Int(0.0045 * clock.rate)
        var rhythm = [[Double]](repeating: [Double](repeating: 0, count: 16), count: 2)
        for n in -32..<32 {
            let s = at(Double(n) / 4) - from - early
            let rise = DJEffects.dB(DJEffects.energy(high, s, s + wide + early) + 4e-7) - DJEffects.dB(DJEffects.energy(high, s - wide, s) + 4e-7)
            rhythm[n < 0 ? 0 : 1][(n + 32) % 16] += max(0, min(15, rise))
        }
        let sides = (0..<2).map { DJMeeting.Moment(powers: powers[$0], notes: notes[$0], rhythm: rhythm[$0]) }, change = sides[0].change(to: sides[1])
        return DJMeeting.rank(change, among: [ours.changes, theirs.changes])
    }

    /// Two melodies together for long play mostly the same notes. By the keys
    /// when they are near, though a passage may say otherwise; else by ear alone.
    private static func notes(_ take: DJTake) -> [String] {
        let plan = take.plan, clock = take.clock, apart = DJPlanner.keysApart(plan.outgoing.key, plan.incoming.key)
        if let match = plan.match { return agreement(take, match) }
        // Once the incoming is well heard, without the outgoing's bass; then over a bare drop.
        let before = plan.recipe == .longBlend ? plan.entry : plan.recipe == .doubleDrop || plan.stays ? plan.beats : 0
        let passages: [(Double, Double)] = (before > 0 ? [(-Double(before) * 0.8, -4)] : []) + (plan.cover > 0 ? [(0, Double(plan.cover))] : [])
        // The same key: 0.5 in the middle, one in three under 0.4; six steps apart: 0.1.
        let least = apart.map { $0 <= 1 } ?? false ? 0.1 : 0.4
        for (a, b) in passages {
            if let alike = likeness(take, max(0, take.drop + Int(clock.sample(a))), take.drop + Int(clock.sample(b))), alike < least {
                return [String(format: "melodies that do not go together (%.2f)", alike)]
            }
        }
        return []
    }

    /// Where they meet, by ear alone: in common, and more than with either track a semitone off.
    private static func agreement(_ take: DJTake, _ match: DJMatch) -> [String] {
        let clock = take.clock
        let from = max(0, take.drop + Int(clock.sample(-Double(take.plan.beats) * 0.8))), to = take.drop + Int(clock.sample(Double(match.ride * 3 / 4)))
        func notes(_ x: DJSamples, from: Int, to: Int, held: Bool) -> [Double]? { Self.notes(x, clock, from, to, held: held) }
        guard let ours = notes(take.outgoing, from: from, to: to, held: true), let theirs = notes(take.incoming, from: from, to: to, held: true) else { return [] }
        let turned = [0, 1, 11].map { up in DJCues.correlation(ours, (0..<12).map { theirs[($0 + up) % 12] }) }
        if turned[0] < DJMeeting.agreeing || turned[0] < max(turned[1], turned[2]) + 0.1 { return [String(format: "melodies that do not go together (%.2f, a semitone off %.2f)", turned[0], max(turned[1], turned[2]))] }
        // A second opinion once both are at full level, on all that sounds and not only what is held: no more than four other keys would do better.
        // Seven seconds at least, or there is not enough to tell: from a little before, on a short ride.
        let both = max(from, min(take.drop, to - Int(7 * clock.rate)))
        if let ours = notes(take.outgoing, from: both, to: to, held: false), let theirs = notes(take.incoming, from: both, to: to, held: false) {
            let turned = (0..<12).map { up in DJCues.correlation(ours, (0..<12).map { theirs[($0 + up) % 12] }) }, better = turned.count { $0 > turned[0] }
            if better > 4 { return ["melodies that do not go together (\(better) other keys would do better)"] }
        }
        // What is held then must agree by itself: a good way in does not make up for it.
        let end = take.drop + Int(clock.sample(Double(match.ride))), whole = max(from, min(take.drop, end - Int(7 * clock.rate)))
        if let ours = notes(take.outgoing, from: whole, to: end, held: true), let theirs = notes(take.incoming, from: whole, to: end, held: true) {
            let alike = DJCues.correlation(ours, theirs)
            if alike < DJMeeting.agreeing { return [String(format: "melodies that do not go together (%.2f at full level)", alike)] }
        }
        return []
    }

    /// How much the two sides play the same notes there, -1 to 1; nil: too short to tell.
    private static func likeness(_ take: DJTake, _ from: Int, _ to: Int) -> Double? {
        guard let ours = notes(take.outgoing, take.clock, from, to), let theirs = notes(take.incoming, take.clock, from, to) else { return nil }
        return DJCues.correlation(ours, theirs)
    }

    /// The twelve notes of one side there, above its bass.
    private static func notes(_ x: DJSamples, _ clock: DJClock, _ from: Int, _ to: Int, held: Bool = false) -> [Double]? {
        let every = max(1, Int(clock.rate / 5500)), low = DJEffects.low(x[from..<to], cutoff: 2000, rate: clock.rate)
        return DJCues.notes(DJSamples(stride(from: 0, to: low.count, by: every).map { low[$0] }), rate: clock.rate / Double(every), lowest: 160, step: 1024, held: held)
    }

    /// A drop whose kick and bass come in alone is as full as what follows, or
    /// nearly, with the outgoing's melody over it: else the floor hears a hole where it was promised a drop.
    private static func full(_ take: DJTake) -> [String] {
        let plan = take.plan, clock = take.clock
        guard plan.cover > 0 else { return [] }
        let high = DJEffects.section(highPass: true, cutoff: 2000, q: 0.7071, rate: clock.rate)
        func level(_ x: DJSamples, _ from: Int, _ beats: Int) -> Float {
            let a = take.drop + Int(clock.sample(Double(from))), b = min(x.count, take.drop + Int(clock.sample(Double(from + beats))))
            return b > a ? DJEffects.energy(DJEffects.filter(x[a..<b], high), 0, b - a) : 0
        }
        let after = DJEffects.dB(level(take.incoming, plan.cover, 8))
        for from in stride(from: 0, to: plan.cover, by: 8) {
            let missing = after - DJEffects.dB(level(take.incoming, from, 8) + level(take.outgoing, from, 8))
            // Its own kicks stay out of the way: no flam can be heard with them.
            let hits = (from..<from + 8).map { beat -> Double in
                let a = take.drop + Int(clock.sample(Double(beat)) - 0.01 * clock.rate), b = a + Int(0.04 * clock.rate)
                return DJEffects.dB(DJEffects.energy(take.outgoing, a, b)) - DJEffects.dB(DJEffects.energy(take.incoming, a, b))
            }
            if let loud = hits.max(), loud > -8 { return [String(format: "two kicks on a bare drop, %.1f dB apart", -loud)] }
            if missing > 6 { return [String(format: "a bare drop, %.1f dB of highs missing", missing)] }
        }
        return []
    }

    private static func limiter(_ take: DJTake) -> [String] {
        let g = take.limiter, step = DJCurve.step, quiet = Int(0.06 * take.clock.rate) / step + 1
        guard let lowest = g.min(), lowest < 1 else { return [] }
        var faults: [String] = []
        if g.prefix(quiet).contains(where: { $0 < 1 }) { faults.append("limiter at the handover") }
        let after = (take.drop + Int(take.clock.sample(Double(take.plan.tail)))) / step
        if after < g.count, g[after...].contains(where: { $0 < 1 }) { faults.append("limiter at the seam") }
        let mean = g.map { 20 * log10(Double($0)) }.reduce(0, +) / Double(g.count)
        if lowest < 0.7079 || mean < -1 { faults.append(String(format: "limiter %.1f dB", 20 * log10(Double(lowest)))) }
        return faults
    }

    /// Nothing drags over the drop.
    private static func tails(_ take: DJTake) -> [String] {
        let from = take.drop + Int(0.1 * take.clock.beat)
        var faults: [String] = []
        if take.plan.recipe != .doubleDrop, take.plan.match == nil {
            // A long blend rings on for two bars, well under what comes in.
            let rings = take.plan.recipe == .longBlend, cover = Double(take.plan.cover)
            // Over a bare drop, until it is full; its echo four beats more.
            let gone = cover > 0 ? take.drop + Int((cover + 0.1) * take.clock.beat) : from
            let still = max(rings ? take.drop + Int(8.1 * take.clock.beat) : from, cover > 0 ? take.drop + Int((cover + 4.1) * take.clock.beat) : from)
            for (x, name, from) in [(take.effects, "echo", still), (take.voice, "voice", from), (take.outgoing, "outgoing", gone)]
            where DJEffects.dB(DJEffects.energy(x, from, take.seam)) > -50 { faults.append("\(name) over the drop") }
            if rings, DJEffects.dB(DJEffects.energy(take.effects, from, still)) > DJEffects.dB(DJEffects.energy(take.incoming, from, still)) - 12 { faults.append("loud echo over the drop") }
        }
        let end = take.drop + Int(take.clock.sample(Double(take.plan.tail)))
        if [take.effects, take.outgoing].contains(where: { DJEffects.dB(DJEffects.energy($0, end, take.seam)) > -80 }) { faults.append("something left at the seam") }
        return faults
    }
}
