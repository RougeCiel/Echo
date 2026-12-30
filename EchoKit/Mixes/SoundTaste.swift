import Foundation

/// How loud the music the listener hears through is, against what a new
/// track would bring. Deezer gives every track's average level (`gain`, in
/// dB: hard techno sits near -6, melodic techno near -10, a piano near -20)
/// but rarely the tempo of techno, so the level is what tells a soft,
/// melodic track from a driving one of the same genre.
public struct SoundTaste: Equatable, Sendable {
    /// Songs of known level it takes to tell.
    static let minimumSongs = 12
    /// What each dB below the floor costs, and the most it may cost.
    static let costPerDB = 0.15
    static let maxCost = 0.45

    /// Four out of five songs they hear through are at least this loud.
    let floor: Double

    /// nil until enough songs were heard through.
    init?(_ c: MixContext) {
        let levels = c.stats.tracks.values.filter { !$0.isDJSet }.compactMap { t -> Double? in
            guard let level = c.tempos[t.id]?.level, let share = c.stats.heardShare(of: [t.id]), share >= 0.6 else { return nil }
            return level
        }.sorted()
        guard levels.count >= Self.minimumSongs else { return nil }
        floor = levels[levels.count / 5]
    }

    /// 0 for a level like theirs, or unknown.
    func cost(_ level: Double?) -> Double {
        guard let level, level < floor else { return 0 }
        return min(Self.maxCost, Self.costPerDB * (floor - level))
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

    private static func unasked(_ id: String, _ c: MixContext) -> Bool {
        TempoCache.isDeezerId(id) && c.tempos[id]?.deezerCheckedAt == nil
    }
}
