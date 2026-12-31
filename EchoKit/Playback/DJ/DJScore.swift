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
    /// The record slows down to a stop over the cut.
    var brake = false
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
    /// Saturation, in dB (0 and below: off): how far its level is pushed into the curve, itself unchanged.
    var drive: DJCurve?
    /// Laid on the outgoing's own beats while its tempo still changes: they speed up with it.
    var follows = false
}

/// The incoming's phrase once cleaned: 0 is where the voice comes in.
struct DJPhrase: Equatable {
    var beats: Double
    /// Its strongest short word, a beat at most.
    var word: Double
    var wordBeats: Double
}

/// What each player does, beat by beat: the recipes. In each the bass goes
/// for 4, 8 or 16 beats, never more, and comes back all at once on the drop.
enum DJScore {
    private static let off = -80.0

    /// When the incoming answers in `hotCueTrade`, and for how many beats: one long question and answer, or a quicker exchange.
    static let trades: [[(Double, Double)]] = [[(-24, 4), (-16, 4), (-8, 4)], [(-28, 4), (-20, 4), (-14, 2), (-10, 2), (-6, 2)]]

    /// `open`: beat where the bridge starts. `roll`: the outgoing bars worth looping, from their place on the timeline.
    static func lanes(_ plan: DJPlan, open: Double, roll bars: Double?, phrase: DJPhrase?) -> [DJLane] {
        let lanes = moves(plan, open: open, roll: bars, phrase: phrase)
        return lanes.isEmpty ? [] : lanes + (cover(plan).map { [$0] } ?? [])
    }

