import Foundation

/// One track as « Enchaîner » sees it.
public struct FlowItem: Equatable, Sendable {
    public let id: String
    /// The main artist (id, or name when it has none).
    public let artist: String
    /// nil: unknown.
    public let bpm: Double?
    /// 0…1 (`TrackTempo.bpm`).
    public let tempoTrust: Double
    /// 0 (calm) … 1 (intense).
    public let energy: Double
    /// nil: unknown, or too doubtful to count.
    public let key: DJKey?
    /// 0…1 (`TrackTempo.knownKey`).
    public let keyTrust: Double

    public init(id: String, artist: String, bpm: Double?, tempoTrust: Double, energy: Double, key: DJKey? = nil, keyTrust: Double = 0) {
        self.id = id
        self.artist = artist
        self.bpm = bpm.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        self.tempoTrust = self.bpm == nil ? 0 : min(1, max(0, tempoTrust.isFinite ? tempoTrust : 0))
        self.energy = energy.isFinite ? min(1, max(0, energy)) : 0.5
        self.key = key
        self.keyTrust = key == nil ? 0 : min(1, max(0, keyTrust.isFinite ? keyTrust : 0))
    }
}

/// The energy a flowing order follows, from 0 (start) to 1 (end).
public enum FlowShape: Sendable {
    /// Level: only the neighbours matter.
    case steady
    /// Starts low, climbs to a peak at 70 %, eases off at the end: a playlist's.
    case wave
    case curve(@Sendable (Double) -> Double)

    func value(at x: Double) -> Double? {
        switch self {
        case .steady: return nil
        case .wave: return FlowOrder.wave(x)
        case .curve(let f): return f(x)
        }
    }
}

/// Orders tracks so each leads into the next: close tempos (double or half
/// time counts as close), no sudden jump in energy, keys that go together,
/// the same artist not twice within 3 tracks, along an energy curve. Pure: the same tracks give
/// the same order whatever order they come in.
public enum FlowOrder {
    /// 4 %: AutoMix calls a tempo steady within this (`steadyTolerance`).
    static let closeGap = log2(1.04)
    /// 8 %: AutoMix still beatmatches within this (`AutoMixPlanner.maxStretch`).
    static let stretchGap = log2(1.08)
    /// What a step to or from a track of unknown tempo costs: more than a
    /// good known neighbour, less than a bad one.
    static let unknownTempoCost = 0.35
    static let tempoWeight = 0.6
    static let energyWeight = 2.5
    /// What two keys that clash cost, both sure: less than leaving the tempos
    /// AutoMix can beatmatch. The key only picks among good neighbours.
    static let keyWeight = 0.4
    /// Keys two steps apart, or one unknown: neither good nor bad.
    static let neutralKeyCost = 0.5
    /// An energy step this small is free.
    static let energyStep = 0.12
    static let artistPenalty = 1.0
    /// Reversals tried by the 2-opt pass: segments this long at most.
    static let maxSegment = 16
    static let maxPasses = 4
    /// Above this, the greedy order only.
    static let maxImproved = 1000

    /// The distance between two tempos in octaves, double and half time
    /// counting as near (with a small cost: a half-time step is felt).
    public static func tempoGap(_ a: Double, _ b: Double) -> Double {
        guard a > 0, b > 0, a.isFinite, b.isFinite else { return .infinity }
        let d = log2(b / a)
        return min(abs(d), abs(d - 1) + 0.015, abs(d + 1) + 0.015)
    }

    /// 0 to 0.2 within 4 %, 0.2 to 0.8 up to 8 % (AutoMix may still lay the
    /// beats on each other), then up to 1.8. Weighed by how far both tempos
    /// are trusted; the rest costs as an unknown tempo.
    public static func tempoCost(_ a: (bpm: Double?, trust: Double)?, _ b: (bpm: Double?, trust: Double)?) -> Double {
        guard let a, let b, let x = a.bpm, let y = b.bpm else { return unknownTempoCost }
        let gap = tempoGap(x, y)
        let known: Double
        if gap <= closeGap {
            known = 0.2 * gap / closeGap
        } else if gap <= stretchGap {
            known = 0.2 + 0.6 * (gap - closeGap) / (stretchGap - closeGap)
        } else {
            known = 0.8 + min(1, (gap - stretchGap) / stretchGap)
        }
        let w = min(1, max(0, a.trust)) * min(1, max(0, b.trust))
        return w * known + (1 - w) * unknownTempoCost
    }

