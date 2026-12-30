import Foundation

/// The outgoing track's tempo against the incoming one's.
struct DJTempo: Equatable {
    /// The outgoing's beat once counted like the incoming's (78 BPM against 156: half a beat of it), in seconds of its file.
    var beat: Double
    /// Its speed during the transition; nil: too far, each keeps its own tempo and they never overlap.
    var rate: Double?
    /// How much faster the incoming is (0.03: 3 %).
    var gap: Double

    init(from out: DJTrack, to inc: DJTrack) {
        let fold = [0.5, 1, 2].min { abs(log(inc.bpm / (out.bpm * $0))) < abs(log(inc.bpm / (out.bpm * $1))) }!
        beat = out.beat / fold
        gap = beat / inc.beat - 1
        rate = abs(gap) <= DJPlanner.widestGap ? 1 + gap : nil
    }
}

/// Picks the recipe and its cues. Beats count from the incoming drop (0), at
/// the incoming tempo; without a common tempo (`DJTempo.rate` nil), the ones
/// before it are the outgoing's.
enum DJPlanner {
    static let widestGap = 0.08
    /// Beats from the ramp's start to the seam, at most (43 s at 155 BPM).
    static let longest = 112
    /// Untouched outgoing beats before the ramp, the search for a quiet handover included.
    static let lead = 6.0
    static let voiced: Float = 0.6

    /// Beats from the drop to the untouched incoming file.
    static func tail(_ recipe: DJRecipe) -> Int { recipe == .doubleDrop ? 48 : 16 }

    /// Beats at the incoming's tempo before a short recipe starts: the dancers settle into it, and it can be checked.
    static func steady(_ recipe: DJRecipe) -> Int { recipe == .rollSlam || recipe == .echoOut ? 16 : 0 }

    /// How often each comes when all suit.
    static func weight(_ recipe: DJRecipe) -> Double {
        switch recipe {
        case .bassSwap: 30
        case .rollSlam: 14
        case .vocalTease: 18
        case .loopRide: 12
        case .hotCueTrade: 6
        case .doubleDrop: 5
        case .echoOut, .fakeDrop: 4
        }
    }

    static func plan(from out: DJTrack, to inc: DJTrack, request: DJRequest) throws -> DJPlan {
        guard let plan = try plans(from: out, to: inc, request: request).first else { throw DJRefusal("no cue suits") }
        return plan
    }

    /// Every recipe that suits, the chosen one first: the next ones serve when a render is refused.
    static func plans(from out: DJTrack, to inc: DJTrack, request: DJRequest, only: DJRecipe? = nil) throws -> [DJPlan] {
        for (track, name) in [(out, "outgoing"), (inc, "incoming")] {
            if let refusal = track.refusal { throw DJRefusal("\(name): \(refusal)") }
            if !DJSchedule.lengths.contains(track.duration) { throw DJRefusal("\(name): \(Int(track.duration)) s long") }
        }
        guard let drop = entry(inc) else { throw DJRefusal("incoming: no drop to land on") }
        guard out.drops.contains(where: { $0.kickBeats >= 16 }) else { throw DJRefusal("outgoing: no drop to count from") }
        let tempo = DJTempo(from: out, to: inc)
        let deck = Deck(out: out, inc: inc, drop: drop, tempo: tempo, request: request)
        let exits = deck.exits()
        guard !exits.isEmpty else { throw DJRefusal("outgoing: too little left after half of it") }

        var random = DJRandom(request.seed)
        var drawn: [(key: Double, plan: DJPlan)] = []
        for recipe in DJRecipe.allCases {
            let u = max(1e-9, random.unit()), long = random.unit() < 0.5
            var jitter = DJRandom(random.next())
            if let only, only != recipe { continue }
            guard tempo.rate != nil || recipe == .rollSlam || recipe == .echoOut,
                  let best = deck.best(recipe, exits: exits, long: long, random: &jitter) else { continue }
            let weight = only == nil ? weight(recipe) * best.fit * chance(recipe, after: request.recent) : 1
            // Largest u^(1/w) first: a weighted draw without replacement.
            if weight > 0 { drawn.append((pow(u, 1 / weight), best.plan)) }
        }
        if drawn.isEmpty, request.recent.last != .echoOut, only == nil {
            // Nothing else is left: the echo, even if one was heard not long ago.
            var jitter = DJRandom(request.seed)
            if let best = deck.best(.echoOut, exits: exits, long: false, random: &jitter) { drawn.append((1, best.plan)) }
        }
        guard !drawn.isEmpty else { throw DJRefusal("no recipe suits") }
        return drawn.sorted { $0.key > $1.key }.map(\.plan)
    }

