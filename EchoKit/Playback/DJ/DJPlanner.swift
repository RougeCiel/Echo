import Foundation

/// The outgoing track's tempo against the incoming one's.
struct DJTempo: Equatable {
    /// The outgoing's beat once counted like the incoming's (78 BPM against 156: half a beat of it), in seconds of its file.
    var beat: Double
    /// Its speed during the transition; nil: too far, there is none (`DJPlanner.widestGap`).
    var rate: Double?
    /// How much faster the incoming is (0.03: 3 %).
    var gap: Double

    init(from out: DJTrack, to inc: DJTrack) {
        let fold = [0.5, 1, 2].min { abs(log(inc.bpm / (out.bpm * $0))) < abs(log(inc.bpm / (out.bpm * $1))) }!
        beat = out.beat / fold
        gap = beat / inc.beat - 1
        rate = abs(gap) <= DJPlanner.widestGap ? 1 + gap : nil
    }

    /// Too far for one track to change alone: only where both play and change together (`DJMeeting`).
    var glides: Bool { abs(gap) > DJPlanner.nearGap }
}

/// Picks the recipe and its cues. Beats count from the incoming drop (0), at
/// the incoming tempo.
enum DJPlanner {
    // One rule for the tempos. Up to `nearGap`, every recipe. Up to `widestGap`, only the meeting, where both
    // tracks play and change together: an echo, a stop or a slam would only hide a jump. Beyond, AutoMix.
    /// 145 BPM meets 126, 126 does not meet 150: a voice or a melody bent further is no longer itself.
    static let widestGap = 0.15
    /// Up to there, a ramp of 32 or 64 beats of one track is not noticed.
    static let nearGap = 0.08
    /// Beats from the ramp's start to the seam, at most (43 s at 155 BPM).
    static let longest = 112
    /// The same for those that need both tracks together for long: 50 s at
    /// 155 BPM, and never more than the minute of disk asked for (`DJSchedule.bytes`).
    static func longest(_ recipe: DJRecipe, beat: Double, cover: Int = 0) -> Int {
        recipe == .longBlend || recipe == .doubleDrop || cover > 0 ? max(longest, min(128, Int(60 / beat) - 8)) : longest
    }
    /// Untouched outgoing beats before the ramp, the search for a quiet handover included.
    static let lead = 6.0
    static let voiced: Float = 0.6
    /// Beats an outgoing drop is danced to before another track takes its place.
    static let payoff = 64.0
    /// The most the outgoing is turned down to meet a quieter track, in dB: under it, the drop falls flat.
    static let deepestRide = -2.5

    /// Beats from the drop to the untouched incoming file.
    static func tail(_ recipe: DJRecipe, cover: Int = 0) -> Int { recipe == .doubleDrop ? 48 : recipe == .meeting ? 40 : max(16, cover + 8) }

    /// Two kicks at once or in turn: theirs must be clear enough to be laid on each other. For the others, the two grids will do.
    static func isTight(_ recipe: DJRecipe) -> Bool { [.loopRide, .hotCueTrade, .doubleDrop, .meeting].contains(recipe) }

    /// Those whose outgoing can still be heard over a drop that comes in bare: it neither went away in an echo nor stopped.
    static func lingers(_ recipe: DJRecipe) -> Bool { [.bassSwap, .rollSlam, .vocalTease, .loopRide, .hotCueTrade, .dropSwap, .longBlend].contains(recipe) }
    /// Beats the outgoing's melody stays over it, at most: longer, and the next track does not start.
    static let longestCover = 32

    /// How often each comes when all suit.
    static func weight(_ recipe: DJRecipe) -> Double {
        switch recipe {
        case .bassSwap: 26
        case .vocalTease: 20
        case .dropSwap: 18
        // Suits nearly any pair: its weight keeps it from being heard all the time.
        case .rollSlam: 11
        case .loopRide: 18
        case .hotCueTrade: 8
        // Seldom possible: taken when it is.
        case .doubleDrop: 24
        case .longBlend: 40
        // Found by what the two tracks have in common, not by a recipe: when there is one, it comes first most of the time.
        case .meeting: 700
        case .fakeDrop: 6
        case .brake: 4
        case .echoOut: 3
        }
    }

    static func plan(from out: DJTrack, to inc: DJTrack, request: DJRequest) throws -> DJPlan {
        guard let plan = try plans(from: out, to: inc, request: request).first else { throw DJRefusal("no cue suits") }
        return plan
    }

    /// Every recipe that suits, the chosen one first: the next ones serve when
    /// a render is refused, those heard too often lately last.
    /// `end`: only those that leave before it.
    static func plans(from out: DJTrack, to inc: DJTrack, request: DJRequest, only: DJRecipe? = nil, leavingBefore end: Double = .infinity) throws -> [DJPlan] {
        for (track, name) in [(out, "outgoing"), (inc, "incoming")] {
            if let refusal = track.refusal { throw DJRefusal("\(name): \(refusal)") }
            if !DJSchedule.lengths.contains(track.duration) { throw DJRefusal("\(name): \(Int(track.duration)) s long") }
        }
        let landings = landings(inc)
        guard !landings.isEmpty else { throw DJRefusal("incoming: no drop to land on") }
        guard out.drops.contains(where: { $0.kickBeats >= 16 }) else { throw DJRefusal("outgoing: no drop to count from") }
        let tempo = DJTempo(from: out, to: inc)
        guard tempo.rate != nil else { throw DJRefusal("tempos too far apart") }
        let deck = Deck(out: out, inc: inc, landings: landings, tempo: tempo, request: request)
        for first in Set([deck.earliest, min(deck.earliest, deck.soonest)]).sorted(by: >) where first < end {
            let found = pick(deck, exits: deck.exits(from: first), from: first, to: end, only: only)
            if !found.isEmpty { return found }
            // Half of it is still to be heard first, when there is a plan for after that.
            if end < .infinity { break }
        }
        throw DJRefusal("no recipe suits")
    }

