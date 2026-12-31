import Foundation

/// How two tracks become one around the incoming's drop (`DJMeeting`).
public struct DJMatch: Equatable, Sendable {
    /// Beats before the drop from which the incoming is heard.
    public var entry: Int
    /// Beats after it that the outgoing stays, its bass gone: up to a phrase the incoming holds on its own.
    public var ride: Int
    /// Before the drop, bars of the incoming's beat over and over: where the first ones start, in beats from its drop. nil: it runs on by itself.
    public var loop: Int?
    /// Those that follow one another up to the drop, eight beats each; empty: `loop` all along.
    public var lead: [Int] = []
    /// The outgoing's pitch goes with its tempo, as on a turntable: a semitone up or down, which brings it to the incoming's notes.
    public var pitched: Bool
    /// Semitones the outgoing is moved by while its tempo changes, its speed apart: -1, 0 or 1.
    public var tune = 0
    /// What the moment is worth: the higher the better.
    public var fit: Double
    var worth = Worth()

    /// The moment both play, foreseen from the two analyses, against either track alone just before and just after.
    struct Worth: Equatable, Sendable {
        /// LU, strikes per beat, dB above 600 Hz: each against the better of the two.
        var louder = 0.0, hits = 0.0, fuller = 0.0
        /// Notes in common, and with either track a semitone off.
        var notes = 0.0, beside = 0.0
        /// How far apart the kicks strike, in ms: in the middle, nine in ten.
        var kick = 0.0, stray = 0.0
        /// How alike they strike over a bar.
        var rhythm = 0.0
        /// The lowest bar, against the outgoing's groove.
        var low = 0.0
        /// How much the music changes as the bass changes hands, among the changes of the two tracks alone: 0 the least, 1 the most.
        var step = 0.0
        /// Share of the incoming's beats fallen back in the seconds after the outgoing has left (`DJMeeting.enjoyed`).
        var fallen = 0.0
        /// The same as `step` as the outgoing leaves; 0 where the incoming opens up there: that one is meant to be heard.
        var leave = 0.0
    }

    public init(entry: Int, ride: Int, loop: Int?, pitched: Bool = false, fit: Double) {
        self.entry = entry
        self.ride = ride
        self.loop = loop
        self.pitched = pitched
        self.fit = fit
    }

    /// Where the bars heard at that beat before the drop start, in beats from the incoming's; nil: it runs on by itself.
    func bars(at beat: Int) -> Int? { loop.map { lead.isEmpty ? $0 : lead[max(0, min(lead.count - 1, (beat + entry) / 8))] } }
    /// The incoming's beat heard at that one, both counted from the drop.
    func source(_ beat: Int) -> Int { beat < 0 ? bars(at: beat).map { $0 + (beat + entry) % 8 } ?? beat : beat }
}

/// Looks for the strongest moment two tracks can make together: every phrase
/// of one on every phrase of the other, each time the level, the strikes, the
/// fullness and the notes their sum will have. The render has the last word (`DJCheck`).
struct DJMeeting {
    struct Shape: Equatable {
        /// Beats from which the incoming is heard, at one tempo before the drop, of slide before them.
        var entry: Int, steady: Int, ramp: Int
    }

    struct Place {
        /// The beats of each file that fall on the drop.
        var ours: Int, theirs: Int
        var shape: Shape
        var match: DJMatch
    }

    /// How much the notes of the two must have in common, at least (the same key: 0.7 in the middle; six steps apart: -0.2).
    static let agreeing = 0.15
    /// How much louder than the phrase it comes in on the incoming may be once alone, for the outgoing to stay at that level, in dB.
    static let mostLift = 1.5
    /// How far up among the changes of the two tracks alone a hand-over is foreseen: over it, three renders in four show it plainly (`DJCheck.step` hears the others).
    static let mostStep = 0.7
    /// Under it, better no meeting.
    static let least = 0.3
    /// Seconds during which the two may be heard, at most; and when the outgoing rides up to where the incoming opens up.
    static let longest = 32.0, longestToPayoff = 40.0
    /// Once alone, the incoming never falls back by more than that many dB for two phrases: a groove moves by one or two,
    /// a break takes four at least. One that comes later is its own music, marked down up to `enjoyed` seconds.
    static let fallen = 2.5, held = 32, enjoyed = 20.0

    /// What rises by that much is a strike, in twentieths of a dB (`DJTrack.rhythm`): 3 dB.
    static let strike: UInt8 = 60

    let out: Passages, inc: Passages, tempo: DJTempo

    init?(from out: DJTrack, to inc: DJTrack, tempo: DJTempo) {
        // Beat for beat: a track counted at half its tempo has other phrases.
        guard tempo.rate != nil, abs(tempo.beat - out.beat) < 1e-9, let ours = Passages(out), let theirs = Passages(inc) else { return nil }
        (self.out, self.inc, self.tempo) = (ours, theirs, tempo)
    }