    /// Never the same twice running, rarely one heard lately, the loudest gestures kept scarce.
    static func chance(_ recipe: DJRecipe, after recent: [DJRecipe]) -> Double {
        guard let last = recent.last else { return 1 }
        if recipe == last { return 0 }
        let scarce: Int
        switch recipe {
        case .echoOut: scarce = 4
        case .hotCueTrade: scarce = 5
        case .doubleDrop, .fakeDrop: scarce = 7
        default: scarce = 0
        }
        if recent.suffix(scarce).contains(recipe) { return 0 }
        if recipe == .fakeDrop, last == .rollSlam { return 0 }
        // After a big gesture, a plain one.
        if last == .doubleDrop || last == .fakeDrop, recipe != .bassSwap, recipe != .rollSlam { return 0.1 }
        return recent.suffix(3).contains(recipe) ? 0.4 : 1
    }

    /// The incoming drop: its first good one, with enough music after it. Some
    /// tracks breathe every 7 bars: a shorter run when there is no other.
    static func entry(_ track: DJTrack) -> DJDrop? { entry(track, kicks: 32) ?? entry(track, kicks: 24) }

    private static func entry(_ track: DJTrack, kicks: Int) -> DJDrop? {
        track.drops.first {
            $0.kickBeats >= kicks && $0.breakBeats >= 6 && $0.level >= -1.5 && track.musicEnd - $0.time >= min(90, track.duration * 0.4)
        }
    }

    /// Both tracks on the timeline of the transition.
    struct Deck {
        let out: DJTrack, inc: DJTrack, drop: DJDrop, tempo: DJTempo, request: DJRequest

        struct Exit {
            var time: Double
            var score: Double
        }

        /// Exit times on a count of 16 beats from the outgoing's nearest drop, half of the file heard before them.
        func exits() -> [Exit] {
            let anchors = out.drops.filter { $0.kickBeats >= 16 }.map { drop in
                (time: out.time(ofBeat: out.beat(at: drop.time).rounded()), drop: drop)
            }
            var found: [Exit] = []
            for (i, anchor) in anchors.enumerated() {
                let from = i == 0 ? 0 : (anchors[i - 1].time + anchor.time) / 2
                let to = i + 1 < anchors.count ? (anchor.time + anchors[i + 1].time) / 2 : out.musicEnd
                var n = -Int((anchor.time - from) / out.beat / 16)
                while anchor.time + Double(n * 16) * out.beat <= to {
                    let time = anchor.time + Double(n * 16) * out.beat
                    n += 1
                    guard time >= earliest, time <= out.musicEnd - 0.5 else { continue }
                    let b = Int(out.beat(at: time).rounded())
                    guard share(out.kick, max(0, b - 512)..<b) * Double(min(512, b)) >= 64 else { continue }
                    var score = 0.0
                    // The end of a kick run, else the end of a long block of the drop.
                    if share(out.kick, b - 16..<b) >= 0.9, share(out.kick, b..<b + 8) <= 0.3 { score += 2 }
                    let since = n - 1
                    if since > 0 { score += since % 4 == 0 ? 0.8 : since % 2 == 0 ? 0.4 : 0 }
                    score -= (time - earliest) / 60 * 0.5
                    found.append(Exit(time: time, score: score))
                }
            }
            return found
        }