    static func tempoCost(_ a: FlowItem, _ b: FlowItem) -> Double {
        tempoCost((a.bpm, a.tempoTrust), (b.bpm, b.tempoTrust))
    }

    /// 0 for the same notes (a key and its relative), 0.15 for a neighbour on
    /// the circle of fifths, 0.5 two steps away, 1 further. As far as the less
    /// sure of the two is trusted; the rest costs as an unknown key. The
    /// tempos play no part: AutoMix stretches without changing the pitch.
    public static func keyCost(_ a: (key: DJKey?, trust: Double), _ b: (key: DJKey?, trust: Double)) -> Double {
        guard let x = a.key, let y = b.key else { return neutralKeyCost }
        let steps = TrackKey.steps(x, y)
        let known = steps == 0 ? 0 : steps == 1 ? 0.15 : steps == 2 ? neutralKeyCost : 1
        let w = min(1, max(0, min(a.trust, b.trust)))
        return w * known + (1 - w) * neutralKeyCost
    }

    /// 0.35 rising to 0.85 at 70 %, then easing to 0.6 (smoothstep both ways).
    static func wave(_ x: Double) -> Double {
        let x = min(1, max(0, x))
        if x <= 0.7 {
            let t = x / 0.7
            return 0.35 + 0.5 * t * t * (3 - 2 * t)
        }
        let t = (x - 0.7) / 0.3
        return 0.85 - 0.25 * t * t * (3 - 2 * t)
    }

    /// Indices of `items` in flowing order. `opening`: the id of the track
    /// to start with, if it is there.
    public static func order(_ items: [FlowItem], shape: FlowShape = .wave, opening: String? = nil) -> [Int] {
        let n = items.count
        guard n > 1 else { return Array(items.indices) }
        // The input's order plays no part: ties go to the lowest id.
        let sorted = items.indices.sorted { a, b in
            let (x, y) = (items[a], items[b])
            if x.id != y.id { return x.id < y.id }
            if x.artist != y.artist { return x.artist < y.artist }
            if x.energy != y.energy { return x.energy < y.energy }
            return (x.bpm ?? 0) < (y.bpm ?? 0)
        }
        let list = sorted.map { items[$0] }
        let plan = Plan(list, shape: shape)

        var out: [Int] = []
        var left = Array(0..<n)
        let first = opening.flatMap { id in left.first { list[$0].id == id } }
            ?? left.min { plan.cost(of: $0, at: 0, after: []) < plan.cost(of: $1, at: 0, after: []) }!
        out.append(first)
        left.removeAll { $0 == first }
        while !left.isEmpty {
            let k = out.count
            var best = 0, bestCost = Double.infinity
            for (i, j) in left.enumerated() {
                let c = plan.cost(of: j, at: k, after: out)
                if c < bestCost { (best, bestCost) = (i, c) }
            }
            out.append(left.remove(at: best))
        }
        if n <= maxImproved { plan.improve(&out, fixedFirst: opening != nil) }
        return out.map { sorted[$0] }
    }

    /// The same tracks, in flowing order.
    public static func order(_ tracks: [Track], tempos: [String: TrackTempo], library: UserLibrary,
                             settings: TasteSettings, shape: FlowShape = .wave, opening: String? = nil,
                             now: Date = Date()) -> [Track] {
        let flow = items(tracks, tempos: tempos, library: library, settings: settings, now: now)
        return order(flow, shape: shape, opening: opening).map { tracks[$0] }
    }

    /// Tracks as items: the tempo and key known of them, and their energy from what
    /// was measured and the usual clues (genre, the artist's sub-style, the
    /// title, the listener's playlist names), as the mood mixes estimate it.
    public static func items(_ tracks: [Track], tempos: [String: TrackTempo], library: UserLibrary,
                             settings: TasteSettings, now: Date = Date()) -> [FlowItem] {
        let index = GenreIndex(library, settings, now: now)
        let hints = TrackMood.playlistHints(library)
        let styles = StyleIndex()
        return tracks.map { t in
            let tempo = tempos[t.id]
            var evidence = TrackMood.evidence(for: t, genre: index.genre(of: t), mood: nil, playlistHint: hints[t.id])
            if let found = t.artists.first.flatMap(styles.styles) {
                evidence.append(TrackMood.Evidence(e: found.energy, c: 0.4 * found.trust))
            }
            if let measured = tempo?.energy { evidence.append(TrackMood.Evidence(e: measured, c: 0.7)) }
            let bpm = tempo?.bpm, key = tempo?.knownKey
            return FlowItem(id: t.id, artist: MixEngine.mainArtist(t), bpm: bpm?.value, tempoTrust: bpm?.trust ?? 0,
                            energy: TrackMood.estimate(evidence).energy, key: key?.key, keyTrust: key?.trust ?? 0)
        }
    }