    private static func moves(_ plan: DJPlan, open: Double, roll bars: Double?, phrase: DJPhrase?) -> [DJLane] {
        var random = DJRandom(plan.seed)
        let n = Double(plan.beats), tail = Double(plan.tail) + 1
        let running = { (to: Double) in Self.running(plan, from: open, to: to) }
        // The incoming alone, from its drop.
        let slam = DJLane(deck: .incoming, cuts: [DJCut(at: 0, from: 0, beats: tail)])

        switch plan.recipe {
        // The crowd hears the next track's build grow over a kick it knows; the energy rises from halfway, for good on the drop.
        case .bassSwap:
            let kill = random.pick(n == 16 ? [4.0, 8] : [4, 8, 16, 16])
            let end = random.pick([[(1.0, 3)], [(1, 2), (0.5, 2)], [(2, 1), (1, 1)], [(0.75, 4)]])
            // A build already as loud as a drop is held back, for the drop to be one.
            let top = plan.pickup > -7 ? -4.0 : 0
            let build = DJLane(deck: .incoming, cuts: [DJCut(at: -n, from: -n, beats: n + tail)],
                               gain: DJCurve([(-n, -18), (-n / 2, -6), (-n / 4, top / 2), (-4, top), (0, top), (0, 0)]), low: killed(until: 0),
                               highPass: DJCurve([(-n, 400), (-n / 4, 120), (0, 120), (0, 20)]))
            var out = DJLane(deck: .outgoing, cuts: running(-4) + roll(from: -4, to: -1, source: plan.source(-4), steps: end),
                             gain: DJCurve([(-4, 0), (-1, -6)]), low: killed(from: -kill), mid: DJCurve([(-n, 0), (-n / 2, -9)]),
                             highPass: thinner(from: -kill, to: -1, 800))
            if random.unit() < 0.5 { out.sends = [DJSend(from: -2, to: -1, until: 0, delay: 0.5, feedback: 0.4, level: -4, lowCut: 400)] }
            return [out, build]

        // A bar everyone just danced to, tighter and tighter: the energy rises with each halving.
        case .rollSlam:
            guard let bars else { return [] }
            let gap = random.pick([0.5, 0.5, 1, 0]), kill = random.pick([4.0, 8, 8, 16])
            let ladder: [(Double, Int)] = n > 16 ? random.pick([
                [(8, 2), (4, 2), (2, 2), (1, 2), (0.5, 8)],
                [(8, 1), (4, 3), (2, 4), (1, 2), (0.5, 4), (0.25, 8)],
            ]) : random.pick([
                [(4, 2), (2, 2), (1, 2), (0.5, 2), (0.25, 8)],
                [(4, 2), (2, 2), (1, 2), (0.5, 8)],
                [(4, 1), (2, 2), (1, 4), (0.5, 4), (0.25, 8)],
                [(4, 2), (0.75, 4), (1, 2), (0.5, 3), (0.25, 8)],
                [(4, 2), (2, 1), (1, 2), (1 / 3.0, 12)],
            ])
            // The filter takes most of the level away: the fader gives some back, or the roll is hardly heard.
            return [DJLane(deck: .outgoing, cuts: running(-n) + roll(from: -n, to: -gap, source: bars, steps: ladder),
                           gain: DJCurve([(-4, 0), (-2, 2), (-gap, 2)]), low: killed(from: -kill),
                           highPass: thinner(from: -kill, to: -gap, gap == 1 ? 450 : 700)), slam]

        // A voice nobody knows yet over the beat they do, then one word hammered: the energy rises as it speeds up.
        case .vocalTease:
            guard let phrase else { return [] }
            let kill = random.pick([4.0, 8, 16])
            // Counted on the outgoing's beats when it keeps its tempo: the words last as long as they do.
            let tempo = DJTempo(from: plan.outgoing, to: plan.incoming), own = tempo.rate == nil ? plan.incoming.beat / tempo.beat : 1
            let second = n == 48 ? -32.0 : -24.0
            let whole = min(phrase.beats * own, 8)
            var cuts = [DJCut(at: -n, from: 0, beats: whole, release: 0.03), DJCut(at: second, from: 0, beats: whole, release: 0.03)]
            let hits = random.pick([[-16.0, -12, -8, -6, -4, -3, -2, -1.5, -1], [-16, -12, -8, -6, -4, -3.25, -2.5, -1.75, -1],
                                    [-16, -14, -12, -8, -6, -4, -3, -2, -1.5, -1]])
            for (i, hit) in hits.enumerated() {
                let room = (i + 1 < hits.count ? hits[i + 1] : -0.05) - hit
                cuts.append(DJCut(at: hit, from: phrase.word, beats: min(phrase.wordBeats * own, room), release: 0.05))
            }
            let voice = DJLane(deck: .voice, cuts: cuts, gain: DJCurve([(-n, -8), (second, -8), (second, -5), (-16, -5), (-16, -3), (-1, -3), (-1, 0)]),
                               highPass: DJCurve([(0, 200)]),
                               sends: [DJSend(from: -n, to: -1, until: 0, delay: 0.5, feedback: 0.45, level: -10, lowCut: 300)])
            let out = DJLane(deck: .outgoing, cuts: running(-4) + roll(from: -4, to: -1, source: plan.source(-4), steps: [(1, 3)]),
                             gain: DJCurve([(-4, 0), (-4, -3), (-1, -8)]), low: killed(from: -kill),
                             mid: DJCurve([(-n, 0), (-n + 4, -3), (-20, -3), (-16, -6)]), highPass: thinner(from: -kill, to: -1, 900))
            return [out, voice, slam]

        // The last bar rings into the distance: a breath rather than a rise, everything falls on the drop.
        case .echoOut:
            let delay = random.pick([1.0, 1, 0.75, 0.5]), kill = random.pick([4.0, 8, 12])
            let out = DJLane(deck: .outgoing, cuts: running(-4), low: kill > 4 ? killed(from: -kill) : nil,
                             highPass: kill > 4 ? DJCurve([(-kill, 20), (-4, 200)]) : nil,
                             sends: [DJSend(from: -4 - delay, to: -4, until: -0.25, delay: delay, feedback: pow(0.66, delay), level: kill > 4 ? 4 : 2, lowCut: 180),
                                     DJSend(from: -5, to: -4, until: -0.25, delay: 0, feedback: 0, level: -15, room: 1.5)])
            // Under the echo, the last bar of the incoming's build, when it has one.
            guard plan.pickup > -20, plan.pickup < -3 else { return [out, slam] }
            return [out, DJLane(deck: .incoming, cuts: [DJCut(at: -4, from: -4, beats: 4 + tail)], gain: DJCurve([(-4, -14), (-1, -4), (0, -4), (0, 0)]),
                                low: killed(until: 0), highPass: DJCurve([(-4, 250), (0, 250), (0, 20)]))]

        // The next track is already breathing under the beat; a hand on the record for a beat, and the drop catches the fall.
        case .brake:
            let stop = random.pick([-1.0, -1, -0.75]), build = plan.build
            let out = DJLane(deck: .outgoing, cuts: running(stop) + [DJCut(at: stop, from: plan.source(stop), beats: -stop, release: 0.03, brake: true)],
                             gain: DJCurve([(stop, 0), (0, -3)]), low: killed(from: -4), mid: build > 0 ? DJCurve([(-n / 2, 0), (-4, -4)]) : nil,
                             highPass: thinner(from: -4, to: stop, 350),
                             sends: [DJSend(from: stop, to: 0, until: 0, delay: 0, feedback: 0, level: -12, room: 0.8)])
            guard build > 0 else { return [out, slam] }
            let top = plan.pickup > -7 ? -5.0 : -1
            return [out, DJLane(deck: .incoming, cuts: [DJCut(at: -build, from: -build, beats: build + tail)],
                                gain: DJCurve([(-build, -20), (-4, top - 3), (stop, top), (0, top), (0, 0)]), low: killed(until: 0),
                                highPass: DJCurve([(-build, 500), (-4, 200), (0, 200), (0, 20)]))]

        // The next track's own beat takes the floor halfway: the energy never drops until the last bars.
        case .loopRide:
            let half = -n / 2, from = bars ?? 0, length = plan.loop, kill = random.pick([4.0, 8])
            // Its build may be next to silent: the loop then rolls on, thinner and thinner.
            let end = plan.pickup > -14 ? -4 : -1.0
            let ride = DJLane(deck: .cue, cuts: roll(from: -n, to: end, source: from, steps: [(length, Int((n - 16) / length)), (4, 2), (2, 2), (1, 2), (0.5, 2)]),
                              gain: DJCurve([(-n, -15), (half, -7), (half, -1), (-8, -1), (-4, -4), (-1, -7)]),
                              low: DJCurve([(half, off), (half, 0), (-kill, 0), (-kill, off)]),
                              highPass: DJCurve([(-n, 500), (half, 200), (half, 20), (-kill, 20), (-4, kill > 4 ? 200 : 20), (-1, 700)]))
            let out = DJLane(deck: .outgoing, cuts: running(-4), gain: DJCurve([(half, 0), (half, -8), (-4, -14)]), low: killed(from: half),
                             highPass: DJCurve([(half, 20), (half, 180), (-4, 700)]))
            let build = DJLane(deck: .incoming, cuts: [DJCut(at: -16, from: -16, beats: 16 + tail)],
                               gain: DJCurve([(-16, -8), (-4, -1), (0, -1), (0, 0)]), low: killed(until: 0))
            return [out, ride, build]

        // The next track answers from behind, thin and far at first, nearer each time: the kick and the bass never change hands.
        case .hotCueTrade:
            let turns = random.pick(trades), first = turns[0].0
            var mids = [(first, 0.0)], levels: [(Double, Double)] = []
            for (i, turn) in turns.enumerated() {
                let end = turn.0 + turn.1, level = -12 + 10 * Double(i) / Double(turns.count - 1), share = -5 * Double(i + 1) / Double(turns.count)
                levels += [(turn.0, level), (end, level)]
                mids += [(turn.0, share), (end, share), (end, 0)] + (i + 1 < turns.count ? [(turns[i + 1].0, 0)] : [])
            }
            let stabs = stride(from: -2.0, to: -0.6, by: 0.5).map { DJCut(at: $0, from: 0, beats: 0.5) }
            let cue = DJLane(deck: .cue, cuts: turns.map { DJCut(at: $0.0, from: 0, beats: $0.1, release: 0.05) } + stabs, gain: DJCurve(levels),
                             low: DJCurve([(0, off)]), highPass: DJCurve([(first, 900), (-8, 300), (-0.5, 300)]),
                             sends: [DJSend(from: first, to: -2, until: 0, delay: 0.75, feedback: 0.4, level: -9, lowCut: 500)])
            return [DJLane(deck: .outgoing, cuts: running(-4) + roll(from: -4, to: -0.5, source: plan.source(-4), steps: [(1, 2), (0.5, 3)]),
                           gain: DJCurve([(-4, 0), (-0.5, -2)]), low: killed(from: -4), mid: DJCurve(mids), highPass: thinner(from: -4, to: -0.5, 400)), cue, slam]

        // Two builds at once, and the drop the crowd was waiting for with another one on top of it.
        case .doubleDrop:
            let kill = random.pick([4.0, 8])
            let out = DJLane(deck: .outgoing, cuts: running(28), gain: DJCurve([(-8, 0), (0, -5), (16, -5), (28, -10)]), low: killed(from: -kill),
                             mid: DJCurve([(0, 0), (0, -4)]), highPass: DJCurve([(-kill, 20), (0, 200), (0, 300), (16, 300), (28, 900)]),
                             sends: [DJSend(from: 27, to: 28, until: 32, delay: 0.5, feedback: 0.5, level: -3, lowCut: 500)])
            // Heard as much as the other from the first bars.
            let rise = rise(plan, from: -n, [(-n, -12), (-n * 3 / 4, -3), (-n / 4, 0), (0, 0)]) { _ in 0 }
            let build = DJLane(deck: .incoming, cuts: [DJCut(at: -n, from: -n, beats: n + tail)],
                               gain: DJCurve(rise + [(-4, min(rise.last!.1, -4)), (0, -4), (0, 0)]), low: killed(until: 0), highPass: DJCurve([(-n, 250), (0, 250), (0, 20)]))
            return [out, build]

        // Hands up for a drop that has no bass, chopped to pieces: the real one is worth twice as much.
        case .fakeDrop:
            let gap = random.pick([0.5, 1.0])
            // Kick and bass to the last beat before the trick.
            let out = DJLane(deck: .outgoing, cuts: running(-16), mid: DJCurve([(-n, 0), (-20, -6)]))
            // Its build, the false drop in its place, then what is left of the build.
            var build = DJLane(deck: .incoming, cuts: [DJCut(at: -n, from: -n, beats: n - 16), DJCut(at: -8, from: -8, beats: 8 - gap),
                                                       DJCut(at: 0, from: 0, beats: tail)],
                               gain: DJCurve([(-n, -9), (-16, 0), (-8, -4), (0, -2), (0, 0)]), low: killed(until: 0),
                               highPass: DJCurve([(-n, 250), (0, 120), (0, 20)]))
            var chops = [DJCut(at: -16, from: 0, beats: 2), DJCut(at: -14, from: 0, beats: 1), DJCut(at: -12, from: 0, beats: 1), DJCut(at: -10, from: 0, beats: 1)]
            chops += roll(from: -8, to: -gap, source: 0, steps: [(2, 1), (1, 3), (0.5, 4), (0.25, 4)])
            let cue = DJLane(deck: .cue, cuts: chops, gain: DJCurve([(-16, 0), (-14, 0), (-8, -3), (-gap, -3)]), low: DJCurve([(0, off)]),
                             highPass: DJCurve([(-14, 250), (-8, 400), (-gap, 700)]),
                             sends: [DJSend(from: -14, to: -9, until: -8, delay: 0.5, feedback: 0.4, level: -5, lowCut: 400)])
            guard plan.stays else { return [out, build, cue] }
            // The melody they know holds until the last bar: the next track's is behind it, never alone.
            let early = rise(plan, from: -n, [(-n, -16), (-20, -8), (0, -8)]) { $0 < -20 ? -6 * ($0 + n) / (n - 20) : -6 }.filter { $0.0 < -16 }
            build.gain = DJCurve(early.map { ($0.0, min($0.1, -4)) } + [(-16, min(early.last!.1, -4)), (-8, -6), (-4, -4), (0, -2), (0, 0)])
            let stay = DJLane(deck: .outgoing, cuts: Self.running(plan, from: -16, to: -4), gain: DJCurve([(-16, -2), (-8, -3), (-4, -8)]), low: DJCurve([(0, off)]),
                              highPass: DJCurve([(-16, 300), (-8, 400), (-4, 900)]),
                              sends: [DJSend(from: -5, to: -4, until: -gap, delay: 0.5, feedback: 0.5, level: -6, lowCut: 500)])
            return [out, stay, build, cue]

        // The wait and the riser are the track they know, the drop is another's: all the energy of its own build, and a surprise.
        case .dropSwap:
            let gap = random.pick([0, 0.5, 1.0])
            // One time in two, and always when no kick is left to count on, the
            // next track's first kick knocks through the end of the build; its
            // beat rolls up to the drop when that end is nearly silent.
            let usual = plan.outgoing.usualLoudness, silent = stride(from: -8.0, to: -1, by: 1).contains { plan.loudness($0, $0 + 1) < usual - 12 }
            let lost = plan.kicks(-16, 0) < 0.25
            let knocks = silent ? roll(from: -8, to: -gap, source: 0, steps: [(2, 2), (1, 2), (0.5, 4)])
                : random.unit() < 0.5 || lost ? [-8.0, -4, -2].map { DJCut(at: $0, from: 0, beats: 0.5, release: 0.05) } : []
            let out = DJLane(deck: .outgoing, cuts: running(-gap), gain: DJCurve([(-4, 0), (-1, -2)]), low: killed(from: -4),
                             highPass: thinner(from: -4, to: -gap, 350),
                             sends: gap > 0 ? [DJSend(from: -gap - 0.5, to: -gap, until: -0.1, delay: 0.25, feedback: 0.4, level: -4, lowCut: 400)] : [])
            // A slow end before a full beat: the rise is played, or the two have nothing to do with each other.
            if plan.isSlack { return driven(plan, out, gap: gap) + [slam] }
            guard !knocks.isEmpty else { return [out, slam] }
            return [out, DJLane(deck: .cue, cuts: knocks, gain: silent ? DJCurve([(-8, -6), (-1, -1)]) : DJCurve([(0, lost ? -1 : -5)]), low: DJCurve([(0, off)]),
                                highPass: DJCurve([(0, 180)])), slam]

        // Nobody knows where the next track starts: its melody grows out of the other's under the same kick, and one voice ties them.
        case .longBlend:
            let kill = random.pick([4.0, 8, 8, 16]), entry = -Double(plan.entry), top = plan.pickup > -7 ? -4.0 : 0
            // The outgoing's melody gives way little by little, and is never gone.
            let away = { (b: Double) in b < -n / 2 ? -4 * (b + n) / (n / 2) : -4 - 4 * min(1, (b + n / 2) / (n / 4)) }
            // Without a voice its own beat comes back whole now and then, a bar long.
            let returns = phrase == nil ? [min(-32, -n / 2), -24, -12].filter { $0 > -n && $0 + 4 <= -kill } : []
            var mid = DJCurve([(-n, 0)]), cuts: [DJCut] = [], at = open
            for back in returns {
                mid.points += [(back, away(back)), (back, -1), (back + 4, -1), (back + 4, away(back + 4))].map { (beat: $0.0, value: $0.1) }
                guard let hook = plan.reminder, plan.hold == 0 else { continue }
                cuts += [DJCut(at: at, from: at, beats: back - at), DJCut(at: back, from: hook, beats: 4)]
                at = back + 4
            }
            mid.points += [-n / 2, -n / 4, -4].filter { b in !returns.contains { $0 <= b && b <= $0 + 4 } }.map { (beat: $0, value: away($0)) }
            mid.points = mid.points.enumerated().sorted { ($0.element.beat, $0.offset) < ($1.element.beat, $1.offset) }.map(\.element)
            cuts += Self.running(plan, from: at, to: -4)
            let out = DJLane(deck: .outgoing, cuts: cuts + roll(from: -4, to: -1, source: plan.source(-4), steps: random.pick([[(1.0, 3)], [(2, 1), (1, 1)]])),
                             gain: DJCurve([(-4, 0), (-1, -5)]), low: killed(from: -kill), mid: mid, high: DJCurve([(-n / 2, 0), (-8, -4)]),
                             highPass: thinner(from: -kill, to: -1, 500),
                             // Its last bar rings on into the drop: their notes agree.
                             sends: [DJSend(from: -3, to: -1, until: 8, delay: 1, feedback: 0.6, level: -5, lowCut: 500, highCut: 4000)])
            let rise = rise(plan, from: entry, [(entry, -18), (entry * 7 / 8, -9), (entry * 3 / 4, -5), (entry / 2, -1), (entry / 4, 1), (0, 3)], under: away)
            let build = DJLane(deck: .incoming, cuts: [DJCut(at: entry, from: entry, beats: tail - entry)],
                               gain: DJCurve(rise + [(-4, min(rise.last!.1, top)), (0, top), (0, 0)]), low: killed(until: 0),
                               highPass: DJCurve([(entry, 350), (entry / 2, 150), (0, 150), (0, 20)]))
            guard let phrase, let singer = plan.singer else { return [out, build] }
            let words = words(plan, phrase)
            guard let first = words.first?.at else { return [out, build] }
            // A reminder goes away into its echo, an announcement comes nearer.
            let leaves = singer == .outgoing
            return [out, build, DJLane(deck: .voice, cuts: words, gain: DJCurve(leaves ? [(first, -4), (-16, -6), (-4, -11)] : [(first, -6), (-n / 2, -4), (-8, -3)]),
                                       highPass: DJCurve(leaves ? [(first, 200), (-16, 300), (-4, 600)] : [(first, 350), (-n / 2, 200)]),
                                       sends: [DJSend(from: first, to: -1, until: 0, delay: 0.75, feedback: leaves ? 0.6 : 0.5, level: leaves ? -5 : -8, lowCut: 300)])]

        // Two tracks that turn out to be one: the next one's beat slips under the kick they know, takes the bass
        // at the turn of the phrase, and what they knew rides on it, then goes away piece by piece.
        case .meeting:
            guard let match = plan.match else { return [] }
            let entry = -Double(match.entry), ride = Double(match.ride), own = { (b: Double) in match.bars(at: Int(b)).map { plan.body(Double($0), 8) } ?? plan.body(b, 8) }
            let struck = plan.kicks(in: -match.entry..<0) + (0..<match.ride).map(Double.init).filter(plan.answers)
            // Who is not leading makes way for each kick of the other, as under a compressor: they breathe together.
            func under(_ points: [(Double, Double)], from: Double = -.infinity, to: Double = .infinity) -> DJCurve {
                func level(_ b: Double) -> Double {
                    guard let next = points.firstIndex(where: { $0.0 > b }), next > 0 else { return points[b < points[0].0 ? 0 : points.count - 1].1 }
                    let a = points[next - 1], z = points[next]
                    return a.1 + (z.1 - a.1) * (b - a.0) / (z.0 - a.0)
                }
                let dips = struck.filter { $0 >= from && $0 < to }
                    .flatMap { b in [(-0.05, 0.0), (0, -5), (0.12, -5), (0.35, 0)].map { (b + $0.0, level(max(from, b + $0.0)) + $0.1) } }
                let kept = points.filter { p in !struck.contains { $0 >= from && $0 < to && $0 - 0.05 < p.0 && p.0 < $0 + 0.35 } || p.0 == from || p.0 == to }
                return DJCurve((kept + dips).enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map(\.element))
            }
            // The incoming's melodies against the outgoing's, whatever each has there: from a hint to as much.
            func over(_ b: Double) -> Double { let x = 1 - b / entry; return x < 0.25 ? -14 + 32 * x : x < 0.6 ? -6 + 12 * (x - 0.25) : -1.8 + 2 * (x - 0.6) }
            let rise = stride(from: entry, to: -1, by: 8).map { b -> (Double, Double) in
                let wanted = over(b + 4) + plan.bodies(b, b + 8).outgoing - own(b)
                return (b + 4, min(6, max(-24, wanted)))
            }
            let slid = max(entry, -n)
            var cuts = (entry < slid ? [DJCut(at: entry, from: entry, beats: slid - entry)] : []) + [DJCut(at: slid, from: slid, beats: tail - slid)]
            if match.loop != nil { cuts = stride(from: entry, to: 0, by: 8).map { DJCut(at: $0, from: Double(match.source(Int($0))), beats: 8) } }
            var lead = DJLane(deck: match.loop == nil ? .incoming : .cue, cuts: cuts, gain: under([(entry, rise[0].1 - 6)] + rise + [(0, rise.last!.1), (0, 0)], to: 0),
                              low: killed(until: 0), highPass: DJCurve([(entry, 350), (max(entry + 1, -n), 180), (0, 150), (0, 20)]))
            let half = plan.bodies(0, ride / 2), riding = min(0, max(-8, half.incoming - half.outgoing - 3))
            // It stays whole, or the moment would be over before it is enjoyed: it goes in a bar, two of a long one; at once
            // where the incoming opens up, thinned out by the filter just before.
            let pays = plan.pays, going = ride - (ride > 16 && !pays ? 8 : 4)
            // The basses change hands at once, the melodies over two bars.
            let ease = min(6, max(0, plan.body(0, 8) - own(-8) - rise.last!.1))
            let out = DJLane(deck: .outgoing, cuts: [DJCut(at: open, from: open, beats: ride - open)],
                             gain: under([(0, 0), (ride - 4, 0), (ride, pays ? -1 : -8)], from: 0), low: killed(from: 0),
                             mid: DJCurve([(0, 0), (8, riding), (going, riding), (ride, pays ? riding : riding - 12)]),
                             high: DJCurve([(0, 0), (8, riding / 2), (going, riding / 2), (ride, pays ? riding / 2 : riding / 2 - 6)]),
                             highPass: DJCurve([(0, 20), (0, 150), (going, 250), (ride, pays ? 600 : 1000)]))
            // A softer phrase of the incoming is held up at the level of its louder ones while the two are together, then let go;
            // not where it opens up as the outgoing leaves: that step up must be heard, and the outgoing leans into it.
            var beat = slam
            let top = pays ? 0 : plan.lift, held = [(0, top), (ride * 3 / 4, top), (ride, 0)]
            let eased = [(0.0, -ease), (8, 0)]
            if ease > 0.5 {
                if match.loop == nil { (lead.mid, lead.high) = (DJCurve([(0, 0)] + eased), DJCurve([(0, 0)] + eased)) } else { (beat.mid, beat.high) = (DJCurve(eased), DJCurve(eased)) }
            }
            if top > 0 {
                if match.loop == nil { lead.gain = DJCurve(lead.gain.points.dropLast().map { ($0.beat, $0.value) } + held) } else { beat.gain = DJCurve(held) }
            }
            return match.loop == nil ? [out, lead] : [out, lead, beat]
        }
    }