    /// Whether the incoming opens up as the outgoing leaves, `ride` beats after that one: 3 dB more above 600 Hz, or 1.5 louder.
    static func pays(_ track: DJTrack, _ n: Int, _ ride: Int) -> Bool {
        func high(_ beats: Range<Int>) -> Double {
            let found = beats.filter { track.bands.indices.contains($0) && track.bands[$0].count == 5 }
            return 10 * log10(found.reduce(0) { $0 + track.bands[$1][2...].reduce(0) { $0 + pow(10, Double($1) / 10) } } / Double(max(1, found.count)) + 1e-9)
        }
        let under = n..<n + ride, alone = n + ride..<n + ride + 16
        return high(alone) - high(under) >= 3 || track.loudness(alone) - track.loudness(under) >= 1.5
    }

    static func lift(_ track: DJTrack, _ n: Int, _ ride: Int) -> Double {
        max(0, min(mostLift, max(track.usualLoudness, track.loudness(n + ride..<n + ride + 16)) - track.loudness(n..<n + 16)))
    }

    /// The short and the long: which one, the music tells. Its tempo moves with the other already there, unless by a hair.
    static func shapes(_ tempo: DJTempo) -> [Shape] {
        let gap = abs(tempo.gap)
        if gap <= 0.015 { return [Shape(entry: 16, steady: 16, ramp: 16), Shape(entry: 32, steady: 16, ramp: 16)] }
        if gap <= 0.04 { return [Shape(entry: 24, steady: 8, ramp: 16), Shape(entry: 32, steady: 16, ramp: 16)] }
        if gap <= DJPlanner.nearGap { return [Shape(entry: 32, steady: 8, ramp: 24), Shape(entry: 48, steady: 16, ramp: 32)] }
        // Far: it is there a bar before anything bends, no sooner than the bridge starts.
        return [Shape(entry: 48, steady: 12, ramp: 32), Shape(entry: 40, steady: 12, ramp: 24)]
    }

    /// Every place that suits, the strongest first. `first`: the outgoing's beat before which it must not be touched.
    func places(from first: Int) -> [Place] {
        let landings = inc.turns.filter(opens), start = landings.first ?? 0
        let payoffs = out.track.drops.filter { $0.breakBeats >= 12 && $0.kickBeats >= 16 }.map { Int(out.track.beat(at: $0.time).rounded()) }
        // The turntable does it by itself, or goes the other way.
        let tunes = turned == 0 ? [0, 1, -1] : [0, turned]
        var found: [Place] = [], pays: [[Int]: Bool] = [:], later: [[Int]: Double] = [:]
        for n in landings { for ride in [16, 24, 32] { (pays[[n, ride]], later[[n, ride]]) = (Self.pays(inc.track, n, ride), alone(n, ride)) } }
        for shape in Self.shapes(tempo) {
            let sliding = max(0, min(shape.ramp, shape.entry - shape.steady))
            let leads = Dictionary(uniqueKeysWithValues: landings.map { ($0, self.leads($0, shape.entry)) })
            for ride in [16, 24, 32] {
                let long = Double(sliding) * (tempo.beat + inc.track.beat) / 2 + Double(shape.entry - sliding + ride) * inc.track.beat
                // It leaves where the incoming holds the floor alone, not after so many beats.
                let landings = landings.filter { long <= (pays[[$0, ride]] == true ? Self.longestToPayoff : Self.longest) && later[[$0, ride]] != nil }
                if landings.isEmpty { continue }
                // It opens a phrase there, or ends one as it leaves.
                for ours in Set(out.turns + out.turns.map { $0 - ride }).sorted() where Double(ours - shape.steady - shape.ramp) - DJPlanner.lead >= Double(first) {
                    // Its beat up to there; or its own build, the incoming's beat under it, both drops at once.
                    guard let builds = holds(ours, shape) else { continue }
                    // Its own drop is danced to first.
                    if let last = payoffs.last(where: { $0 < ours }), ours - last < Int(DJPlanner.payoff) { continue }
                    guard out.has(ours..<ours + ride), out.track.time(ofBeat: Double(ours + ride)) <= out.track.musicEnd else { continue }
                    for theirs in landings {
                        // The same for all that differs only before the drop, or by a semitone.
                        var moment: DJMatch.Worth??
                        for lead in leads[theirs]! {
                            // Under a build, the beat must be the incoming's.
                            if lead.isEmpty, builds, inc.kicks(theirs - 16..<theirs) < 0.9 { continue }
                            var match = DJMatch(entry: shape.entry, ride: ride, loop: lead.first, fit: 0)
                            match.lead = lead
                            guard suits(ours, theirs, match, shape) else { continue }
                            var kicks: (Double, Double)?
                            for up in tunes {
                                // No voice while its pitch moves.
                                if up != 0, (-shape.steady - shape.ramp ..< -shape.steady).contains(where: { out.sings(ours + $0) }) { continue }
                                match.pitched = up != 0 && up == turned
                                match.tune = match.pitched ? 0 : up
                                // The cheapest first: most pairs of phrases have other notes.
                                let (notes, beside) = notes(ours, theirs, match, shape, up: up)
                                guard notes >= Self.agreeing, notes > beside + 0.05 else { continue }
                                let apart = kicks ?? self.apart(ours, theirs, match, shape)
                                kicks = apart
                                guard apart.0 <= 1.4, apart.1 <= 5 else { break }
                                if moment == nil { moment = .some(worth(ours, theirs, match, shape)) }
                                guard case .some(.some(var worth)) = moment, worth.low >= -2.6 else { break }
                                (worth.notes, worth.beside, worth.kick, worth.stray) = (notes, beside, apart.0, apart.1)
                                (worth.step, worth.leave) = steps(ours, theirs, match, up: up, pays: pays[[theirs, ride]]!)
                                guard worth.step <= Self.mostStep, worth.leave <= Self.mostStep else { continue }
                                worth.fallen = later[[theirs, ride]]!
                                match.worth = worth
                                // The sooner in each track the better, a little.
                                match.fit = value(ours, theirs, match, shape, pays: pays[[theirs, ride]]!, later: later[[theirs, ride]]!) - Double(ours - first) * 0.0003 - Double(theirs - start) * 0.0003
                                found.append(Place(ours: ours, theirs: theirs, shape: shape, match: match))
                            }
                        }
                    }
                }
            }
        }
        return found.sorted { $0.match.fit > $1.match.fit }
    }