    private static func pick(_ deck: Deck, exits: [Deck.Exit], from first: Double, to end: Double, only: DJRecipe?) -> [DJPlan] {
        let request = deck.request
        var random = DJRandom(request.seed)
        var drawn: [(key: Double, plan: DJPlan)] = [], spare: [(key: Double, plan: DJPlan)] = []
        for recipe in DJRecipe.allCases {
            let u = max(1e-9, random.unit())
            var jitter = DJRandom(random.next())
            if let only, only != recipe { continue }
            guard recipe == .meeting || !deck.tempo.glides else { continue }
            let found = recipe == .meeting ? deck.meetings(from: first, to: end) : deck.best(recipe, exits: exits, from: first, to: end, random: &jitter)
            guard let best = found.first else { continue }
            let often = only == nil ? chance(recipe, after: request.recent) : 1
            var weight = weight(recipe) * best.fit * often
            // A short one after a long one, a long one after a short one.
            if let last = deck.wasShort, last == (best.plan.length <= 16) { weight *= 0.35 }
            // Largest u^(1/w) first: a weighted draw without replacement.
            if weight > 0 { drawn.append((pow(u, 1 / weight), best.plan)) }
            guard only != nil || recipe != request.recent.last && !isWornOut(recipe, after: request.recent) else { continue }
            // Heard too often lately, or another place for the same: better than none.
            for other in found.dropFirst(often > 0 ? 1 : 0) {
                spare.append((-Double(request.recent.count { $0 == recipe }) - (often > 0 ? 0.5 : 0) + u * 0.4, other.plan))
            }
        }
        return (drawn.sorted { $0.key > $1.key } + spare.sorted { $0.key > $1.key }).map(\.plan)
    }

    /// Never the same twice running, rarely one heard lately, three in ten at most, the loudest gestures kept scarce.
    static func chance(_ recipe: DJRecipe, after recent: [DJRecipe]) -> Double {
        guard let last = recent.last else { return 1 }
        // Never the same twice: only less often after two in a row.
        if recipe == .meeting { return recent.count > 1 && recent.suffix(2).allSatisfy { $0 == .meeting } ? 0.3 : 1 }
        if recipe == last { return 0 }
        let scarce: Int
        switch recipe {
        case .echoOut, .hotCueTrade: scarce = 4
        case .doubleDrop, .fakeDrop, .brake: scarce = 6
        default: scarce = 1
        }
        if recent.suffix(scarce).contains(recipe) || recent.suffix(9).count(where: { $0 == recipe }) >= 3 { return 0 }
        if recipe == .fakeDrop, last == .rollSlam { return 0 }
        // After a big gesture, a plain one.
        if last == .doubleDrop || last == .fakeDrop, recipe != .bassSwap, recipe != .rollSlam, recipe != .dropSwap { return 0.1 }
        return recent.suffix(3).contains(recipe) ? 0.3 : 1
    }

    /// Four in the last nine: not even in the place of another.
    static func isWornOut(_ recipe: DJRecipe, after recent: [DJRecipe]) -> Bool {
        recipe != .meeting && recent.suffix(9).count { $0 == recipe } >= 4
    }

    struct Landing {
        var drop: DJDrop
        /// 0 for the best place to come in, less for the others.
        var score: Double
        /// Beats before it is full: 0, at once; nil: not for a long while.
        var fills: Int? = 0
    }

    /// Where the incoming may come in: its drops, the first ones best, with
    /// enough music after them. A track that opens straight on its full beat
    /// can come in there too, as from a hot cue: nothing leads to it, the
    /// outgoing then makes the tension alone. So can one that brings its kick
    /// and its bass back alone, where the rest joins them.
    static func landings(_ track: DJTrack) -> [Landing] {
        let left = { (drop: DJDrop) in track.musicEnd - drop.time }
        let drops = track.drops.filter {
            $0.kickBeats >= 24 && $0.breakBeats >= 6 && $0.level >= -1.5 && left($0) >= min(75, track.duration * 0.33)
                && track.opensFull(Int(track.beat(at: $0.time).rounded()))
        }
        var found = drops.map { drop -> Landing in
            var score = -(drop.time - drops[0].time) / 60 * 0.4
            // Some tracks breathe every 7 bars: a shorter run when there is no other.
            if drop.kickBeats < 32 { score -= 0.8 }
            return Landing(drop: drop, score: score, fills: track.fills(from: Int(track.beat(at: drop.time).rounded())))
        }
        for bare in found where bare.fills != 0 {
            guard let fills = bare.fills else { continue }
            let n = Int(track.beat(at: bare.drop.time).rounded()) + fills, left = bare.drop.kickBeats - fills
            guard left >= 24, track.kick.indices.contains(n + 16), track.kick[n..<n + 16].count(where: { $0 }) >= 13, track.kick[n], track.opensFull(n) else { continue }
            let drop = DJDrop(time: track.time(ofBeat: Double(n)), breakBeats: 0, kickBeats: left, level: Float(track.loudness(n..<n + 16) - track.usualLoudness))
            if drop.level >= -1.5, track.musicEnd - drop.time >= 75 { found.append(Landing(drop: drop, score: bare.score - 0.4)) }
        }
        let step = track.drops.first.map { Int(track.beat(at: $0.time).rounded()) % 16 } ?? 0
        let opens = track.kick.prefix(16).count { $0 } >= 8
        for n in stride(from: step, to: opens ? min(track.kick.count - 32, 200) : 0, by: 16) where !drops.contains(where: { abs(track.beat(at: $0.time) - Double(n)) < 32 }) {
            guard track.kick[n..<n + 16].count(where: { $0 }) >= 15, track.kick[n..<n + 32].count(where: { $0 }) >= 28 else { continue }
            let level = track.loudness(n..<n + 16) - track.usualLoudness
            guard level >= -1, track.opensFull(n), track.fills(from: n) == 0, track.time(ofBeat: Double(n)) >= 0 else { continue }
            var run = n
            while run + 8 <= track.kick.count, track.kick[run..<run + 8].count(where: { $0 }) > 1 { run += 8 }
            let drop = DJDrop(time: track.time(ofBeat: Double(n)), breakBeats: 0, kickBeats: run - n, level: Float(level))
            if left(drop) >= 90 { found.append(Landing(drop: drop, score: -1.2)) }
            break
        }
        // Later than that, no time to leave it with a transition of its own: only when there is nothing else.
        let early = found.filter { left($0.drop) >= 85 }
        return early.isEmpty ? found : early
    }

    /// Both tracks on the timeline of the transition.
    struct Deck {
        let out: DJTrack, inc: DJTrack, landings: [Landing], tempo: DJTempo, request: DJRequest

