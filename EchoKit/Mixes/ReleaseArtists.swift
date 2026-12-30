import Foundation

/// The artists whose new releases are worth looking for: those the listener
/// is into these months, then artists similar to their favourites. A follow
/// from years ago (an import's) of an artist no longer played is left out.
public enum ReleaseArtists {
    /// Heard, liked or followed since: still into them.
    static let window: TimeInterval = 120 * 24 * 3600
    /// Fewer than this (a new listener, an import just made): the rest of
    /// their artists fill in, favourites first.
    static let minimum = 8

    /// `own` artists of the listener's at most, strongest first, then `near`
    /// similar ones, the closest first. `related`: the artists similar to
    /// each favourite, by artist id; `named`: the artists of SoundCloud and
    /// YouTube sets found in the catalog. Catalog artists only.
    public static func pick(_ library: UserLibrary, stats: ListeningStats, settings: TasteSettings, profile: TasteProfile,
                            related: [String: [ArtistSummary]], named: [String: NamedArtists.Entry] = [:], own: Int = 24, near: Int = 16,
                            now: Date = Date(), calendar: Calendar = .current) -> [ArtistRef] {
        let hidden = Set(settings.hiddenArtists.map(\.id))
        func usable(_ id: String) -> Bool { TempoCache.isDeezerId(id) && !hidden.contains(id) }

        let loved = lastSigns(library, stats, named: named, now: now, calendar: calendar)
        let picked = Set(settings.artists.map(\.id))
        var seen = Set<String>()
        // Strongest first, then the follows too new to weigh (latest first).
        let known = (profile.artists.filter { $0.score > 0 }.map(\.item)
            + library.followedArtists.map { ArtistRef(id: $0.item.id, name: $0.item.name) })
            .filter { usable($0.id) && seen.insert($0.id).inserted }
        func isCurrent(_ a: ArtistRef) -> Bool {
            picked.contains(a.id) || loved[a.id].map { now.timeIntervalSince($0) <= window } ?? false
        }
        var mine = Array(known.filter(isCurrent).prefix(own))
        if mine.count < minimum { mine += known.filter { !isCurrent($0) }.prefix(minimum - mine.count) }

        // Similar to what they play now, each favourite's list weighing as it is liked.
        let taken = Set(mine.map(\.id))
        let seeds = profile.artists.filter { taken.contains($0.item.id) && related[$0.item.id] != nil }.prefix(14)
        let similar = Recommender.artists(related: seeds.map { related[$0.item.id] ?? [] }, known: taken.union(hidden),
                                          weights: seeds.map { $0.score.squareRoot() }, limit: near * 2)
            .filter { usable($0.id) }.prefix(near).map { ArtistRef(id: $0.id, name: $0.name) }
        return mine + similar
    }

    /// When each artist was last heard, liked or followed. The date an
    /// import gave to everything at once says nothing.
    static func lastSigns(_ library: UserLibrary, _ stats: ListeningStats, named: [String: NamedArtists.Entry] = [:], now: Date, calendar: Calendar) -> [String: Date] {
        var out: [String: Date] = [:]
        func note(_ id: String, _ date: Date) { out[id] = max(out[id] ?? .distantPast, min(date, now)) }
        func note(_ track: Track, _ date: Date) {
            for a in track.artists { note(a.id, date) }
            guard !named.isEmpty else { return }
            for name in NamedArtists.names(of: track) { if let a = named[NamedArtists.key(name)]?.artist { note(a.id, date) } }
        }
        for h in library.history { note(h.track, h.playedAt) }
        // The history is short: the months remember further.
        for (key, month) in stats.months {
            guard let m = ListeningStats.parse(key),
                  let start = calendar.date(from: DateComponents(year: m.year, month: m.month, day: 1)) else { continue }
            for (id, n) in month.plays where n > 0 { if let t = stats.tracks[id] { note(t, start) } }
        }
        let undated = TasteEngine.undatedLikes(library)
        for t in library.likedTracks where !undated.contains(t.addedAt) { note(t.item, t.addedAt) }
        var together: [Date: Int] = [:]
        for f in library.followedArtists { together[f.addedAt, default: 0] += 1 }
        for f in library.followedArtists where together[f.addedAt] ?? 0 <= 5 { note(f.item.id, f.addedAt) }
        return out
    }
}