    /// Semitones the outgoing turns by when its pitch follows its tempo, when that is one, within a fifth of it; else 0.
    private var turned: Int {
        let turn = 12 * log2(1 + tempo.gap)
        return abs(abs(turn) - 1) <= 0.2 ? Int(turn.rounded()) : 0
    }

    // MARK: What each side must have

    /// Whether the incoming can take the floor there: its whole beat at once, for long, with enough music left.
    private func opens(_ n: Int) -> Bool {
        let track = inc.track
        return inc.has(n - 1..<n + 48) && inc.kicks(n..<n + 16) >= 0.9 && inc.kicks(n..<n + 32) >= 0.8 && inc.kicks(n..<n + 4) == 1 && track.opensFull(n)
            && track.loudness(n..<n + 16) >= inc.loud - 1.5 && track.musicEnd - track.time(ofBeat: Double(n)) >= 85
    }

    /// What becomes of the incoming once the outgoing has left, `ride` beats after `n`: the share of its beats fallen back
    /// after the first two phrases (`held`), up to `enjoyed` seconds. nil: it must not be left alone there.
    private func alone(_ n: Int, _ ride: Int) -> Double? {
        let track = inc.track, from = n + ride, end = max(from + Self.held, from + Int((Self.enjoyed / track.beat / 8).rounded()) * 8)
        // A phrase opens there, a whole number of them after the one it came in on or where its music turns, as full as it gets or nearly.
        guard ride % 16 == 0 || inc.turns.contains(from), inc.has(n..<end), inc.kicks(from..<from + Self.held) >= 0.75, track.loudness(from..<from + 16) >= inc.loud - 1.5,
              inc.high(from..<from + 16) >= inc.high - 4 else { return nil }
        // Against the level the two were heard at.
        let level = track.loudness(n..<n + 16) + Self.lift(track, n, ride)
        let fallen = stride(from: from, to: end, by: 8).filter { track.loudness($0..<$0 + 8) < level - Self.fallen }
        guard fallen.first ?? end >= from + Self.held else { return nil }
        return Double(fallen.count * 8) / Double(max(8, end - from - Self.held))
    }

    /// Whether the outgoing holds the beat up to there (false), or builds up to its own drop there, for four bars at most (true); nil: neither.
    private func holds(_ n: Int, _ shape: Shape) -> Bool? {
        let from = n - max(shape.entry, shape.steady + shape.ramp / 2)
        guard out.has(from - 8..<n + 16) else { return nil }
        if out.kicks(from..<n) >= 0.9, out.kicks(n - 4..<n) >= 0.75 { return out.track.loudness(n - shape.entry..<n) >= out.loud - 2.5 ? false : nil }
        guard out.track.drops.contains(where: { Int(out.track.beat(at: $0.time).rounded()) == n && $0.kickBeats >= 16 && $0.breakBeats <= 17 }) else { return nil }
        return from < n - 20 && out.kicks(from..<n - 17) >= 0.9 && stride(from: n - 16, to: n, by: 8).allSatisfy { out.track.loudness($0..<$0 + 8) >= out.loud - 9 } ? true : nil
    }