    /// The incoming's kick and bass come in alone: the outgoing's melody stays
    /// over them, thinned out, and leaves as the incoming's comes in.
    private static func cover(_ plan: DJPlan) -> DJLane? {
        guard plan.cover > 0, let from = plan.linger else { return nil }
        let end = Double(plan.cover)
        // As bright as the incoming will be. It ducks under each of its kicks:
        // its own are not heard with them, and there is room for both.
        let level = min(-1.5, max(-9, plan.brightness))
        let ducks = stride(from: 0.0, to: end, by: 1).flatMap { b -> [(Double, Double)] in
            let top = b < end - 4 ? level : level - (b - end + 5)
            return [(b, top - 15), (b + 0.15, top - 15), (b + 0.4, top), (b + 0.95, top)]
        }
        return DJLane(deck: .outgoing, cuts: from == 0 ? running(plan, from: 0, to: end) : roll(from: 0, to: end, source: from, steps: [(16, 1)]),
                      gain: DJCurve(ducks), low: DJCurve([(0, off)]),
                      highPass: DJCurve([(0, 450), (end - 8, 450), (end, 900)]),
                      sends: [DJSend(from: end - 1, to: end, until: end + 4, delay: 0.5, feedback: 0.5, level: -5, lowCut: 500)])
    }

