import Foundation

/// A piece of a deck placed on the timeline: `from` in the deck's own beats
/// (0: what falls on the drop when nothing is moved), so a cut whose `from`
/// is its `at` is the track running on.
struct DJCut: Equatable {
    var at: Double
    var from: Double
    var beats: Double
    /// Seconds of fade at its end: longer on a voice.
    var release = 0.003
}

struct DJSend: Equatable {
    /// Open to the effect from … to; the effect itself is shut at `until`.
    var from: Double
    var to: Double
    var until: Double
    /// Beats between two repeats.
    var delay: Double
    var feedback: Double
    var level: Double
    var lowCut = 250.0
    var highCut = 6000.0
    /// Seconds of room instead of an echo.
    var room: Double?
}

/// One player of the DJ, with its channel of the mixer.
struct DJLane: Equatable {
    /// `cue`: the incoming track on a third player, for loops and hot cues.
    enum Deck { case outgoing, incoming, cue, voice }

    var deck: Deck
    var cuts: [DJCut]
    var gain = DJCurve([(0, 0)])
    var low: DJCurve?
    var mid: DJCurve?
    var high: DJCurve?
    var highPass: DJCurve?
    var sends: [DJSend] = []
}

/// The incoming's phrase once cleaned: 0 is where the voice comes in.
struct DJPhrase: Equatable {
    var beats: Double
    /// Its strongest short word, a beat at most.
    var word: Double
    var wordBeats: Double
}

/// What each player does, beat by beat: the recipes.
enum DJScore {
    private static let off = -80.0

