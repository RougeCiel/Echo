import Foundation

/// How two tracks become one around the incoming's drop (`DJMeeting`).
public struct DJMatch: Equatable, Sendable {
    /// Beats before the drop from which the incoming is heard.
    public var entry: Int
    /// Beats after it that the outgoing stays, its bass gone: the two as one, then it leaves piece by piece.
    public var ride: Int
    /// Before the drop, eight beats of the incoming over and over: where they start, in beats from its drop. nil: it runs on by itself.
    public var loop: Int?
    /// The outgoing's pitch goes with its tempo, as on a turntable: a semitone up or down, which brings it to the incoming's notes.
    public var pitched: Bool
    /// 0…1, how well the two passages go together.
    public var fit: Double

    public init(entry: Int, ride: Int, loop: Int?, pitched: Bool = false, fit: Double) {
        self.entry = entry
        self.ride = ride
        self.loop = loop
        self.pitched = pitched
        self.fit = fit
    }
}

/// Looks for the passages of two tracks that fit best, each a whole phrase:
/// the outgoing's holds the beat, then rides on the incoming's. By what the
/// analysis knows: the render has the last word (`DJCheck`).
struct DJMeeting {
    struct Place {
        /// The beats of each file that fall on the drop.
        var ours: Int, theirs: Int
        var match: DJMatch
    }

    /// How much the notes of the two must have in common, at least (the same key: 0.7 in the middle; six steps apart: -0.2).
    static let agreeing = 0.15
    /// Under it, better no meeting.
    static let least = 0.45

    let out: Passages, inc: Passages, tempo: DJTempo

    init?(from out: DJTrack, to inc: DJTrack, tempo: DJTempo) {
        // Beat for beat: a track counted at half its tempo has other phrases.
        guard tempo.rate != nil, abs(tempo.beat - out.beat) < 1e-9, let ours = Passages(out), let theirs = Passages(inc) else { return nil }
        (self.out, self.inc, self.tempo) = (ours, theirs, tempo)
    }

    /// Beats at one tempo before the drop, beats of slide before them, and those before the slide when the incoming is already there.
    static func approach(_ tempo: DJTempo) -> (steady: Int, ramp: Int, before: Int) {
        let gap = abs(tempo.gap)
        return gap <= 0.04 ? (16, 16, 0) : gap <= DJPlanner.nearGap ? (16, 32, 0) : (12, 32, 4)
    }