    /// How far the outgoing is pushed at the end of a rise, about as dense then as a full beat, and the kick under it, in dB.
    private static let push = 12.0, knock = -1.5

    /// A plain kick comes in from afar under the end of the outgoing: one beat
    /// in two, then each, then closer and closer, its bass back until the last
    /// bar, while what is left of the track gets denser and rougher.
    private static func driven(_ plan: DJPlan, _ out: DJLane, gap: Double) -> [DJLane] {
        let end = -max(gap, 0.5), own = plan.knock
        let hits = stride(from: -32.0, to: -24, by: 2).map { ($0, 0.5) } + stride(from: -24.0, to: -8, by: 1).map { ($0, 0.5) }
            + stride(from: -8.0, to: -4, by: 0.5).map { ($0, 0.5) } + stride(from: -4.0, to: end, by: 0.25).map { ($0, 0.25) }
        var out = out
        out.drive = DJCurve([(-24, 0), (-4, push), (0, push)])
        // Its own kick when it has a clean one, bass and all: the incoming's has none before its drop.
        let kick = DJLane(deck: own == nil ? .cue : .outgoing, cuts: hits.map { DJCut(at: $0.0, from: own ?? 0, beats: 0.9 * $0.1, release: 0.05 * $0.1) },
                          gain: DJCurve([(-32, knock - 14), (-16, knock - 5), (-8, knock), (-4, knock - 2), (end, knock)]),
                          low: own == nil ? DJCurve([(0, off)]) : DJCurve([(-32, -12), (-16, -3), (-8, 0), (-4, 0), (-4, off)]),
                          high: DJCurve([(-32, -24), (-8, -6), (end, 0)]),
                          highPass: own == nil ? DJCurve([(0, 180)]) : thinner(from: -4, to: end, 350), follows: true)
        return [out, kick]
    }