        struct Exit {
            var time: Double
            var score: Double
            /// Beats before it filled by the last 16 over again.
            var hold = 0
            /// The outgoing's own drop would come there.
            var isDrop = false
            /// Beats since its last one.
            var since: Double
        }

        /// The last transition was a short one; nil: none yet.
        var wasShort: Bool? {
            if let beats = request.recentBeats.last { return beats <= 16 }
            return request.recent.last.map { [.rollSlam, .echoOut, .dropSwap, .brake].contains($0) }
        }

        /// Exit times on a count of 16 beats from the outgoing's nearest drop, half of the file heard before them.
        func exits(from earliest: Double) -> [Exit] {
            let anchors = out.drops.filter { $0.kickBeats >= 16 }.map { drop in
                (time: out.time(ofBeat: out.beat(at: drop.time).rounded()), beat: out.beat(at: drop.time).rounded())
            }
            // What it gives after a real wait: not to be taken back at once.
            let payoffs = out.drops.filter { $0.breakBeats >= 12 && $0.kickBeats >= 16 }.map(\.time)
            var found: [Exit] = []
            for (i, anchor) in anchors.enumerated() {
                let from = i == 0 ? 0 : (anchors[i - 1].time + anchor.time) / 2
                let to = i + 1 < anchors.count ? (anchor.time + anchors[i + 1].time) / 2 : out.musicEnd + 32 * out.beat
                var n = -Int((anchor.time - from) / out.beat / 16)
                while anchor.time + Double(n * 16) * out.beat <= to {
                    let time = out.time(ofBeat: anchor.beat + Double(n * 16)), phrases = n
                    n += 1
                    guard time >= earliest else { continue }
                    let b = Int(out.beat(at: time).rounded())
                    guard share(b - 512..<b) * 512 >= 64 else { continue }
                    let since = payoffs.last { $0 < time - out.beat }.map { ((time - $0) / out.beat).rounded() } ?? .infinity
                    let isDrop = out.drops.contains { abs($0.time - time) < out.beat / 2 }
                    let late = -(time - earliest) / 60 * 0.5
                    if time <= out.musicEnd - 0.5 {
                        var score = late
                        // The end of a kick run, else the end of a long block of the drop.
                        if share(b - 16..<b) >= 0.9, share(b..<b + 8) <= 0.3 { score += 2 }
                        if phrases > 2 { score += phrases % 4 == 0 ? 0.8 : phrases % 2 == 0 ? 0.4 : 0 }
                        found.append(Exit(time: time, score: score, isDrop: isDrop, since: since))
                    }
                    // Its beat stopped a phrase or two too early: held by a loop of its last bars.
                    for hold in [16, 32] {
                        let end = b - hold
                        guard end >= 16, out.time(ofBeat: Double(end)) <= out.musicEnd - 0.2, share(end - 16..<end) >= 0.9, share(end..<end + 8) <= 0.5,
                              out.loudness(end - 16..<end) >= out.usualLoudness - 2,
                              out.vocal.highest(end - 16..<end) < DJPlanner.voiced else { continue }
                        found.append(Exit(time: time, score: late + 1.2 - Double(hold) / 40, hold: hold, since: since))
                    }
                }
            }
            return found
        }

        /// When nothing suits after `earliest`: half of what was left when it came in, 75 s all the same.
        var soonest: Double { max(request.earliestExit, request.entered + max(50, (out.musicEnd - request.entered) / 2)) }

        /// Half of the file heard, or nearly all that was left when it came in
        /// late in it: 75 s up to the next drop, 25 of them in the transition.
        var earliest: Double {
            let half = request.entered + out.duration / 2
            let late = out.musicEnd - Double(DJPlanner.longest) * out.beat
            return max(request.earliestExit, min(half, max(late, request.entered + 50)))
        }

        /// How much the outgoing must come down to meet that drop, by the analysis: the render measures it.
        func ride(_ drop: DJDrop) -> Double {
            // 1.6: what the sides of a stereo track add, usually; the analysis only has its middle.
            let n = Int(inc.beat(at: drop.time).rounded())
            let ours = out.usualLoudness + Double(request.outgoingTrimDB) + DJEffects.dB(request.outgoingGain * request.outgoingGain)
            let theirs = inc.loudness(n..<n + 16) + DJEffects.dB(request.incomingGain * request.incomingGain)
            return theirs + DJRenderer.trim(ours: ours + 1.6, theirs: theirs + 1.6, from: out, to: inc, request: request) - ours - 0.5
        }

        /// The best place for that recipe, then the best at another exit.
        func best(_ recipe: DJRecipe, exits: [Exit], from first: Double, to end: Double, random: inout DJRandom) -> [(plan: DJPlan, fit: Double)] {
            var all: [(plan: DJPlan, score: Double, fit: Double)] = []
            for landing in landings {
                let ride = ride(landing.drop)
                // The estimate is right within a decibel.
                guard ride > DJPlanner.deepestRide - 1 else { continue }
                let level = landing.score - max(0, -1.5 - ride)
                // A drop that comes in bare is covered until it is full, by the outgoing's melody or by its own drop.
                guard let cover = cover(recipe, landing) else { continue }
                for beats in lengths(recipe) {
                    for exit in exits {
                        var plan = DJPlan(recipe: recipe, drop: landing.drop.time, target: exit.time, beats: beats,
                                          rampBeats: 0, exit: 0, outgoing: out, incoming: inc, seed: random.next(), hold: exit.hold, cover: cover)
                        let steady = plan.steady, room = DJPlanner.longest(recipe, beat: inc.beat, cover: cover) - plan.tail - beats - steady
                        // The ramp also brings the outgoing to the incoming's level.
                        plan.rampBeats = min(abs(tempo.gap) > 0.04 ? 64 : 32, room)
                        guard plan.rampBeats >= 32 else { continue }
                        plan.exit = exit.time - (Double(beats + steady + plan.rampBeats) + DJPlanner.lead) * tempo.beat
                        if recipe == .longBlend { plan.singer = singer(plan, landing.drop) }
                        guard plan.exit >= first, plan.exit < end, let fit = fit(plan, exit, landing.drop), cover == 0 || lingers(plan, landing.drop) else { continue }
                        let turn = wasShort.map { $0 != (beats <= 16) ? 0.4 : 0 } ?? 0
                        all.append((plan, exit.score + level + turn + random.unit() * 0.5 + fit, fit))
                    }
                }
            }
            // Eight bars without bass are a wait, more a long one: only where there is no shorter one.
            if recipe == .dropSwap, all.contains(where: { $0.plan.bare <= 32 }) { all.removeAll { $0.plan.bare > 32 } }
            all.sort { $0.score > $1.score }
            guard let first = all.first else { return [] }
            let other = all.first { abs($0.plan.target - first.plan.target) > 1 || $0.plan.drop != first.plan.drop }
            return ([first] + (other.map { [$0] } ?? [])).map { ($0.plan, $0.fit) }
        }