    /// What of the incoming may lead to that beat, eight beats after eight: its own music just before when there is enough of it
    /// (none), else its bare beat, near there. It moves on: the same eight beats never more than twice in a row.
    private func leads(_ n: Int, _ entry: Int) -> [[Int]] {
        func bare(_ from: Int) -> Bool {
            inc.has(from..<from + 8) && inc.kicks(from..<from + 8) == 1 && inc.track.vocal[from..<from + 8].allSatisfy { $0 < 0.4 } && inc.body(from..<from + 8) >= -6
        }
        let turns = entry / 8
        var found: [[Int]] = []
        if inc.has(n - entry..<n), stride(from: n - entry, to: n, by: 4).count(where: { inc.body($0..<$0 + 4) >= -9 }) * 16 >= entry * 3 { found.append([]) }
        // A whole phrase, or half of one: the bars it comes in on, those just before, else the nearest ones.
        for span in [4, 2] where span <= turns {
            let near = [0, -8 * span] + stride(from: 4, through: 48, by: 4).flatMap { [$0, -8 * span - $0] }
            if let from = near.first(where: { from in (0..<span).allSatisfy { bare(n + from + 8 * $0) } }) {
                // It ends with the phrase's own end.
                found.append((0..<turns).map { from + 8 * (($0 + (span - turns % span) % span) % span) })
            }
        }
        // Eight beats, then others: the plainest first.
        var cells: [Int] = []
        for from in [0, -8] + stride(from: 4, through: 48, by: 4).flatMap({ [$0, -8 - $0] }) where cells.count < 3 && bare(n + from) && !cells.contains(where: { abs($0 - from) < 8 }) { cells.append(from) }
        if let first = cells.first, turns <= 2 { found.append([Int](repeating: first, count: turns)) }
        let needed = (turns + 1) / 2
        if turns > 2, cells.count >= min(2, needed) {
            // The nearest leads to the drop.
            let order = cells.dropFirst().sorted { inc.body(n + $0..<n + $0 + 8) < inc.body(n + $1..<n + $1 + 8) } + [cells[0]]
            found.append(order.count >= needed ? (0..<turns).map { order[order.count - needed + $0 / 2] } : (0..<turns).map { order[($0 / 2 + needed) % order.count] })
        }
        return found.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// Voices, breaks: what no level can make up for.
    private func suits(_ ours: Int, _ theirs: Int, _ match: DJMatch, _ shape: Shape) -> Bool {
        let ride = match.ride, entry = match.entry
        // Something of the outgoing to ride on the other's beat, to the end.
        guard stride(from: 0, to: ride, by: 8).allSatisfy({ out.body(ours + $0..<ours + $0 + 8) >= -9 }) else { return false }
        // One voice at a time, and none bent far from its tempo.
        func sung(_ n: Int) -> (Bool, Bool) { (out.sings(ours + n), (n >= 0 || match.loop == nil) && inc.sings(theirs + n)) }
        guard (-entry..<ride).count(where: { let (a, b) = sung($0); return a && b }) <= 1 else { return false }
        return !tempo.glides || !(-shape.steady - shape.ramp ..< -shape.steady).contains { let (a, b) = sung($0); return a || b && $0 >= -entry }
    }

    // MARK: What the moment is worth

    /// The sum of the two for the whole ride, against each alone. nil: not known.
    private func worth(_ ours: Int, _ theirs: Int, _ match: DJMatch, _ shape: Shape) -> DJMatch.Worth? {
        let ride = match.ride, entry = match.entry, peak = ride
        let a = ours..<ours + peak, b = theirs..<theirs + peak
        var w = DJMatch.Worth()
        // Both at the level they are played at: the outgoing half a decibel under the incoming's first phrase.
        let theirGain = -inc.track.loudness(theirs..<theirs + 16), lift = Self.lift(inc.track, theirs, ride), ourGain = -out.loud - 0.5 + lift
        // As `DJScore` rides it.
        let riding = min(0, max(-8, (inc.body(b) + inc.body + theirGain) - (out.body(a) + out.body + ourGain) - 3))
        var gains = [-90, riding - 3, riding, riding * 0.75, riding / 2]
        func powers(_ side: Passages, _ range: Range<Int>, _ gain: Double, _ eq: [Double]? = nil) -> [Double] {
            (0..<5).map { side.power($0, range) * pow(10, (gain + (eq?[$0] ?? 0)) / 10) }
        }
        func sum(_ p: [Double]) -> Double { zip(p, [0.5, 0.95, 1.3, 2.3, 2.5]).reduce(1e-12) { $0 + $1.0 * $1.1 } }
        func loud(_ p: [Double]) -> Double { 10 * log10(sum(p)) }
        func top(_ p: [Double]) -> Double { 10 * log10(p[2...].reduce(0, +) + 1e-12) }
        // The beats of the bridge before the incoming comes in, as `DJPeak` measures them.
        let opening = max(-entry - 16, -shape.steady - shape.ramp - 5), before = max(0, ours + opening)..<max(1, ours + max(-entry, opening + 6)), later = theirs + ride + 4..<theirs + ride + 20
        guard out.has(before), inc.has(later), before.count >= 6 else { return nil }
        // What it opens up to as the outgoing leaves is what the moment leads to, no measure of it: its phrase there, then.
        let after = Self.pays(inc.track, theirs, ride) || inc.track.loudness(later) < inc.loud - 2 ? b : later
        // The outgoing for what one has in the ear, not for a hollow just before.
        let alone = [powers(out, before, ourGain), powers(inc, after, theirGain)], short = out.track.short(before), most = max(loud(alone[0]) + short.loud, loud(alone[1]))
        let yours = powers(inc, b, theirGain + lift)
        var mine = powers(out, a, ourGain, gains)
        // Turned up to what is wanted, as the renderer does.
        let push = min(DJPeak.mostPush, max(0, 10 * log10(max(1e-9, (pow(10, (most + DJPeak.wanted) / 10) - sum(yours)) / sum(mine)))))
        gains = gains.map { $0 + push }
        mine = mine.map { $0 * pow(10, push / 10) }
        let both = zip(mine, yours).map(+)
        w.louder = loud(both) - most
        w.fuller = top(both) - max(top(alone[0]) + short.high, top(alone[1]))
        // Strikes: what rises in one is hidden by what the other holds.
        let faders = gains[2...].map { pow(10, ($0 + ourGain) / 10) }, theirs1 = pow(10, (theirGain + lift) / 10)
        var struck = 0
        for i in 0..<peak {
            let x = out.top(ours + i, faders), y = inc.top(theirs + i, [theirs1, theirs1, theirs1])
            for k in 0..<4 where x * out.rise(ours + i, k) + y * inc.rise(theirs + i, k) > 2 * (x + y) { struck += 1 }
        }
        w.hits = Double(struck) / Double(peak) - max(out.hits(before) + short.hits, inc.hits(after))
        w.rhythm = DJCues.correlation(out.rhythm(ours..<ours + ride * 3 / 4), inc.rhythm(theirs..<theirs + ride * 3 / 4))
        // The incoming's own fills count as well.
        let fill = stride(from: 0, to: ride, by: 4).map { k -> Double in
            let less = k < ride - 4 ? 0.0 : -5
            return loud(zip(powers(out, ours + k..<ours + k + 4, ourGain + less, gains), powers(inc, theirs + k..<theirs + k + 4, theirGain)).map(+))
        }.min() ?? 0
        w.low = min(fill, stride(from: -entry, to: 0, by: 4).filter { out.kicks(ours + $0..<ours + $0 + 4) >= 0.5 }.map { out.track.loudness(ours + $0..<ours + $0 + 4) - out.loud }.min() ?? 0)
        return w
    }

    /// How visible the hand-over and the leaving will be: the eight beats before against the eight after, both tracks as `DJScore` plays them.
    private func steps(_ ours: Int, _ theirs: Int, _ match: DJMatch, up: Int, pays: Bool) -> (Double, Double) {
        let theirGain = -inc.track.loudness(theirs..<theirs + 16) + Self.lift(inc.track, theirs, match.ride), ourGain = -out.loud - 0.5
        let from = theirs + match.source(-8), led = from..<from + 8
        // The incoming's melodies a hair under the outgoing's by then, half of the way back up in the first beats of its own.
        let level = out.body(ours - 8..<ours) + out.body + ourGain - 1.2 - (inc.body(led) + inc.body), ease = min(6, max(0, theirGain - level)) / 2
        let riding = min(0, max(-8, inc.body(theirs..<theirs + match.ride / 2) - out.body(ours..<ours + match.ride / 2) - 3)) / 2
        var before = Moment(out, ours - 8..<ours, [Double](repeating: ourGain, count: 5), up: up), after = Moment(inc, theirs..<theirs + 8, [theirGain] + [Double](repeating: theirGain - ease, count: 4))
        before.add(Moment(inc, led, [-90, level - 2, level, level, level]))
        after.add(Moment(out, ours..<ours + 8, [-90, riding - 2, riding, riding * 0.75, riding / 2].map { $0 + ourGain }, up: up))
        func rank(_ change: Double) -> Double { Self.rank(change, among: [out.changes, inc.changes]) }
        let step = rank(before.change(to: after))
        guard !pays else { return (step, 0) }
        let ride = match.ride, flat = [Double](repeating: theirGain, count: 5)
        var last = Moment(inc, theirs + ride - 8..<theirs + ride, flat)
        last.add(Moment(out, ours + ride - 8..<ours + ride, [-90, 2 * riding - 5, 2 * riding - 3, 1.5 * riding - 2, riding - 2].map { $0 + ourGain }, up: up))
        return (step, rank(last.change(to: Moment(inc, theirs + ride..<theirs + ride + 8, flat))))
    }

    /// Share of those changes, sorted, that are smaller. Tracks that hardly change leave room for a small one all the same.
    static func rank(_ change: Double, among own: [[Double]]) -> Double {
        let count = own.reduce(0) { $0 + $1.count }
        guard change > unnoticed, count > 0 else { return 0 }
        let under = own.reduce(0) { sum, changes in
            var low = 0, high = changes.count
            while low < high { let middle = (low + high) / 2; if changes[middle] < change { low = middle + 1 } else { high = middle } }
            return sum + low
        }
        return Double(under) / Double(count)
    }
    /// A decibel or so of level and of colour, a few notes: what eight beats of nearly any track do to the next eight.
    static let unnoticed = 0.8

    /// What is heard over a few beats: the power of each band, the notes, the strikes of a bar.
    struct Moment {
        var powers: [Double], notes: [Double], rhythm: [Double]

        init(powers: [Double], notes: [Double], rhythm: [Double]) { (self.powers, self.notes, self.rhythm) = (powers, notes, rhythm) }

        /// `gains`: one for each band, in dB.
        init(_ side: Passages, _ beats: Range<Int>, _ gains: [Double], up: Int = 0) {
            powers = (0..<5).map { side.power($0, beats) * pow(10, gains[$0] / 10) }
            let middle = pow(10, gains[1] / 20), high = pow(10, gains[3] / 20)
            notes = side.notes(beats, up: up).map { $0 * middle * (side.power(1, beats) + side.power(2, beats)).squareRoot() }
            rhythm = side.rhythm(beats).map { $0 * high * (side.power(3, beats) + side.power(4, beats)).squareRoot() }
        }

        mutating func add(_ other: Moment) {
            powers = zip(powers, other.powers).map(+)
            notes = zip(notes, other.notes).map(+)
            rhythm = zip(rhythm, other.rhythm).map(+)
        }

        /// Level, colour, notes and rhythm, each worth one for a change that nobody misses.
        func change(to next: Moment) -> Double {
            func loud(_ p: [Double]) -> Double { 10 * log10(zip(p, [0.5, 0.95, 1.3, 2.3, 2.5]).reduce(1e-9) { $0 + $1.0 * $1.1 }) }
            let colour = zip(powers, next.powers).reduce(0) { $0 + min(15, abs(10 * log10(($1.0 + 1e-9) / ($1.1 + 1e-9)))) } / 5
            return abs(loud(next.powers) - loud(powers)) / 3 + colour / 4 + 2 * (1 - DJCues.correlation(notes, next.notes)) + 2 * (1 - DJCues.correlation(rhythm, next.rhythm))
        }
    }

    /// Their notes in common, over the beats the render will be judged on, and with either a semitone off.
    private func notes(_ ours: Int, _ theirs: Int, _ match: DJMatch, _ shape: Shape, up: Int) -> (Double, Double) {
        let heard = Int(Double(shape.steady) * 0.8), long = match.ride * 3 / 4
        let our = out.notes(ours - heard..<ours + long, up: up)
        var their = inc.notes(theirs..<theirs + long), n = -heard
        while n < 0 {
            // As far as the same bars run on.
            let next = match.loop == nil ? 0 : min(0, n + 8 - (n + match.entry) % 8), from = theirs + match.source(n), part = inc.notes(from..<from + next - n)
            for i in 0..<12 { their[i] += part[i] }
            n = next
        }
        let turned = [0, 1, 11].map { k in DJCues.correlation(our, (0..<12).map { their[($0 + k) % 12] }) }
        return (turned[0], max(turned[1], turned[2]))
    }

    /// How far apart the kicks of the two will strike once laid on each other as `DJRenderer` does, in ms, the worse of the
    /// thump and the click. Only one of them has its bass at a time: without it, the other's thump shows elsewhere.
    private func apart(_ ours: Int, _ theirs: Int, _ match: DJMatch, _ shape: Shape) -> (Double, Double) {
        let a = out.track.attacks, b = inc.track.attacks
        func at(_ data: Data, _ n: Int, _ kind: Int) -> Double? {
            let i = 4 * n + kind
            guard i >= 0, i < data.count, data[data.startIndex + i] < 255 else { return nil }
            return Double(data[data.startIndex + i]) / 5 - 25
        }
        func usual(_ data: Data, _ track: DJTrack, _ beats: Range<Int>, _ kind: Int) -> Double? {
            let found = beats.compactMap { track.kick.indices.contains($0) && track.kick[$0] ? at(data, $0, kind) : nil }.sorted()
            return found.count < 4 ? nil : found[found.count / 2]
        }
        let mine = out.track.kick[(ours - shape.steady)..<ours].count { $0 } >= 6 ? ours - shape.steady..<ours : ours..<ours + 16
        let laid = (0..<2).compactMap { c in usual(a, out.track, mine, c).flatMap { x in usual(b, inc.track, theirs..<theirs + 16, c).map { x - $0 } } }
        guard !laid.isEmpty else { return (9, 9) }
        let own = laid.reduce(0, +) / Double(laid.count)
        // Bars from elsewhere are laid on the usual delay of their kicks.
        var moved: [Int: Double] = [:]
        for from in Set(match.lead + [match.loop].compactMap { $0 }) where !(0..<4).contains(from) {
            if let x = usual(b, inc.track, theirs + from..<theirs + from + 8, 0), let y = usual(b, inc.track, theirs..<theirs + 16, 0) { moved[from] = x - y }
        }
        var worst = (0.0, 0.0), known = false
        for c in 0..<2 {
            var gaps: [Double] = [], missing = 0
            for n in -shape.steady..<match.ride * 3 / 4 {
                let m = theirs + match.source(n)
                guard out.track.kick[ours + n], inc.track.kick[m] else { continue }
                guard let x = at(a, ours + n, n < 0 ? c : c + 2), let y = at(b, m, n < 0 ? c + 2 : c) else { missing += 1; continue }
                gaps.append(abs(x - y + (n < 0 ? match.bars(at: n).flatMap { moved[$0] } ?? 0 : 0) - own))
            }
            guard gaps.count + missing >= 8, gaps.count >= 3 * missing else { continue }
            known = true
            gaps = (gaps + [Double](repeating: 20, count: missing)).sorted()
            worst = (max(worst.0, gaps[gaps.count / 2]), max(worst.1, gaps[gaps.count * 9 / 10]))
        }
        return known ? worst : (9, 9)
    }

    /// How much stronger the moment should be than either track alone, times the chance that its render is let through.
    /// Weights from 1136 renders of 142 pairs, and 410 more for what the moment gives.
    private func value(_ ours: Int, _ theirs: Int, _ match: DJMatch, _ shape: Shape, pays: Bool, later: Double) -> Double {
        let w = match.worth
        func chance(_ x: Double) -> Double { 1 / (1 + exp(-x)) }
        let notes = chance(2.74 * min(0.8, w.notes) + 1.7 * min(0.6, w.notes - w.beside) - 1.37)
        let kicks = chance(2.31 - 0.74 * min(3, w.kick) - 0.32 * min(10, w.stray))
        let rest = chance(3.37 + 0.81 * max(-6, min(-1, w.low)) + 0.8 * Double(match.ride) / 32 + 0.37 * Double(match.entry) / 32 - 10.2 * abs(tempo.gap))
        // What the renders measure when that is foreseen.
        let louder = 0.55 * w.louder - 0.3, hits = 0.6 * w.hits - 0.18, fuller = 0.75 * w.fuller - 0.7
        // One render in two loses the beat when half a strike is foreseen gone, four in five at one.
        let beat = min(1, 1.3 * chance(1.2 + 2.7 * w.hits))
        // In all three ways rather than a lot in one.
        var worth = 1.5 + tanh(louder / 0.6) + 1.5 * tanh(hits / 0.5) + tanh(fuller) + 0.3 * max(0, w.rhythm)
        // A wall of sound over a dense beat hides it: louder, with less rhythm.
        worth -= 0.8 * max(0, -hits - 0.3)
        // Nobody should tell when the music changes.
        worth -= 2 * max(0, w.step - 0.25) + max(0, w.leave - 0.4)
        // The outgoing rides up to where the incoming opens up: the best way to leave.
        if pays { worth += 0.8 }
        // A break of the incoming's before anyone has enjoyed it.
        worth -= 0.8 * later
        // What people know of either: the bars the incoming comes in on, the recognisable beat of each.
        if match.bars(at: -1) == 0 { worth += 0.1 }
        if inc.hooked(theirs..<theirs + 16) { worth += 0.7 }
        if out.hooked(ours..<ours + match.ride) { worth += 0.15 }
        // Its phrase ends as it leaves, at best on a break of its own, not in the middle of a word.
        let end = ours + match.ride
        worth += !out.has(end..<end + 8) || out.kicks(end..<end + 8) <= 0.3 ? 0.2 : out.turns.contains(end) ? 0.1 : 0
        if out.has(end - 1..<end + 1), out.sings(end - 1), out.sings(end) { worth -= 0.1 }
        if match.tune != 0 || match.pitched { worth -= 0.2 }
        return notes * kicks * rest * beat * max(0.05, worth)
    }

    /// One track, its phrases and sums to compare them fast.
    struct Passages {
        let track: DJTrack
        /// First beats of its phrases.
        let turns: [Int]
        /// How much it changes by itself from eight beats to the next eight, at each of its bars, the least first.
        private(set) var changes: [Double] = []
        let body: Double, loud: Double
        /// Its usual level above 600 Hz.
        let high: Double
        private let notes: [[Double]], powers: [[Double]], tops: [[Double]], rises: [Double], struck: [Int]

        init?(_ track: DJTrack) {
            let count = track.level.count
            guard track.notes.count == 12 * count, track.rhythm.count == 4 * count, track.attacks.count == 4 * count, track.bands.count == count,
                  track.kick.count == count, track.vocal.count == count, count > 64 else { return nil }
            self.track = track
            loud = track.usualLoudness
            body = track.body(track.usualPhrases.flatMap { Array($0..<$0 + 16) })
            var sums = [[Double](repeating: 0, count: 12)]
            for n in 0..<count { sums.append((0..<12).map { sums[n][$0] + Double(track.notes[track.notes.startIndex + 12 * n + $0]) }) }
            notes = sums
            let linear = track.bands.map { $0.count == 5 ? $0.map { pow(10, Double($0) / 10) } : [Double](repeating: 1e-6, count: 5) }
            powers = (0..<5).map { band in linear.reduce(into: [0.0]) { $0.append($0.last! + $1[band]) } }
            tops = linear.map { Array($0[2...]) }
            let usual = track.usualPhrases.flatMap { Array($0..<$0 + 16) }
            high = 10 * log10(usual.reduce(0) { $0 + linear[$1][2...].reduce(0, +) } / Double(max(1, usual.count)) + 1e-9)
            rises = track.rhythm.map { pow(10, Double($0) / 200) }
            struck = track.rhythm.enumerated().reduce(into: [0]) { sums, x in
                if x.offset % 4 == 0 { sums.append(sums.last!) }
                if x.element > DJMeeting.strike { sums[sums.count - 1] += 1 }
            }
            let levels = (0..<5).map { band in track.bands.reduce(into: [0.0]) { $0.append($0.last! + Double(max(-60, $1.count == 5 ? $1[band] : -60))) } }
            // How much changes on each beat, between the eight before it and the eight after.
            let change = (0..<count).map { n -> Double in
                guard n >= 8, n + 8 <= count else { return 0 }
                return levels.reduce(0) { $0 + min(10, abs($1[n + 8] - 2 * $1[n] + $1[n - 8]) / 8) } / 50
            }
            // A phrase opens where the music turns, 16 beats after 16 beats around it.
            let sure = (0..<count).map { n in stride(from: n - 96, through: n + 96, by: 16).reduce(0) { $0 + (change.indices.contains($1) ? change[$1] : 0) } }
            // All on the same beat of the bar: the one where the music turns most, its drops having their say.
            var bars = [Double](repeating: 0, count: 4)
            for n in 0..<count { bars[n % 4] += change[n] * change[n] * change[n] }
            let all = bars.reduce(0, +)
            for drop in track.drops { bars[Int(track.beat(at: drop.time).rounded()) % 4] += all * 0.1 }
            let first = bars.firstIndex(of: bars.max()!)!
            let drops = track.drops.map { Int(track.beat(at: $0.time).rounded()) }
            turns = stride(from: first, to: count, by: 4).filter { n in
                drops.contains(n) || stride(from: max(first, n - 4), through: min(count - 1, n + 8), by: 4).allSatisfy { sure[$0] < sure[n] || $0 == n }
            }
            let flat = [Double](repeating: 0, count: 5)
            changes = stride(from: 8 + first, through: count - 8, by: 4).map { Moment(self, $0 - 8..<$0, flat).change(to: Moment(self, $0..<$0 + 8, flat)) }.sorted()
        }

        func has(_ range: Range<Int>) -> Bool { range.lowerBound >= 0 && range.upperBound <= track.level.count }
        func kicks(_ range: Range<Int>) -> Double { Double(range.count { track.kick[$0] }) / Double(range.count) }
        /// Whether its recognisable beat is heard there.
        func hooked(_ range: Range<Int>) -> Bool { track.hooks.contains { $0.score > 0.5 && range.contains(Int(track.beat(at: $0.start).rounded())) } }
        func sings(_ n: Int) -> Bool { track.vocal[n] >= DJPlanner.voiced }
        /// Level of its melodies there, against what it usually has.
        func body(_ range: Range<Int>) -> Double { track.body(Array(range)) - body }
        func power(_ band: Int, _ range: Range<Int>) -> Double { (powers[band][range.upperBound] - powers[band][range.lowerBound]) / Double(range.count) }
        func high(_ range: Range<Int>) -> Double { 10 * log10((2..<5).reduce(0) { $0 + power($1, range) } + 1e-9) }
        /// Power above 600 Hz of a beat, through those three faders.
        func top(_ n: Int, _ faders: [Double]) -> Double { tops[n][0] * faders[0] + tops[n][1] * faders[1] + tops[n][2] * faders[2] }
        func rise(_ n: Int, _ k: Int) -> Double { rises[4 * n + k] }
        /// Strikes per beat.
        func hits(_ range: Range<Int>) -> Double { Double(struck[range.upperBound] - struck[range.lowerBound]) / Double(range.count) }
        /// Its notes there, once played `up` semitones higher.
        func notes(_ range: Range<Int>, up: Int = 0) -> [Double] {
            (0..<12).map { let n = ($0 - up + 12) % 12; return notes[range.upperBound][n] - notes[range.lowerBound][n] }
        }
        /// How it strikes over a bar, sixteenth by sixteenth.
        func rhythm(_ range: Range<Int>) -> [Double] {
            var bar = [Double](repeating: 0, count: 16)
            for (i, n) in range.enumerated() { for k in 0..<4 { bar[i % 4 * 4 + k] += Double(track.rhythm[track.rhythm.startIndex + 4 * n + k]) } }
            return bar
        }
    }
}