    /// Every place that suits, the best first. `first`: the outgoing's beat before which it must not be touched.
    func places(from first: Int) -> [Place] {
        let shape = Self.approach(tempo), entry = shape.steady + shape.ramp + shape.before
        let landings = inc.turns.filter(opens), start = landings.first ?? 0
        let payoffs = out.track.drops.filter { $0.breakBeats >= 12 && $0.kickBeats >= 16 }.map { Int(out.track.beat(at: $0.time).rounded()) }
        var found: [Place] = []
        for ride in [16, 32] where Double(shape.ramp + shape.before) * (tempo.beat + inc.track.beat) / 2 + Double(shape.steady + ride) * inc.track.beat <= Self.longest {
            // It opens a phrase there, or ends one as it leaves.
            for ours in Set(out.turns + out.turns.map { $0 - ride }).sorted() where Double(ours - shape.steady - shape.ramp) - DJPlanner.lead >= Double(first) && holds(ours, entry) {
                // Its own drop is danced to first.
                if let last = payoffs.last(where: { $0 < ours }), ours - last < Int(DJPlanner.payoff) { continue }
                for theirs in landings {
                    for loop in sources(theirs, entry) {
                        for pitched in turned == 0 ? [false] : [false, true] {
                            var match = DJMatch(entry: entry, ride: ride, loop: loop, pitched: pitched, fit: 0)
                            guard let fit = fit(ours, theirs, match, slides: shape.ramp + shape.before) else { continue }
                            // The sooner in each track the better, a little.
                            match.fit = fit - Double(ours - first) * 0.0002 - Double(theirs - start) * 0.0004
                            found.append(Place(ours: ours, theirs: theirs, match: match))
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

    /// Seconds during which the two may be heard, at most.
    static let longest = 36.0

    /// Whether the incoming can take the floor there: its whole beat at once, for long, with enough music left.
    private func opens(_ n: Int) -> Bool {
        let track = inc.track
        return inc.has(n - 1..<n + 48) && inc.kicks(n..<n + 32) >= 0.9 && inc.kicks(n..<n + 4) == 1 && track.opensFull(n)
            && track.loudness(n..<n + 16) >= inc.loud - 1.5 && track.musicEnd - track.time(ofBeat: Double(n)) >= 85
    }

    /// Whether the outgoing holds the beat up to there.
    private func holds(_ n: Int, _ entry: Int) -> Bool {
        out.has(n - entry - 8..<n + 16) && out.kicks(n - entry..<n) >= 0.9 && out.kicks(n - 4..<n) >= 0.75 && out.track.loudness(n - entry..<n) >= out.loud - 2.5
    }

    /// What of the incoming may lead to that beat: its own music just before when there is enough of it, else its beat in a loop.
    private func sources(_ n: Int, _ entry: Int) -> [Int?] {
        var found: [Int?] = []
        if inc.has(n - entry..<n), stride(from: n - entry, to: n, by: 4).count(where: { inc.body($0..<$0 + 4) >= -9 }) * 16 >= entry * 3 { found.append(nil) }
        func loops(_ from: Int) -> Bool { inc.has(from..<from + 8) && inc.kicks(from..<from + 8) == 1 && inc.track.vocal[from..<from + 8].allSatisfy { $0 < 0.4 } && inc.body(from..<from + 8) >= -6 }
        // The very bars it comes in on; else those that sum it up, soon after.
        if loops(n) { found.append(0) } else if let near = stride(from: n + 4, through: n + 24, by: 4).first(where: loops) { found.append(near - n) }
        return found
    }

    /// nil: they do not go together.
    private func fit(_ ours: Int, _ theirs: Int, _ match: DJMatch, slides: Int) -> Double? {
        let ride = match.ride, entry = match.entry, together = ours..<ours + ride, landing = theirs..<theirs + ride
        guard out.has(together), inc.has(landing), out.track.time(ofBeat: Double(ours + ride)) <= out.track.musicEnd else { return nil }
        // The incoming holds the floor once alone: no break of its own right after the peak.
        let after = theirs + ride..<theirs + ride + 32
        guard inc.has(after), inc.kicks(after) >= 0.75, inc.track.loudness(after) >= inc.loud - 4 else { return nil }
        // Something of the outgoing to ride on the other's beat, to the end.
        guard stride(from: 0, to: ride, by: 8).allSatisfy({ out.body(ours + $0..<ours + $0 + 8) >= -9 }) else { return nil }
        // One voice at a time, and none bent far from its tempo.
        func sung(_ n: Int) -> (Bool, Bool) { (out.sings(ours + n), (n >= 0 || match.loop == nil) && inc.sings(theirs + n)) }
        guard (-entry..<ride).count(where: { let (a, b) = sung($0); return a && b }) <= 1 else { return nil }
        if tempo.glides, (-entry..<slides - entry).contains(where: { let (a, b) = sung($0); return a || b }) { return nil }
        // The same notes, and none a semitone beside: it would grate.
        let notes = [0, -1, 1].map { DJCues.correlation(out.notes(together, up: match.pitched ? turned : 0), inc.notes(landing, up: $0)) }
        let before = match.loop.map { theirs + $0..<theirs + $0 + 8 } ?? theirs - entry..<theirs
        let led = DJCues.correlation(out.notes(ours - entry..<ours, up: match.pitched ? turned : 0), inc.notes(before))
        guard notes[0] >= Self.agreeing, notes[0] > max(notes[1], notes[2]) + 0.1, led >= 0 else { return nil }
        let rhythm = max(0, DJCues.correlation(out.rhythm(together), inc.rhythm(landing)))
        // What one lacks above the bass, the other brings.
        let full = (2..<5).map { band -> Double in
            func power(_ side: Passages, _ range: Range<Int>) -> Double { range.reduce(0) { $0 + pow(10, Double(side.track.bands[$1][band]) / 10) } / Double(range.count) }
            let usual = inc.track.usualPhrases.map { power(inc, $0..<$0 + 16) }.max() ?? 1
            return min(0, 10 * log10((power(inc, landing) + 0.4 * power(out, together)) / max(1e-9, usual)))
        }.min() ?? 0
        let melody = max(0, min(1, 1 + out.body(together) / 9))
        // Its phrase ends as it leaves, at best on a break of its own.
        let end = ours + ride, ends = !out.has(end..<end + 8) || out.kicks(end..<end + 8) <= 0.3 ? 1 : out.turns.contains(end) ? 0.5 : 0
        // Its own beat all the way, or at least the bars it comes in on: known by the time they lead.
        let known = match.loop == nil && inc.kicks(theirs - entry..<theirs) >= 0.9 ? 0.1 : match.loop == 0 ? 0.06 : 0
        // Better not in the middle of a word.
        let cut = out.has(end - 1..<end + 1) && out.sings(end - 1) && out.sings(end) ? 0.05 : 0
        return 0.35 * notes[0] + 0.1 * led + 0.1 * rhythm + 0.2 * max(0, 1 + full / 8)
            + 0.15 * melody + 0.1 * ends + (ride == 32 ? 0.04 : 0) + known - cut - abs(tempo.gap) * 0.6
    }

    /// One track, its phrases and sums to compare them fast.
    struct Passages {
        let track: DJTrack
        /// First beats of its phrases.
        let turns: [Int]
        let body: Double, loud: Double
        /// How much changes on each beat, between the eight before it and the eight after.
        let news: [Double]
        private let notes: [[Double]]

        init?(_ track: DJTrack) {
            let count = track.level.count
            guard track.notes.count == 12 * count, track.rhythm.count == 4 * count, track.bands.count == count, track.kick.count == count, track.vocal.count == count, count > 64 else { return nil }
            self.track = track
            loud = track.usualLoudness
            body = track.body(track.usualPhrases.flatMap { Array($0..<$0 + 16) })
            var sums = [[Double](repeating: 0, count: 12)]
            for n in 0..<count { sums.append((0..<12).map { sums[n][$0] + Double(track.notes[track.notes.startIndex + 12 * n + $0]) }) }
            notes = sums
            let levels = (0..<5).map { band in track.bands.reduce(into: [0.0]) { $0.append($0.last! + Double(max(-60, $1.count == 5 ? $1[band] : -60))) } }
            let change = (0..<count).map { n -> Double in
                guard n >= 8, n + 8 <= count else { return 0 }
                return levels.reduce(0) { $0 + min(10, abs($1[n + 8] - 2 * $1[n] + $1[n - 8]) / 8) } / 50
            }
            news = change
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
        }

        func has(_ range: Range<Int>) -> Bool { range.lowerBound >= 0 && range.upperBound <= track.level.count }
        func kicks(_ range: Range<Int>) -> Double { Double(range.count { track.kick[$0] }) / Double(range.count) }
        func sings(_ n: Int) -> Bool { track.vocal[n] >= DJPlanner.voiced }
        /// Level of its melodies there, against what it usually has.
        func body(_ range: Range<Int>) -> Double { track.body(Array(range)) - body }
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
