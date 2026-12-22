import Foundation

/// The songs of a playlist already in the library, brought up to date from
/// its source without losing what the listener did with it:
/// - a song found nowhere the last time takes what this import found;
/// - one song kept in two editions (the catalog did not answer the same one
///   twice) becomes one, at the place of the first;
/// - the songs new in the source join at the end, but for those the
///   listener removed.
struct ImportedSongs {
    private(set) var tracks: [Track]

    init(updating old: Playlist, from source: [Track], foundSince: [String: Track]) {
        let bySourceId = Dictionary(source.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let oldIds = Set(old.tracks.map(\.id))
        func titleKey(_ t: Track) -> String { TextNormalizer.songKey(title: t.title, artist: nil) }
        var byTitle: [String: [Track]] = [:]
        for t in bySourceId.values { byTitle[titleKey(t), default: []].append(t) }

        var kept: [Track] = []
        /// Ids that took another's place: listed once from then on.
        var moved = Set<String>()
        /// Source songs the playlist has already, in another edition.
        var known = Set<String>()
        for t in old.tracks {
            if let same = bySourceId[t.id] {
                kept.append(Self.isBetter(same, than: t) ? same : t)
            } else if t.id.contains(":"), let found = foundSince[t.id] {
                moved.insert(found.id)
                kept.append(found)
            } else if let twin = byTitle[titleKey(t)]?.filter({ Self.isOneSong($0, t) })
                .min(by: { (abs($0.duration - t.duration), $0.id) < (abs($1.duration - t.duration), $1.id) }) {
                if oldIds.contains(twin.id) || (t.id.contains(":") && !twin.id.contains(":")) {
                    moved.insert(twin.id)
                    kept.append(twin)
                } else {
                    known.insert(twin.id)
                    kept.append(t)
                }
            } else {
                kept.append(t)
            }
        }
        var placed = Set<String>()
        kept = kept.filter { !moved.contains($0.id) || placed.insert($0.id).inserted }

        // Removed in Echo: not put back, under the id it had then either.
        let had = Set(old.importedTrackIds ?? [])
        var skip = Set(kept.map(\.id)).union(oldIds).union(had).union(known)
        for (id, found) in foundSince where had.contains(id) && !oldIds.contains(id) { skip.insert(found.id) }
        tracks = kept + source.filter { skip.insert($0.id).inserted }
    }

    /// Two editions of one song; a version in another language or a reprise,
    /// as long as the original, is another song.
    static func isOneSong(_ a: Track, _ b: Track) -> Bool {
        guard Track.isSameSong(a, b) else { return false }
        let versions: Set<Substring> = ["french", "english", "spanish", "german", "italian", "portuguese", "francaise", "espanol", "reprise"]
        func version(_ t: Track) -> Set<Substring> {
            Set(TextNormalizer.normalize(t.title).split(separator: " ")).intersection(versions)
        }
        return version(a) == version(b)
    }

    /// `new`, one song under the same id, says more than `old`: it was found
    /// since, or its title and length were read again. Never the other way
    /// round; the catalog's own songs are left as they are.
    static func isBetter(_ new: Track, than old: Track) -> Bool {
        new.id == old.id && new.id.contains(":") && new != old && (new.artworkURL != nil || old.artworkURL == nil)
    }
}
