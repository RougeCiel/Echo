import Foundation

/// Picks what plays once the queue runs out (and what a radio starts with):
/// tracks of the artists just heard and of similar ones, never one already in
/// the queue, a few per artist at most so the radio drifts.
public enum Autoplay {
    /// Extend the queue when the track at `index` is this close to its end.
    public static let lookahead = 2
    /// Tracks appended at a time.
    public static let batchSize = 15
    /// Tracks of one artist in a batch.
    public static let perArtist = 3

    /// The queue needs more tracks: nothing much left after `index`, and the
    /// repeat mode does not loop it.
    public static func shouldExtend(index: Int, count: Int, repeat mode: RepeatMode) -> Bool {
        mode == .off && count > 0 && index >= count - lookahead
    }

    /// Distinct artist ids of the last `limit` tracks up to `index`, the latest first.
    public static func seeds(from queue: [Track], upTo index: Int, limit: Int = 3) -> [String] {
        guard queue.indices.contains(index) else { return [] }
        var seen = Set<String>()
        var out: [String] = []
        for track in queue[...index].reversed() {
            guard let id = track.artists.first?.id, !id.isEmpty, seen.insert(id).inserted else { continue }
            out.append(id)
            if out.count == limit { break }
        }
        return out
    }

    /// `candidates` without the tracks of `queue` (same id, or same artist and
    /// title: a single and its album version), at most `perArtist` per artist,
    /// interleaved so one artist does not play several times in a row.
    public static func pick(_ candidates: [Track], excluding queue: [Track], limit: Int = batchSize) -> [Track] {
        var ids = Set(queue.map(\.id))
        var keys = Set(queue.map(key))
        var byArtist: [String: [Track]] = [:]
        var order: [String] = []
        for track in candidates {
            let k = key(track)
            guard ids.insert(track.id).inserted, keys.insert(k).inserted else { continue }
            let artist = track.artists.first?.id ?? ""
            if byArtist[artist] == nil { order.append(artist) }
            if byArtist[artist, default: []].count < perArtist { byArtist[artist, default: []].append(track) }
        }
        var out: [Track] = []
        var round = 0
        while out.count < limit {
            var added = false
            for artist in order {
                guard let tracks = byArtist[artist], round < tracks.count else { continue }
                out.append(tracks[round])
                added = true
                if out.count == limit { break }
            }
            if !added { break }
            round += 1
        }
        return out
    }

    /// Several radios merged in turn: the first seed leads, the others add variety.
    public static func merge(_ radios: [[Track]]) -> [Track] {
        var out: [Track] = []
        let longest = radios.map(\.count).max() ?? 0
        for i in 0..<longest {
            for radio in radios where i < radio.count { out.append(radio[i]) }
        }
        return out
    }

    static func key(_ track: Track) -> String {
        let title = TextNormalizer.normalize(TextNormalizer.strippingEditionNoise(track.title))
            .replacingOccurrences(of: #"\b(radio edit|original mix|remaster(ed)?( \d{4})?)\b"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return "\(TextNormalizer.normalize(track.artists.first?.name ?? ""))|\(title)"
    }
}
