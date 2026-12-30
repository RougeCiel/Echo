import Foundation

/// How loud and how fast the music the listener hears through is, against
/// what a new track would bring. Deezer gives every track's average level (`gain`, in
/// dB: hard techno sits near -6, melodic techno near -10, a piano near -20)
/// but rarely the tempo of techno, which Echo measures on Deezer's excerpt
/// (`TempoStore`): the two tell a soft or slow track from a driving one of
/// the same genre.
public struct SoundTaste: Equatable, Sendable {
    /// Songs of known level it takes to tell.
    static let minimumSongs = 12
    /// What each dB below the floor costs, and the most it may cost.
    static let costPerDB = 0.15
    static let maxCost = 0.45
    /// What an octave outside their tempos costs, and the most it may cost:
    /// 125 BPM for someone who hears 145 to 160 costs 0.25.
    static let costPerOctave = 1.6
    static let maxTempoCost = 0.35

    /// Four out of five songs they hear through are at least this loud.
    let floor: Double
    /// The tempos they hear through (`TrackTempo.pace`), the tenth slowest
    /// and fastest left out; nil until enough are known.
    let tempos: ClosedRange<Double>?

    /// nil until enough songs were heard through.
    init?(_ c: MixContext) {
        let heard = c.stats.tracks.values.filter { t in
            !t.isDJSet && (c.stats.heardShare(of: [t.id]) ?? 0) >= 0.6
        }.compactMap { c.tempos[$0.id] }
        let levels = heard.compactMap(\.level).sorted()
        guard levels.count >= Self.minimumSongs else { return nil }
        floor = levels[levels.count / 5]
        let paces = heard.compactMap(\.pace).sorted()
        tempos = paces.count >= Self.minimumSongs ? paces[paces.count / 10]...paces[paces.count - 1 - paces.count / 10] : nil
    }

    /// 0 for a level like theirs, or unknown.
    func cost(_ level: Double?) -> Double {
        guard let level, level < floor else { return 0 }
        return min(Self.maxCost, Self.costPerDB * (floor - level))
    }

    /// 0 within 3 % of the tempos they hear, or unknown. Too fast costs half
    /// of what too slow does.
    func cost(pace: Double?) -> Double {
        guard let pace, let tempos else { return 0 }
        let slow = log2(tempos.lowerBound * 0.97 / pace), fast = log2(pace / (tempos.upperBound * 1.03)) / 2
        return min(Self.maxTempoCost, Self.costPerOctave * max(0, slow, fast))
    }

    /// A calm mood asks for soft tracks; a catalog genre or an artist asked
    /// for has its own level.
    public static func applies(to r: MixRequest) -> Bool {
        guard r.artist == nil, r.genres.allSatisfy({ SubStyle.of($0).map { $0.energy > MixEngine.calmStyle } ?? false }) else { return false }
        switch r.mood {
        case nil, .energy, .party, .goodMood: return true
        case .chill, .focus, .melancholy: return false
        }
    }

    /// The most played songs whose level Deezer was never asked.
    public static func lookups(_ c: MixContext, limit: Int = 40) -> [String] {
        var plays: [String: Int] = [:]
        for (_, month) in c.stats.months { plays.merge(month.plays, uniquingKeysWith: +) }
        return Array(plays.filter { unasked($0.key, c) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit).map(\.key))
    }

    /// The tracks of a mix just made whose level is worth asking before
    /// making it again; none when the level does not matter.
    public static func lookups(of mix: GeneratedMix, _ r: MixRequest, _ c: MixContext) -> [String] {
        guard applies(to: r), SoundTaste(c) != nil else { return [] }
        return mix.tracks.map(\.id).filter { unasked($0, c) }
    }

    /// The most played songs whose tempo nothing tells yet.
    public static func excerpts(_ c: MixContext, limit: Int) -> [String] {
        var plays: [String: Int] = [:]
        for (_, month) in c.stats.months { plays.merge(month.plays, uniquingKeysWith: +) }
        return Array(plays.filter { unheard($0.key, c) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit).map(\.key))
    }

    /// The tracks of a mix just made whose tempo is worth measuring before
    /// making it again.
    public static func excerpts(of mix: GeneratedMix, _ r: MixRequest, _ c: MixContext) -> [String] {
        guard applies(to: r), SoundTaste(c)?.tempos != nil else { return [] }
        return mix.tracks.map(\.id).filter { unheard($0, c) }
    }

    private static func unheard(_ id: String, _ c: MixContext) -> Bool {
        TempoCache(tracks: c.tempos[id].map { [id: $0] } ?? [:]).needsExcerpt(id)
    }

    private static func unasked(_ id: String, _ c: MixContext) -> Bool {
        TempoCache.isDeezerId(id) && c.tempos[id]?.deezerCheckedAt == nil
    }
}