    /// When the words of `longBlend` are heard, from the beats where nobody else
    /// sings: a reminder further and further apart, an announcement closer and closer.
    static func words(_ plan: DJPlan, _ phrase: DJPhrase) -> [DJCut] {
        let n = Double(plan.beats), leaves = plan.singer == .outgoing, zero = plan.incoming.beat(at: plan.drop)
        let lines = leaves ? [-40, -24] : Array(stride(from: -n, through: -32, by: 16)) + [-24, -16], hits = leaves ? [-12.0, -4] : [-n + 8, -12, -8, -6, -4]
        func sung(_ b: Double) -> Bool {
            let theirs = Int((zero + b + 0.01).rounded(.down))
            guard plan.voice(b, b + 1) < 0.3, b >= -Double(plan.entry), plan.incoming.vocal.indices.contains(theirs) else { return plan.voice(b, b + 1) >= 0.3 }
            // Its build is hardly heard at first.
            return plan.incoming.vocal[theirs] >= (b < -Double(plan.entry) * 7 / 8 ? Float(0.5) : 0.3)
        }
        // The next track is not announced while the other still sings.
        let last = leaves ? nil : stride(from: -1, through: -n, by: -1).first { plan.voice($0, $0 + 1) >= DJPlanner.voiced }
        let start = leaves ? -n * 3 / 4 : -n
        return (lines.map { ($0, 0, min(phrase.beats, 7.5), leaves ? 0.12 : 0.03) } + hits.map { ($0, phrase.word, min(phrase.wordBeats, 1), leaves ? 0.12 : 0.05) }).compactMap { at, from, beats, release in
            guard at >= start, at > last ?? -.infinity, !stride(from: at, to: at + beats, by: 1).contains(where: sung) else { return nil }
            return DJCut(at: at, from: from, beats: beats, release: release)
        }
    }