    /// `open`: beat where the bridge starts. `hook`: the outgoing bar worth looping, from its place on the timeline.
    static func lanes(_ plan: DJPlan, open: Double, hook: Double?, phrase: DJPhrase?) -> [DJLane] {
        var random = DJRandom(plan.seed)
        let n = Double(plan.beats), tail = Double(DJPlanner.tail(plan.recipe)) + 1
        let running = { (to: Double) in DJCut(at: open, from: open, beats: to - open) }
        // The incoming alone, from its drop.
        let slam = DJLane(deck: .incoming, cuts: [DJCut(at: 0, from: 0, beats: tail)])

        switch plan.recipe {
        case .bassSwap:
            let end = random.pick([[(1.0, 3)], [(1, 2), (0.5, 2)], [(2, 1), (1, 1)], [(0.75, 4)]])
            let build = DJLane(deck: .incoming, cuts: [DJCut(at: -n, from: -n, beats: n + tail)],
                               gain: DJCurve([(-n, -18), (-n / 2, -6), (-8, 0)]), low: killed(until: 0),
                               highPass: DJCurve([(-n, 400), (-8, 120), (0, 120), (0, 20)]))
            var out = DJLane(deck: .outgoing, cuts: [running(-4)] + roll(from: -4, to: -1, source: -4, steps: end),
                             gain: DJCurve([(-4, 0), (-1, -6)]), low: killed(from: -8), mid: DJCurve([(-n, 0), (-16, -9)]),
                             highPass: DJCurve([(-16, 20), (-8, 100), (-4, 300), (-1, 800)]))
            if random.unit() < 0.5 { out.sends = [DJSend(from: -2, to: -1, until: 0, delay: 0.5, feedback: 0.4, level: -4, lowCut: 400)] }
            return [out, build]

        case .rollSlam:
            let gap = random.pick([0.5, 0.5, 1, 0])
            let ladder: [(Double, Int)] = random.pick([
                [(4, 2), (2, 2), (1, 2), (0.5, 2), (0.25, 8)],
                [(4, 2), (2, 2), (1, 2), (0.5, 8)],
                [(4, 1), (2, 2), (1, 4), (0.5, 4), (0.25, 8)],
                [(4, 2), (0.75, 4), (1, 2), (0.5, 3), (0.25, 8)],
            ])
            return [DJLane(deck: .outgoing, cuts: [running(-16)] + roll(from: -16, to: -gap, source: hook ?? -16, steps: ladder),
                           gain: DJCurve([(-8, 0), (-4, -2), (-gap, -6)]), low: killed(from: -8),
                           highPass: DJCurve([(-16, 20), (-8, 120), (-4, 250), (-2, 450), (-gap, gap == 1 ? 600 : 900)])), slam]

        case .vocalTease:
            guard let phrase else { return [] }
            let second = n == 48 ? -32.0 : -24.0
            let whole = min(phrase.beats, 8)
            var cuts = [DJCut(at: -n, from: 0, beats: whole, release: 0.03), DJCut(at: second, from: 0, beats: whole, release: 0.03)]
            let hits = random.pick([[-16.0, -12, -8, -6, -4, -3, -2, -1.5, -1], [-16, -12, -8, -6, -4, -3.25, -2.5, -1.75, -1],
                                    [-16, -14, -12, -8, -6, -4, -3, -2, -1.5, -1]])
            for (i, hit) in hits.enumerated() {
                let room = (i + 1 < hits.count ? hits[i + 1] : -0.05) - hit
                cuts.append(DJCut(at: hit, from: phrase.word, beats: min(phrase.wordBeats, room), release: 0.05))
            }
            let voice = DJLane(deck: .voice, cuts: cuts, gain: DJCurve([(-n, -8), (second, -8), (second, -5), (-16, -5), (-16, -3), (-1, -3), (-1, 0)]),
                               highPass: DJCurve([(0, 200)]),
                               sends: [DJSend(from: -n, to: -1, until: 0, delay: 0.5, feedback: 0.45, level: -10, lowCut: 300)])
            let out = DJLane(deck: .outgoing, cuts: [running(-4)] + roll(from: -4, to: -1, source: -4, steps: [(1, 3)]),
                             gain: DJCurve([(-8, 0), (-4, -5), (-1, -10)]), low: killed(from: -8), mid: DJCurve([(-n, 0), (-n + 4, -3), (-20, -3), (-16, -6)]),
                             highPass: DJCurve([(-16, 20), (-8, 250), (-4, 500), (-1, 900)]))
            return [out, voice, slam]

        case .echoOut:
            let delay = random.pick([1.0, 1, 0.75, 0.5])
            let out = DJLane(deck: .outgoing, cuts: [running(-4)], low: killed(from: -8), highPass: DJCurve([(-12, 20), (-4, 200)]),
                             sends: [DJSend(from: -4 - delay, to: -4, until: -0.25, delay: delay, feedback: pow(0.66, delay), level: 2, lowCut: 180),
                                     DJSend(from: -5, to: -4, until: -0.25, delay: 0, feedback: 0, level: -15, room: 1.5)])
            // Under the echo, the last bar of the incoming's build, when it has one.
            guard plan.pickup > -20 else { return [out, slam] }
            return [out, DJLane(deck: .incoming, cuts: [DJCut(at: -4, from: -4, beats: 4 + tail)], gain: DJCurve([(-4, -14), (-1, -4), (0, -4), (0, 0)]),
                                low: killed(until: 0), highPass: DJCurve([(-4, 250), (0, 250), (0, 20)]))]

        case .loopRide:
            let half = -n / 2, from = hook ?? 0, length = plan.loop
            // Its build may be next to silent: the loop then rolls on, thinner and thinner.
            let end = plan.pickup > -14 ? -4 : -1.0
            let ride = DJLane(deck: .cue, cuts: roll(from: -n, to: end, source: from, steps: [(length, Int((n - 16) / length)), (4, 2), (2, 2), (1, 2), (0.5, 2)]),
                              gain: DJCurve([(-n, -15), (half, -7), (half, -1), (-8, -1), (-4, -4), (-1, -9)]),
                              low: DJCurve([(half, off), (half, 0), (-4, 0), (-4, off)]),
                              highPass: DJCurve([(-n, 500), (half, 200), (half, 20), (-8, 20), (-4, 200), (-1, 700)]))
            let out = DJLane(deck: .outgoing, cuts: [running(-4)], gain: DJCurve([(half, 0), (half, -8), (-4, -14)]), low: killed(from: half),
                             highPass: DJCurve([(half, 20), (half, 180), (-4, 700)]))
            let build = DJLane(deck: .incoming, cuts: [DJCut(at: -16, from: -16, beats: 16 + tail)],
                               gain: DJCurve([(-16, -8), (-4, -1), (0, -1), (0, 0)]), low: killed(until: 0))
            return [out, ride, build]

        case .hotCueTrade:
            let turns = [(-24.0, 4.0), (-12, 4), (-6, 2), (-3, 1)]
            var cuts = [running(-24)], at = -24.0
            for (i, turn) in turns.enumerated() {
                at = turn.0 + turn.1
                // The outgoing ran on meanwhile, unheard: its phrase stays whole.
                if i + 1 < turns.count { cuts.append(DJCut(at: at, from: at, beats: turns[i + 1].0 - at)) }
            }
            let stabs = stride(from: -2.0, to: -0.6, by: 0.5).map { DJCut(at: $0, from: 0, beats: 0.5) }
            let thin = DJCurve([(-8, 20), (-4, 60), (-2, 160), (-0.5, 400)])
            return [DJLane(deck: .outgoing, cuts: cuts, gain: DJCurve([(-4, 0), (-2, -3)]), low: killed(from: -4), highPass: thin),
                    DJLane(deck: .cue, cuts: turns.map { DJCut(at: $0.0, from: 0, beats: $0.1) } + stabs, gain: DJCurve([(-4, 0), (-2, -3)]),
                           low: killed(from: -4), highPass: thin), slam]

        case .doubleDrop:
            let out = DJLane(deck: .outgoing, cuts: [running(28)], gain: DJCurve([(-8, 0), (0, -5), (16, -5), (28, -10)]), low: killed(from: -8),
                             mid: DJCurve([(0, 0), (0, -4)]), highPass: DJCurve([(-8, 20), (0, 200), (0, 300), (16, 300), (28, 900)]),
                             sends: [DJSend(from: 27, to: 28, until: 32, delay: 0.5, feedback: 0.5, level: -3, lowCut: 500)])
            let build = DJLane(deck: .incoming, cuts: [DJCut(at: -n, from: -n, beats: n + tail)],
                               gain: DJCurve([(-n, -12), (-8, -4), (0, -4), (0, 0)]), low: killed(until: 0), highPass: DJCurve([(-n, 250), (0, 250), (0, 20)]))
            return [out, build]

        case .fakeDrop:
            let gap = random.pick([0.5, 1.0])
            let out = DJLane(deck: .outgoing, cuts: [running(-16)], low: killed(from: -20), mid: DJCurve([(-n, 0), (-20, -9)]),
                             highPass: DJCurve([(-n, 20), (-24, 100), (-16, 600)]))
            // Its build, the false drop in its place, then what is left of the build.
            let build = DJLane(deck: .incoming, cuts: [DJCut(at: -n, from: -n, beats: n - 16), DJCut(at: -8, from: -8, beats: 8 - gap),
                                                       DJCut(at: 0, from: 0, beats: tail)],
                               gain: DJCurve([(-n, -9), (-16, 0), (-8, -4), (0, -2), (0, 0)]), low: killed(until: 0),
                               highPass: DJCurve([(-n, 250), (0, 120), (0, 20)]))
            var chops = [DJCut(at: -16, from: 0, beats: 2), DJCut(at: -14, from: 0, beats: 1), DJCut(at: -12, from: 0, beats: 1), DJCut(at: -10, from: 0, beats: 1)]
            chops += roll(from: -8, to: -gap, source: 0, steps: [(2, 1), (1, 3), (0.5, 4), (0.25, 4)])
            let cue = DJLane(deck: .cue, cuts: chops, gain: DJCurve([(-16, 0), (-14, 0), (-8, -3), (-gap, -3)]), low: DJCurve([(0, off)]),
                             highPass: DJCurve([(-14, 250), (-8, 500), (-gap, 900)]),
                             sends: [DJSend(from: -14, to: -9, until: -8, delay: 0.5, feedback: 0.4, level: -5, lowCut: 400)])
            return [out, build, cue]
        }
    }