        /// Beats after that landing the outgoing's melody has to stay, for that recipe; nil: it cannot.
        private func cover(_ recipe: DJRecipe, _ landing: Landing) -> Int? {
            guard let fills = landing.fills else { return nil }
            if fills == 0 || recipe == .doubleDrop && fills <= 24 { return 0 }
            return DJPlanner.lingers(recipe) && fills <= DJPlanner.longestCover ? fills : nil
        }

        /// Whether the outgoing's melody can stay over the drop: in tune, not
        /// bent too far for that long, one voice at a time.
        private func lingers(_ plan: DJPlan, _ drop: DJDrop) -> Bool {
            abs(tempo.gap) <= 0.06 && keysApart ?? 0 <= 2 && plan.linger != nil && !(0..<plan.cover).contains {
                min(plan.voice(plan.lingering(Double($0)), plan.lingering(Double($0)) + 1), incomingVoice(drop, Double($0), Double($0 + 1))) >= DJPlanner.voiced
            }
        }

        /// The best place where the two tracks meet, then the best at another one.
        func meetings(from first: Double, to end: Double) -> [(plan: DJPlan, fit: Double)] {
            guard let meeting = DJMeeting(from: out, to: inc, tempo: tempo) else { return [] }
            var found: [(plan: DJPlan, fit: Double)] = []
            // Those after which the incoming does not fall back come first, whatever the others give.
            let places = meeting.places(from: Int((out.beat(at: max(0, first)) - 0.01).rounded(.up))).filter { $0.match.fit >= DJMeeting.least }
            for place in places.filter({ $0.match.worth.fallen == 0 }) + places.filter({ $0.match.worth.fallen > 0 }) {
                let shape = place.shape
                let drop = DJDrop(time: inc.time(ofBeat: Double(place.theirs)), breakBeats: 0, kickBeats: 32, level: 0), target = out.time(ofBeat: Double(place.ours))
                let exit = target - (Double(shape.steady + shape.ramp) + DJPlanner.lead) * tempo.beat
                guard exit < end else { continue }
                // Its render may be refused for either track's passage: another of both, or at least another way in.
                let same = found.filter { abs($0.plan.target - target) < 1 && abs($0.plan.drop - drop.time) < 1 && $0.plan.match?.ride == place.match.ride }
                guard !same.contains(where: { $0.plan.match?.tune == place.match.tune && $0.plan.match?.entry == place.match.entry }), same.count < 3 else { continue }
                guard found.count(where: { abs($0.plan.drop - drop.time) < 1 }) < 8, found.count(where: { abs($0.plan.target - target) < 1 }) < 8 else { continue }
                guard drop.time >= 0, ride(drop) > DJPlanner.deepestRide - 1 else { continue }
                found.append((DJPlan(recipe: .meeting, drop: drop.time, target: target, beats: shape.steady, rampBeats: shape.ramp,
                                     exit: exit, outgoing: out, incoming: inc,
                                     seed: request.seed, match: place.match), max(0.1, place.match.fit)))
                if found.count == 24 { break }
            }
            func holds(_ x: (plan: DJPlan, fit: Double)) -> Bool { x.plan.match?.worth.fallen == 0 }
            // Once a plan is about to be rendered, only what is still ahead can stand in for it, and only a render tells which place is the best:
            // the soonest of those worth trying goes first.
            if let best = found.first, let first = found.indices.filter({ holds(found[$0]) == holds(best) && found[$0].fit >= best.fit / 3 }).min(by: { found[$0].plan.target < found[$1].plan.target }) {
                found.insert((found.remove(at: first).plan, best.fit), at: 0)
            }
            return found
        }

        private func lengths(_ recipe: DJRecipe) -> [Int] {
            switch recipe {
            case .bassSwap: [16, 32, 64]
            case .loopRide: [32, 64]
            case .rollSlam: [16, 32]
            case .vocalTease: [32, 48]
            case .echoOut: [12]
            case .dropSwap, .brake: [16]
            case .hotCueTrade: [32]
            // Long enough for the two builds to be heard together.
            case .doubleDrop: [32, 48]
            case .fakeDrop: [32, 40]
            case .longBlend: [48, 64, 80]
            case .meeting: []
            }
        }

        // MARK: What each recipe needs