    /// The faders of a build that must be heard beside the outgoing: its
    /// melodies `wanted` dB over the other's, whatever each has there, phrase
    /// by half phrase. `under`: what the outgoing's are turned down by.
    private static func rise(_ plan: DJPlan, from: Double, _ wanted: [(Double, Double)], under: (Double) -> Double) -> [(Double, Double)] {
        func over(_ b: Double) -> Double {
            guard let next = wanted.firstIndex(where: { $0.0 > b }), next > 0 else { return wanted[b <= from ? 0 : wanted.count - 1].1 }
            let a = wanted[next - 1], z = wanted[next]
            return a.1 + (z.1 - a.1) * (b - a.0) / (z.0 - a.0)
        }
        let halves = stride(from: from, to: -7, by: 8).map { b -> (Double, Double) in
            let level = plan.bodies(b, b + 8), middle = b + 4
            return (middle, min(4, max(-24, over(middle) + level.outgoing + under(middle) - level.incoming)))
        }
        return [(from, min(halves[0].1, max(-24, halves[0].1 - 8)))] + halves.dropLast() + [(-6, halves[halves.count - 1].1)]
    }

    /// The outgoing as it runs, its last 16 beats over again once its beat has stopped (`DJPlan.hold`).
    private static func running(_ plan: DJPlan, from open: Double, to end: Double) -> [DJCut] {
        let held = -Double(plan.hold)
        guard plan.hold > 0, end > held else { return [DJCut(at: open, from: open, beats: end - open)] }
        var cuts = open < held ? [DJCut(at: open, from: open, beats: held - open)] : [], at = max(open, held)
        while at < end {
            // Up to where the 16 start over.
            let into = (at - held).truncatingRemainder(dividingBy: 16), beats = min(16 - into, end - at)
            cuts.append(DJCut(at: at, from: held - 16 + into, beats: beats))
            at += beats
        }
        return cuts
    }