        /// Half of the file heard, or nearly all that was left when it came in
        /// late in it: 75 s up to the next drop, 25 of them in the transition.
        var earliest: Double {
            let half = request.entered + out.duration / 2
            let late = out.musicEnd - Double(DJPlanner.longest) * out.beat
            return max(request.earliestExit, min(half, max(late, request.entered + 50)))
        }

        /// Where the bridge would start, the outgoing file's time.
        func start(_ exit: Double, beats: Int, ramp: Int) -> Double {
            exit - (Double(beats + ramp) + DJPlanner.lead) * tempo.beat
        }

        func best(_ recipe: DJRecipe, exits: [Exit], long: Bool, random: inout DJRandom) -> (plan: DJPlan, fit: Double)? {
            var best: (plan: DJPlan, score: Double, fit: Double)?
            let steady = DJPlanner.steady(recipe)
            for beats in lengths(recipe) {
                // The ramp also brings the outgoing to the incoming's level.
                let ramp = abs(tempo.gap) > 0.04 && tempo.rate != nil
                    ? min(64, DJPlanner.longest - DJPlanner.tail(recipe) - beats - steady) : min(32, DJPlanner.longest - DJPlanner.tail(recipe) - beats - steady)
                guard ramp >= 32 else { continue }
                for exit in exits {
                    // The echo at another tempo rings after the phrase, the others end on it.
                    let ringing = recipe == .echoOut && tempo.rate == nil
                    let target = ringing ? exit.time + 4 * inc.beat : exit.time
                    let start = start(exit.time, beats: (ringing ? beats - 4 : beats) + steady, ramp: ramp)
                    guard start >= earliest, let fit = fit(recipe, beats: beats, target: target) else { continue }
                    let score = exit.score + (long == (beats > 32) ? 0.5 : 0) + random.unit() * 0.5 + fit
                    if score > best?.score ?? -.infinity {
                        let plan = DJPlan(recipe: recipe, drop: drop.time, target: target, beats: beats, rampBeats: ramp, exit: start,
                                          outgoing: out, incoming: inc, seed: random.state)
                        best = (plan, score, fit)
                    }
                }
            }
            return best.map { ($0.plan, $0.fit) }
        }

        private func lengths(_ recipe: DJRecipe) -> [Int] {
            switch recipe {
            case .bassSwap, .loopRide: [32, 64]
            case .rollSlam: [16]
            case .vocalTease: [32, 48]
            case .echoOut: [12]
            case .hotCueTrade, .doubleDrop: [32]
            case .fakeDrop: [32, 40]
            }
        }

        // MARK: What each recipe needs

        /// nil: it does not suit; else how well (1: as usual).
        func fit(_ recipe: DJRecipe, beats n: Int, target: Double) -> Double? {
            // Nobody is cut in the middle of a word, no two voices.
            guard voice(target, -4, 2) < DJPlanner.voiced || recipe == .doubleDrop else { return nil }
            let kicks = kick(target, Double(-n), 0)
            switch recipe {
            case .bassSwap:
                guard drop.breakBeats >= n - 2, incomingKick(Double(-n), -1) <= 0.1, kicks >= 0.85, !voices(target, -n, -1) else { return nil }
                return n == 64 ? 1.2 : 1
            case .rollSlam:
                return kick(target, -32, 0) >= 0.9 ? 1 : nil
            case .vocalTease:
                guard let phrase = DJPlanner.phrases(inc).first, kicks >= 0.85, voice(target, Double(-n), 0) < 0.5 else { return nil }
                return phrase.score > 0.8 ? 2 : 1.4
            case .echoOut:
                return kick(target, -28, -4) >= 0.8 ? 1 : nil
            case .loopRide:
                guard let hook = DJPlanner.hook(inc), kick(target, Double(-n), Double(-n / 2)) >= 0.85, !voices(target, -16, -1),
                      incomingKick(-16, 0) <= 0.1, voice(target, Double(-n / 2), 0) < DJPlanner.voiced else { return nil }
                // Best when the outgoing breaks down as the loop takes over.
                return kick(target, Double(-n / 2), 0) < 0.3 ? 2 : hook.score > 0.8 ? 1.2 : 1
            case .hotCueTrade:
                guard abs(tempo.gap) <= 0.06, kicks >= 0.9, incomingVoice(0, 8) < DJPlanner.voiced else { return nil }
                return 1
            case .doubleDrop:
                guard abs(tempo.gap) <= 0.03, out.drops.contains(where: { abs($0.time - target) < out.beat / 2 && $0.kickBeats >= 32 }),
                      compatible, voice(target, 0, 32) < 0.5 || incomingVoice(0, 32) < 0.5, !voices(target, -n, 32),
                      incomingKick(Double(-n), -1) <= 0.1, target + 34 * tempo.beat < out.musicEnd else { return nil }
                return out.key != nil && out.key == inc.key ? 4 : 2
            case .fakeDrop:
                guard drop.breakBeats >= n - 2, kick(target, Double(-n), -16) >= 0.85, !voices(target, -n, -16) else { return nil }
                return 1
            }
        }