        /// nil: it does not suit; else how well (1: as usual).
        func fit(_ plan: DJPlan, _ exit: Exit, _ drop: DJDrop) -> Double? {
            let n = plan.beats, b = Double(n), voiced = DJPlanner.voiced
            if plan.recipe == .dropSwap {
                // Its last kicks were danced to, then its own wait, neither a fill nor endless.
                guard exit.isDrop, exit.hold == 0, exit.since >= DJPlanner.payoff,
                      let own = out.drops.first(where: { abs($0.time - exit.time) < out.beat / 2 }), (12...100).contains(own.breakBeats),
                      plan.kicks(-8, 0) <= 0.5, plan.voice(-2, 0) < voiced else { return nil }
                // An end with no life in it: a rise is played on its own kick, or another recipe first.
                if plan.isSlack { return plan.knock == nil || plan.bare > 32 ? 0.5 : 1 }
                // A long wait: another recipe first.
                return plan.bare > 32 ? 0.5 : own.breakBeats >= 24 ? 1.6 : 1
            }
            if plan.recipe == .doubleDrop {
                // Beyond that the outgoing, heard for 28 beats more, would be bent too far.
                guard abs(tempo.gap) <= 0.06, exit.hold == 0, exit.isDrop, exit.since >= DJPlanner.payoff,
                      out.drops.contains(where: { abs($0.time - plan.target) < out.beat / 2 && $0.kickBeats >= 32 }),
                      keysApart ?? 0 <= 2, plan.voice(0, 32) < 0.5 || incomingVoice(drop, 0, 32) < 0.5, !voices(plan, drop, -n, 32),
                      drop.breakBeats >= n - 2, incomingKick(drop, -b, -1) <= 0.1, plan.target + 34 * tempo.beat < out.musicEnd,
                      // Two breaks at once for longer than that, and the floor is empty.
                      plan.bare <= 32, plan.kicks(-b, 0) >= 0.25 else { return nil }
                return keysApart.map { [4, 2, 1][$0] } ?? 1
            }
            // A drop is not taken back before it has been danced to; nobody is cut in the middle of a word.
            guard exit.since >= DJPlanner.payoff, plan.voice(-4, exit.hold > 0 ? 0 : 2) < voiced else { return nil }
            let kicks = plan.kicks(-b, 0)
            // The two melodies together: the longer, the closer their keys.
            let clash = keysApart.map { $0 <= 1 ? 1.15 : $0 == 2 ? 1 : n >= 64 ? 0.4 : 0.65 } ?? 0.9
            switch plan.recipe {
            case .bassSwap:
                guard drop.breakBeats >= n - 2, incomingKick(drop, -b, -1) <= 0.1, kicks >= 0.85, !voices(plan, drop, -n, -1) else { return nil }
                return (n == 64 ? 1.2 : n == 16 ? 0.7 : 1) * clash
            case .rollSlam:
                guard plan.roll != nil, plan.kicks(-b - 16, -b) >= 0.85 else { return nil }
                return n == 32 ? 0.8 : 1
            case .vocalTease:
                guard let phrase = DJPlanner.phrases(inc).first, kicks >= 0.85, plan.voice(-b, 0) < 0.5 else { return nil }
                return phrase.score > 0.8 ? 2 : 1.4
            case .echoOut:
                // The beat that rings must have something in it.
                guard plan.kicks(-28, -4) >= 0.8, plan.kicks(-6, -4) >= 0.99 else { return nil }
                return 1
            case .brake:
                guard plan.kicks(-28, -4) >= 0.8, plan.kicks(-6, 0) >= 0.8 else { return nil }
                // Without a build to carry the fall, it would be a hole; under two bars of it, the next track comes in all at once.
                return plan.build >= 8 && !atOdds && !voices(plan, drop, -Int(plan.build), -1) ? clash : nil
            case .loopRide:
                guard let hook = DJPlanner.hook(inc, after: drop.time), exit.hold == 0, plan.kicks(-b, -b / 2) >= 0.85, !voices(plan, drop, -16, -1),
                      incomingKick(drop, -16, 0) <= 0.1, plan.voice(-b / 2, 0) < voiced else { return nil }
                // Best when the outgoing breaks down as the loop takes over.
                return (plan.kicks(-b / 2, 0) < 0.3 ? 2 : hook.score > 0.8 ? 1.2 : 1) * clash
            case .hotCueTrade:
                // Its melody comes back several times over the other's: never in a key at odds with it.
                guard abs(tempo.gap) <= 0.06, kicks >= 0.9, incomingVoice(drop, 0, 4) < voiced, !atOdds else { return nil }
                return clash
            case .fakeDrop:
                guard drop.breakBeats >= n - 2, plan.kicks(-b, -16) >= 0.85, incomingVoice(drop, 0, 4) < voiced, !voices(plan, drop, -n, -16) else { return nil }
                // The real one must be worth twice the false one; and the next
                // track is not shown for nothing: well behind the outgoing, or behind it to the end.
                let at = Int(inc.beat(at: drop.time).rounded())
                guard inc.lack(at..<at + 16) <= 3, plan.stays || plan.isDiscreet else { return nil }
                return clash
            case .longBlend:
                // Two melodies for half a minute: the same notes, or all but one or
                // two. Two apart or unknown, the render tells if they go together.
                guard keysApart ?? 0 <= 2, kicks >= 0.85, !voices(plan, drop, -n, -1), incomingKick(drop, -Double(plan.entry), -1) <= 0.1 else { return nil }
                if plan.entry < n {
                    // The words come a phrase before the build: they must be there, and the build long all the same.
                    guard plan.entry >= max(32, n - 16), plan.singer == .incoming, !DJPlanner.phrases(inc).isEmpty else { return nil }
                }
                return (n >= 64 ? 1.4 : 1) * (keysApart.map { [1.3, 1.2, 0.8][$0] } ?? 0.9) * (plan.singer == nil ? 0.7 : 1)
            case .dropSwap, .doubleDrop, .meeting:
                return nil
            }
        }

        /// Who sings in a long blend: the incoming when its build has words, else
        /// the outgoing by a phrase already heard, else the incoming if nobody else does.
        private func singer(_ plan: DJPlan, _ drop: DJDrop) -> DJPlan.Singer? {
            let words = { (beats: Range<Int>, voice: (Double) -> Float) in beats.count { voice(Double($0)) >= DJPlanner.voiced } > 1 }
            if words(-plan.entry..<0, { incomingVoice(drop, $0, $0 + 1) }) { return .incoming }
            if !DJPlanner.reminders(plan, entered: request.entered).isEmpty { return .outgoing }
            return DJPlanner.phrases(inc).isEmpty || words(-plan.beats..<0, { plan.voice($0, $0 + 1) }) ? nil : .incoming
        }

        private var keysApart: Int? { DJPlanner.keysApart(out.key, inc.key) }

        /// Further apart than any two tracks heard together to good effect so far.
        private var atOdds: Bool { keysApart.map { $0 > 4 } ?? false }

        private func range(_ drop: DJDrop, _ from: Double, _ to: Double) -> Range<Int> {
            let a = Int((inc.beat(at: drop.time) + from + 0.01).rounded())
            return a..<max(a + 1, Int((inc.beat(at: drop.time) + to + 0.01).rounded()))
        }

        private func incomingKick(_ drop: DJDrop, _ from: Double, _ to: Double) -> Double {
            let range = range(drop, from, to)
            return Double(range.count { inc.kick.indices.contains($0) && inc.kick[$0] }) / Double(range.count)
        }