    private static func killed(until beat: Double) -> DJCurve { DJCurve([(beat, off), (beat, 0)]) }
    private static func killed(from beat: Double) -> DJCurve { DJCurve([(beat, 0), (beat, off)]) }

    /// Loops one after the other from the same start, the last step going on until `to`.
    static func roll(from: Double, to: Double, source: Double, steps: [(Double, Int)]) -> [DJCut] {
        var cuts: [DJCut] = [], at = from
        for (i, (beats, times)) in steps.enumerated() {
            var left = i == steps.count - 1 ? Int.max : times
            while left > 0, at < to - 0.01 {
                cuts.append(DJCut(at: at, from: source, beats: min(beats, to - at)))
                at += beats
                left -= 1
            }
        }
        return cuts
    }
}

extension DJPlan {
    /// Beats of the incoming loop, for `loopRide`.
    var loop: Double { (DJPlanner.hook(incoming)?.beats ?? 4) >= 8 ? 8 : 4 }

    /// Level of the incoming's last bar before its drop, in dB against its groove.
    var pickup: Double {
        let at = Int(incoming.beat(at: drop).rounded()), bar = incoming.level[(max(0, at - 4)..<max(4, at)).clamped(to: incoming.level.indices)]
        return bar.isEmpty ? -60 : Double(bar.reduce(0, +)) / Double(bar.count) - Double(incoming.groove)
    }
}