        /// The keys go together: same, relative, or a fifth apart. Unknown: no.
        private var compatible: Bool {
            guard let a = out.key, let b = inc.key else { return false }
            // Steps on the circle of fifths, minors counted as their relative major.
            func place(_ key: DJKey) -> Int { ((key.tonic + (key.minor ? 3 : 0)) * 7) % 12 }
            let d = abs(place(a) - place(b))
            return min(d, 12 - d) <= (a.minor == b.minor ? 1 : 0)
        }

        /// The beats of a file from its time `zero`, `step` seconds of it per beat of the transition.
        private func range(_ track: DJTrack, _ zero: Double, _ step: Double, _ from: Double, _ to: Double) -> Range<Int> {
            let a = Int((track.beat(at: zero + from * step) + 0.01).rounded())
            return a..<max(a + 1, Int((track.beat(at: zero + to * step) + 0.01).rounded()))
        }

        /// Share of the outgoing's beats with a kick, `target` falling on the drop.
        private func kick(_ target: Double, _ from: Double, _ to: Double) -> Double {
            share(out.kick, range(out, target, tempo.beat, from, to))
        }

        private func incomingKick(_ from: Double, _ to: Double) -> Double {
            share(inc.kick, range(inc, drop.time, inc.beat, from, to))
        }

        private func voice(_ target: Double, _ from: Double, _ to: Double) -> Float {
            out.vocal.highest(range(out, target, tempo.beat, from, to))
        }

        private func incomingVoice(_ from: Double, _ to: Double) -> Float {
            inc.vocal.highest(range(inc, drop.time, inc.beat, from, to))
        }

        /// Two voices at once for more than a beat.
        private func voices(_ target: Double, _ from: Int, _ to: Int) -> Bool {
            (from..<to).filter {
                min(voice(target, Double($0), Double($0 + 1)), incomingVoice(Double($0), Double($0 + 1))) >= DJPlanner.voiced
            }.count > 1
        }

        private func share(_ kicks: [Bool], _ range: Range<Int>) -> Double {
            Double(range.filter { kicks.indices.contains($0) && kicks[$0] }.count) / Double(max(1, range.count))
        }
    }

    /// The incoming's best phrases to announce it with: the first that is clean once alone will do.
    static func phrases(_ track: DJTrack) -> [DJClip] {
        Array(track.phrases.filter { $0.score > 0.6 && $0.beats >= 1 && $0.beats <= 8.5 }.prefix(4))
    }

    /// The incoming's recognisable beat, from after its drop.
    static func hook(_ track: DJTrack) -> DJClip? {
        guard let drop = entry(track) else { return nil }
        return track.hooks.first { $0.score > 0.4 && $0.beats >= 4 && $0.start >= drop.time - 0.05 }
    }
}

private extension [Float] {
    func highest(_ range: Range<Int>) -> Float { self[range.clamped(to: indices)].max() ?? 0 }
}