        private func incomingVoice(_ drop: DJDrop, _ from: Double, _ to: Double) -> Float { inc.vocal.highest(range(drop, from, to)) }

        /// Two voices at once for more than a beat.
        private func voices(_ plan: DJPlan, _ drop: DJDrop, _ from: Int, _ to: Int) -> Bool {
            (from..<to).count {
                min(plan.voice(Double($0), Double($0 + 1)), incomingVoice(drop, Double($0), Double($0 + 1))) >= DJPlanner.voiced
            } > 1
        }

        /// Share of those beats of the outgoing with a kick.
        private func share(_ range: Range<Int>) -> Double {
            Double(range.count { out.kick.indices.contains($0) && out.kick[$0] }) / Double(max(1, range.count))
        }
    }

    /// Steps between two keys on the circle of fifths, minors counted as their relative major; nil: one is unknown.
    static func keysApart(_ a: DJKey?, _ b: DJKey?) -> Int? {
        guard let a, let b else { return nil }
        return TrackKey.steps(a, b)
    }

    /// The incoming's best phrases to announce it with: the first that is clean once alone will do.
    static func phrases(_ track: DJTrack) -> [DJClip] {
        // Alone in the track where nothing can take it out of the music; else what is left once alone decides.
        #if os(tvOS)
        let least: Float = 0.6
        #else
        let least: Float = 0.4
        #endif
        return Array(track.phrases.filter { $0.score > least && $0.beats >= 1 && $0.beats <= 8.5 }.prefix(5))
    }

    /// The outgoing's phrases to remember it by: heard since it came in, before the blend.
    static func reminders(_ plan: DJPlan, entered: Double) -> [DJClip] {
        let track = plan.outgoing
        var found = phrases(track)
        #if !os(tvOS)
        // Taken out of its music, and cut under an echo: any place where it surely sings will do.
        var n = 0
        while n < track.vocal.count {
            let run = track.vocal[n...].prefix { $0 >= 0.7 }.count
            if run >= 2 { found.append(DJClip(start: track.time(ofBeat: Double(n)), beats: Double(min(4, run)), score: 0)) }
            n += run + 1
        }
        #endif
        return Array(found.filter { $0.start >= max(0.5, entered) && $0.start + $0.beats * track.beat < plan.exit }.prefix(8))
    }

    /// The incoming's recognisable beat, from after the drop it comes in on.
    static func hook(_ track: DJTrack, after drop: Double) -> DJClip? {
        track.hooks.first { $0.score > 0.4 && $0.beats >= 4 && $0.start >= drop - 0.05 }
    }
}

extension DJPlan {
    /// Beats from the drop to the untouched incoming file.
    var tail: Int { DJPlanner.tail(recipe, cover: cover) }

    /// What of the outgoing stays over a bare drop, by its place on the
    /// timeline: 0, itself as it runs on; -16, its last bars over again; nil: no melody to hear in either.
    var linger: Double? {
        [0, hold == 0 ? -16 : 0].first { from in
            let beats = (0..<cover).map { from == 0 ? Double($0) : from + Double($0 % 16) }
            // Up to the end of its music, and nobody is cut in the middle of a word to start it over.
            guard from < 0 || hold > 0 || target + Double(cover + 2) * DJTempo(from: outgoing, to: incoming).beat < outgoing.musicEnd,
                  from == 0 || voice(from, 0) < DJPlanner.voiced else { return false }
            return stride(from: 0, to: cover, by: 8).allSatisfy { a in
                let own = Array(Set(beats[a..<a + 8].flatMap { self.beats($0, $0 + 1) }))
                return outgoing.body(own) >= outgoing.usualLoudness - 9 && outgoing.lack(own) <= 4.5
            }
        }
    }

    /// Where on the timeline the outgoing heard over the drop comes from.
    func lingering(_ beat: Double) -> Double { linger == -16 ? beat.truncatingRemainder(dividingBy: 16) - 16 : beat }

    /// `fakeDrop`: the outgoing's melody stays up to the last bar, under the false drop and what follows.
    var stays: Bool {
        recipe == .fakeDrop && DJPlanner.keysApart(outgoing.key, incoming.key) ?? 0 <= 2 && voice(-16, -4) < DJPlanner.voiced && bodies(-16, -4).outgoing >= -9
    }

    /// `fakeDrop`: the build is well behind the outgoing's melody by itself, 6 dB or more.
    var isDiscreet: Bool {
        let level = bodies(-Double(beats), -16)
        return level.incoming <= level.outgoing - 6
    }

    /// Beats at the incoming's tempo before a short recipe or a loop starts: the dancers settle into it, and it can be checked.
    var steady: Int { max([.rollSlam, .echoOut, .brake, .hotCueTrade].contains(recipe) ? 16 : 0, hold > 0 ? hold + 16 - beats : 0) }

    /// Seconds from the bridge's start to the untouched incoming file, at most.
    public var longestBridge: Double {
        let beats = Double(self.beats + steady + rampBeats + tail) + DJPlanner.lead + 2
        return beats * max(DJTempo(from: outgoing, to: incoming).beat, incoming.beat)
    }

    /// Beats before the drop where the next track is first heard, or its tempo reached.
    var length: Int { match?.entry ?? beats }

    /// Where on the timeline the outgoing heard at `beat` comes from: itself, unless its last bars are held.
    func source(_ beat: Double) -> Double {
        let hold = Double(hold)
        return hold == 0 || beat < -hold ? beat : -hold - 16 + (beat + hold).truncatingRemainder(dividingBy: 16)
    }

    /// The outgoing's own beats heard between two beats of the timeline.
    func beats(_ from: Double, _ to: Double) -> [Int] {
        let step = DJTempo(from: outgoing, to: incoming).beat
        // Twice a beat, for a track counted at half its tempo.
        return stride(from: from, to: to - 0.01, by: 0.5).map { Int((outgoing.beat(at: target + source($0) * step) + 0.01).rounded(.down)) }
    }

    /// Share of those beats with a kick of the outgoing.
    func kicks(_ from: Double, _ to: Double) -> Double {
        let beats = beats(from, to)
        return Double(beats.count { outgoing.kick.indices.contains($0) && outgoing.kick[$0] }) / Double(max(1, beats.count))
    }