    /// The filter knob, turned up from the beat the bass goes.
    private static func thinner(from: Double, to: Double, _ hz: Double) -> DJCurve {
        DJCurve(from < -4 ? [(from, 20), (-4, min(300, hz / 2)), (to, hz)] : [(from, 20), (to, hz)])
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
    var loop: Double { (DJPlanner.hook(incoming, after: drop)?.beats ?? 4) >= 8 ? 8 : 4 }

    /// Beats of the incoming's build, without a kick, that can be heard under the outgoing: 0 when there is none, or no common tempo. For `brake`.
    var build: Double {
        guard DJTempo(from: outgoing, to: incoming).rate != nil, pickup > -20 else { return 0 }
        let at = Int(incoming.beat(at: drop).rounded()), long = incoming.kick[..<min(at, incoming.kick.count)].reversed().prefix { !$0 }.count
        return Double(min(beats, long / 4 * 4))
    }

    /// The incoming's highs once it is full against those of the outgoing over its drop, each beside its track's usual loudness, in dB.
    var brightness: Double {
        let ours = Array(Set((0..<cover).flatMap { beats(lingering(Double($0)), lingering(Double($0)) + 1) }))
        guard let theirs = incoming.full?.highs, let own = outgoing.uppers(ours)?.highs else { return 0 }
        return (theirs - incoming.usualLoudness) - (own - outgoing.usualLoudness)
    }

    /// Level of the incoming's last bar before its drop, in dB against its groove.
    var pickup: Double {
        let at = Int(incoming.beat(at: drop).rounded()), bar = incoming.level[(max(0, at - 4)..<max(4, at)).clamped(to: incoming.level.indices)]
        return bar.isEmpty ? -60 : Double(bar.reduce(0, +)) / Double(bar.count) - Double(incoming.groove)
    }
}