    /// The costs of one set of items: their energy ranks and each slot's
    /// target rank on the curve.
    private struct Plan {
        let items: [FlowItem]
        let percentile: [Double]
        /// nil: level, no target past the first track.
        let target: [Double]?

        init(_ items: [FlowItem], shape: FlowShape) {
            self.items = items
            let n = items.count
            let spread = { (i: Int) -> Double in n > 1 ? Double(i) / Double(n - 1) : 0.5 }
            // Ranks against ranks, as `MixEngine.arcOrder`: estimates crowd
            // around 0.5, ranks spread evenly whatever the values.
            var percentile = [Double](repeating: 0.5, count: n)
            let byEnergy = items.indices.sorted { items[$0].energy != items[$1].energy ? items[$0].energy < items[$1].energy : $0 < $1 }
            for (rank, i) in byEnergy.enumerated() { percentile[i] = spread(rank) }
            self.percentile = percentile
            if case .steady = shape {
                target = nil
            } else {
                let values = (0..<n).map { k in shape.value(at: spread(k)) ?? 0.5 }
                var target = [Double](repeating: 0.5, count: n)
                let slots = (0..<n).sorted { values[$0] != values[$1] ? values[$0] < values[$1] : $0 < $1 }
                for (rank, k) in slots.enumerated() { target[k] = spread(rank) }
                self.target = target
            }
        }

        /// Item `j` at slot `k`, `before` holding the slots before it.
        func cost(of j: Int, at k: Int, after before: [Int]) -> Double {
            cost(j, k, previous: k > 0 ? before[k - 1] : nil, earlier: k > 1 ? before[k - 2] : nil)
        }

        func cost(_ j: Int, _ k: Int, previous: Int?, earlier: Int?) -> Double {
            let item = items[j]
            // Level: the first track sits mid-energy, the others follow their neighbours.
            var c = target.map { abs(percentile[j] - $0[k]) } ?? (k == 0 ? abs(percentile[j] - 0.5) : 0)
            if let previous {
                let p = items[previous]
                c += FlowOrder.tempoWeight * FlowOrder.tempoCost(p, item)
                c += FlowOrder.keyWeight * FlowOrder.keyCost((p.key, p.keyTrust), (item.key, item.keyTrust))
                c += FlowOrder.energyWeight * max(0, abs(item.energy - p.energy) - FlowOrder.energyStep)
                if p.artist == item.artist { c += FlowOrder.artistPenalty }
            }
            if let earlier, items[earlier].artist == item.artist { c += FlowOrder.artistPenalty }
            return c
        }

        /// The cost of slots `from..<to` of `order`.
        func cost(_ order: [Int], from: Int, to: Int) -> Double {
            var c = 0.0
            for k in from..<min(to, order.count) {
                c += cost(order[k], k, previous: k > 0 ? order[k - 1] : nil, earlier: k > 1 ? order[k - 2] : nil)
            }
            return c
        }

        /// Bounded 2-opt: reverses a segment of up to `maxSegment` tracks
        /// when that lowers the cost, a few passes at most. The greedy fill
        /// leaves the hardest tracks for the end; this spreads them back.
        func improve(_ order: inout [Int], fixedFirst: Bool) {
            let n = order.count
            for _ in 0..<FlowOrder.maxPasses {
                var improved = false
                for i in (fixedFirst ? 1 : 0)..<n {
                    for j in (i + 1)..<min(n, i + FlowOrder.maxSegment) {
                        // A reversal changes slots i…j and the two after (their neighbours).
                        let end = min(n, j + 3)
                        let before = cost(order, from: i, to: end)
                        order[i...j].reverse()
                        if cost(order, from: i, to: end) < before - 1e-9 {
                            improved = true
                        } else {
                            order[i...j].reverse()
                        }
                    }
                }
                if !improved { break }
            }
        }
    }
}
