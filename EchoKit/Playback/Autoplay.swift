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

    /// What a radio plays: tracks to discover, not the same few artists. One
    /// track per artist, two by artists new to the listener (not in `known`)
    /// for one by those they know, none by an artist among the last
    /// `recentArtists` of the queue; those come last, only to fill a batch
    /// nothing else fills. `seed` (the radio's own artist) opens it.
    /// Nothing by an artist of `hidden` (« Ne plus recommander »), but `seed`.
    public static func discover(_ candidates: [Track], excluding queue: [Track], seed: String? = nil,
                                known: Set<String>, hidden: Set<String> = [], limit: Int = batchSize) -> [Track] {
        var ids = Set(queue.map(\.id)), keys = Set(queue.map(key))
        let recent = Set(queue.suffix(recentArtists).compactMap { $0.artists.first?.id })
        var met = Set<String>()
        var fresh: [Track] = [], familiar: [Track] = [], spare: [Track] = []
        for track in candidates {
            guard ids.insert(track.id).inserted, keys.insert(key(track)).inserted else { continue }
            let artist = track.artists.first?.id ?? ""
            if artist != seed, hidden.contains(artist) { continue }
            if recent.contains(artist) || !met.insert(artist).inserted {
                spare.append(track)
            } else if artist == seed {
                familiar.insert(track, at: 0)
            } else if known.contains(artist) {
                familiar.append(track)
            } else {
                fresh.append(track)
            }
        }
        var out: [Track] = []
        var i = 0, j = 0
        while out.count < limit, i < familiar.count || j < fresh.count {
            if out.count % 3 == 0 ? i < familiar.count : j >= fresh.count {
                out.append(familiar[i])
                i += 1
            } else {
                out.append(fresh[j])
                j += 1
            }
        }
        // Too short to go on: better an artist again than silence.
        if out.count < minimumBatch { out += pick(spare, excluding: queue + out, limit: minimumBatch - out.count) }
        return out
    }

    /// Artists heard this recently do not come back.
    static let recentArtists = 12
    /// A batch shorter than this takes artists again.
    static let minimumBatch = 5

    /// The tracks to draw a radio from: the radios of `seeds`, and of three
    /// artists similar to the first one, those the listener does not know
    /// first when `widening`.
    public static func pool(seeds: [String], widening: Bool, known: Set<String>, hidden: Set<String> = [],
                            catalog: any MusicCatalog) async -> [Track] {
        var ids = seeds
        if widening, let first = seeds.first {
            let related = ((try? await catalog.relatedArtists(of: first)) ?? []).map(\.id).filter { !seeds.contains($0) && !hidden.contains($0) }
            ids += (related.filter { !known.contains($0) } + related.filter { known.contains($0) }).prefix(3)
        }
        let radios = await withTaskGroup(of: (Int, [Track]).self) { group in
            for (n, id) in ids.enumerated() {
                group.addTask { (n, (try? await catalog.radio(artistId: id)) ?? []) }
            }
            var out: [(Int, [Track])] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return merge(radios)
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
        TextNormalizer.listeningKey(title: track.title, artist: track.artists.first?.name)
    }
}