    /// Beats of the outgoing without bass just before the drop's place.
    var bare: Int {
        let lows = outgoing.bands.map { $0.first ?? 0 }, end = min(lows.count, Int(outgoing.beat(at: target).rounded()))
        guard end > 0 else { return 0 }
        let loud = lows.sorted()[lows.count * 8 / 10]
        return lows[..<end].reversed().prefix { $0 < loud - 10 }.count
    }

    /// `dropSwap` on an end that has let go of its beat for eight bars and
    /// stays well under it: nothing in it leads to a drop.
    var isSlack: Bool { kicks(-32, -16) < 0.5 && kicks(-16, 0) < 0.25 && loudness(-32, -4) <= outgoing.usualLoudness - 4.5 }

    /// The outgoing's cleanest kick, by its place on the timeline: in the
    /// middle of its beat, bass at full level, as little as can be over it, and no voice.
    var knock: Double? {
        let lows = outgoing.bands.map { $0.first ?? 0 }
        guard !lows.isEmpty else { return nil }
        let loud = lows.sorted()[lows.count * 8 / 10], step = DJTempo(from: outgoing, to: incoming).beat
        func bare(_ at: Double) -> Float? {
            let n = Int(outgoing.beat(at: target + at * step).rounded())
            guard kicks(at: at - 1), kicks(at: at), kicks(at: at + 1), lows.indices.contains(n), lows[n] > loud - 3,
                  voice(at, at + 1) < DJPlanner.voiced else { return nil }
            return lows[n] - Float(10 * log10(outgoing.bands[n].dropFirst().reduce(1e-9) { $0 + pow(10, Double($1) / 10) }))
        }
        let found = stride(from: -160.0, to: -32, by: 1).compactMap { at in bare(at).map { (at: at, bare: $0) } }
        // Under that, it would bring its melody along.
        return found.max { $0.bare < $1.bare }.flatMap { $0.bare >= 5 ? $0.at : nil }
    }

    /// Beats before the drop where the incoming's own build comes in: as many phrases as its break has, `beats` at most.
    var entry: Int {
        let rest = incoming.drops.first { abs($0.time - drop) < incoming.beat / 2 }?.breakBeats ?? 0
        return stride(from: beats, to: 16, by: -16).first { rest >= $0 - 2 } ?? 16
    }

    /// Level of the melodies in those beats, each against its track's usual loudness.
    func bodies(_ from: Double, _ to: Double) -> (outgoing: Double, incoming: Double) {
        let first = Int((incoming.beat(at: drop) + from + 0.01).rounded())
        return (outgoing.body(Array(Set(beats(from, to)))) - outgoing.usualLoudness,
                incoming.body(Array(first..<max(first + 1, first + Int(to - from)))) - incoming.usualLoudness)
    }

    /// The same for the incoming alone, `count` beats from there.
    func body(_ from: Double, _ count: Int) -> Double {
        let first = Int((incoming.beat(at: drop) + from + 0.01).rounded())
        return incoming.body(Array(first..<first + count)) - incoming.usualLoudness
    }

    /// How much softer than the incoming usually is the phrase it comes in on in a `meeting`, up to a point, in dB.
    var lift: Double {
        guard let match else { return 0 }
        let n = Int(incoming.beat(at: drop).rounded())
        return DJMeeting.lift(incoming, n, match.ride)
    }

    /// Whether the incoming opens up as the outgoing leaves a `meeting`.
    var pays: Bool { match.map { DJMeeting.pays(incoming, Int(incoming.beat(at: drop).rounded()), $0.ride) } ?? false }

    /// Where the outgoing's recognisable beat is on its own timeline, for `longBlend`; nil: none in phase.
    var reminder: Double? {
        let step = DJTempo(from: outgoing, to: incoming).beat
        for clip in outgoing.hooks where clip.beats >= 4 && clip.score > 0.4 {
            let at = (clip.start - target) / step, bar = (at / 4).rounded() * 4
            if abs(at - bar) < 0.1, bar < -Double(beats), kicks(bar, bar + 4) >= 0.99 { return bar }
        }
        return nil
    }

    /// Loudness of those beats, against `usualLoudness` of the outgoing.
    func loudness(_ from: Double, _ to: Double) -> Double {
        let beats = Set(beats(from, to)).map { pow(10, outgoing.loudness($0..<$0 + 1) / 10) }
        return beats.isEmpty ? -60 : 10 * log10(beats.reduce(0, +) / Double(beats.count) + 1e-9)
    }

    func voice(_ from: Double, _ to: Double) -> Float {
        beats(from, to).map { outgoing.vocal.indices.contains($0) ? outgoing.vocal[$0] : 0 }.max() ?? 0
    }

    /// The bars of the outgoing worth looping for `rollSlam`, by where they
    /// are on its own timeline: its recognisable beat when it is near and in
    /// phase, else the last whole ones. A kick on each beat, its full level, and never a voice.
    var roll: Double? {
        let long = beats > 16 ? 8.0 : 4, usual = outgoing.usualLoudness
        func suits(_ bar: Double) -> Bool {
            source(bar + long - 1) == source(bar) + long - 1 && kicks(bar, bar + long) >= 0.99 && voice(bar, bar + long) < DJPlanner.voiced
                && loudness(bar, bar + long) > usual - 2
        }
        let step = DJTempo(from: outgoing, to: incoming).beat
        if hold == 0, long == 4 {
            for clip in outgoing.hooks where clip.beats >= 4 && clip.score > 0.5 {
                let at = (clip.start - target) / step, bar = (at / 4).rounded() * 4
                // Beats of its own start a bar of ours: else the loop would turn the rhythm around.
                if abs(at - bar) < 0.1, bar >= -160, bar <= -16, suits(bar) { return bar }
            }
        }
        let from = -Double(beats)
        return stride(from: from, through: from - 16, by: -4).first(where: suits).map(source)
    }
}

extension DJTrack {
    /// Loudness of some beats as the ear weighs the bands, in dB: to compare passages, right within a decibel or so between tracks.
    func loudness(_ beats: Range<Int>) -> Double {
        let range = beats.clamped(to: level.indices)
        guard !range.isEmpty else { return -60 }
        // Below 150 Hz, 150-600, 600-2000, 2000-6000, above.
        let weights = [0.5, 0.95, 1.3, 2.3, 2.5]
        let sum = range.reduce(0.0) { sum, n in
            guard bands.indices.contains(n), bands[n].count == weights.count else { return sum + pow(10, Double(level[n]) / 10) }
            return sum + zip(weights, bands[n]).reduce(0) { $0 + $1.0 * pow(10, Double($1.1) / 10) }
        }
        return 10 * log10(sum / Double(range.count) + 1e-9)
    }

    /// Level of some beats where melodies and voices are, 150 to 6000 Hz as the ear weighs them, in dB.
    func body(_ beats: [Int]) -> Double {
        let found = beats.filter { level.indices.contains($0) }
        guard !found.isEmpty else { return -60 }
        let sum = found.reduce(0.0) { sum, n in
            guard bands.indices.contains(n), bands[n].count == 5 else { return sum + pow(10, Double(level[n]) / 10) }
            return sum + zip([0.95, 1.3, 2.3], bands[n][1...3]).reduce(0) { $0 + $1.0 * pow(10, Double($1.1) / 10) }
        }
        return 10 * log10(sum / Double(found.count) + 1e-9)
    }

    /// Mids then highs of some beats as the ear weighs them, in dB; nil: unknown.
    func uppers(_ beats: [Int]) -> (mids: Double, highs: Double)? {
        let found = beats.filter { bands.indices.contains($0) && bands[$0].count == 5 }
        guard !found.isEmpty else { return nil }
        func level(_ weights: [(Int, Double)]) -> Double {
            10 * log10(found.reduce(0) { sum, n in weights.reduce(sum) { $0 + $1.1 * pow(10, Double(bands[n][$1.0]) / 10) } } / Double(found.count) + 1e-9)
        }
        return (level([(1, 0.95), (2, 1.3)]), level([(3, 2.3), (4, 2.5)]))
    }

    /// Those of its full phrases: one in five with their kick has more.
    var full: (mids: Double, highs: Double)? {
        let found = stride(from: 0, to: kick.count - 16, by: 8).filter { kick[$0..<$0 + 16].count(where: { $0 }) >= 13 }.compactMap { uppers(Array($0..<$0 + 16)) }
        guard !found.isEmpty else { return nil }
        return (found.map(\.mids).sorted()[found.count * 8 / 10], found.map(\.highs).sorted()[found.count * 8 / 10])
    }

    /// How far under its full phrases some beats are, in dB, in the mids or in
    /// the highs, where it lacks the most: a kick and its bass alone are as loud as all of it.
    func lack(_ beats: some Sequence<Int>) -> Double {
        guard let own = uppers(Array(beats)), let full else { return 0 }
        return max(full.mids - own.mids, full.highs - own.highs)
    }

    /// Beats before what comes in at `n` is full: 0, at once; nil, not within 64.
    /// The drops that were liked lack 4.3 dB at most, those that sounded empty over 5.5.
    func fills(from n: Int) -> Int? {
        guard lack(n..<n + 16) > 5.5 else { return 0 }
        return stride(from: 8, through: 64, by: 8).first { lack(n + $0..<n + $0 + 8) <= 4.5 && lack(n + $0..<n + $0 + 16) <= 4.5 }
    }

    /// Whether the first bar from there is as full as the sixteen beats, lows
    /// included: else the drop comes in small, whatever its average.
    func opensFull(_ n: Int) -> Bool {
        guard bands.indices.contains(n), bands.indices.contains(n + 15) else { return true }
        func low(_ beats: Range<Int>) -> Double { 10 * log10(beats.reduce(0) { $0 + pow(10, Double(bands[$1].first ?? 0) / 10) } / Double(beats.count) + 1e-9) }
        return loudness(n..<n + 4) >= loudness(n..<n + 16) - 2 && low(n..<n + 4) >= low(n..<n + 16) - 2
    }

    /// That of its beat, by its three phrases that are as loud as it usually is.
    var usualLoudness: Double {
        let found = usualPhrases.map { pow(10, loudness($0..<$0 + 16) / 10) }
        return found.isEmpty ? Double(groove) : 10 * log10(found.reduce(0, +) / Double(found.count))
    }

    /// How far those beats are under what one has in the ear by then: its usual phrases, or its beat over the last 64 before them when that was more.
    /// LU, strikes a beat, dB above 600 Hz; 0 when they are not.
    func short(_ beats: Range<Int>) -> (loud: Double, hits: Double, high: Double) {
        let usual = usualPhrases.flatMap { Array($0..<$0 + 16) }.filter(bands.indices.contains), there = beats.filter(bands.indices.contains)
        guard !usual.isEmpty, !there.isEmpty, rhythm.count == 4 * bands.count, kick.count == bands.count else { return (0, 0, 0) }
        let last = (beats.lowerBound - 64..<beats.lowerBound).filter { bands.indices.contains($0) && kick[$0] }
        func most(_ what: ([Int]) -> Double) -> Double { max(0, max(what(usual), last.count < 32 ? -.infinity : what(last)) - what(there)) }
        func loud(_ x: [Int]) -> Double { 10 * log10(x.reduce(0) { $0 + pow(10, loudness($1..<$1 + 1) / 10) } / Double(x.count) + 1e-9) }
        func high(_ x: [Int]) -> Double { 10 * log10(x.reduce(0) { $0 + bands[$1].dropFirst(2).reduce(0) { $0 + pow(10, Double($1) / 10) } } / Double(x.count) + 1e-9) }
        func hits(_ x: [Int]) -> Double { Double(x.reduce(0) { sum, n in sum + (0..<4).count { rhythm[rhythm.startIndex + 4 * n + $0] > DJMeeting.strike } }) / Double(x.count) }
        return (most(loud), most(hits), most(high))
    }

    /// First beats of the three phrases of 16 closest to its usual level.
    var usualPhrases: [Int] {
        stride(from: 0, to: level.count - 16, by: 16).map { first in
            let mean = level[first..<first + 16].reduce(0) { $0 + pow(10, $1 / 10) } / 16
            return (first: first, apart: abs(10 * log10(mean + 1e-9) - groove))
        }.sorted { ($0.apart, $0.first) < ($1.apart, $1.first) }.prefix(3).map(\.first)
    }
}

private extension [Float] {
    func highest(_ range: Range<Int>) -> Float { self[range.clamped(to: indices)].max() ?? 0 }
}
