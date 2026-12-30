import Foundation

/// The artists the listener plays from sources that only give a name
/// (SoundCloud's uploader, a YouTube set's channel and title), found in the
/// catalog, so that they weigh in the profile like the others: their new
/// releases, their radios, the artists similar to them.
public enum NamedArtists {
    /// What the catalog answered about a name.
    public struct Entry: Codable, Equatable, Sendable {
        /// nil: no artist of the listener's world has that name.
        public var artist: ArtistRef?
        /// The artists similar to them.
        public var related: [ArtistRef]
        public var at: Date

        public init(artist: ArtistRef?, related: [ArtistRef] = [], at: Date) {
            self.artist = artist
            self.related = related
            self.at = at
        }
    }

    /// A name not found is asked again after this.
    static let retryAfter: TimeInterval = 7 * 24 * 3600

    public static func key(_ name: String) -> String { TextNormalizer.normalize(name) }

    // MARK: Names

    private static let separators = #"\s*,\s*|\s+(?:&|\+|x|and|b2b|vs\.?|feat\.?|ft\.?)\s+"#
    private static let titleParts = #"\s*[|–—@:]\s*|\s+-\s+|\s+(?:live\s+)?(?:at|from)\s+"#
    /// A set's title also names the place, the party and the date.
    private static let notAName = #"\b(?:19|20)\d\d\b|\b(?:set|liveset|live|full|festival|podcast|mix|stage|open air|weekend|part|vol|episode)\b"#

    /// The artists a track without catalog ids may be by, « Restricted, Nik
    /// Sitz » giving two. For a set: those of its channel's name and of the
    /// first parts of its title (« A.N.I. | FERRA FESTIVAL | 2026 »); a wrong
    /// one is no artist similar to theirs, and is left out by `find`.
    static func names(of track: Track) -> [String] {
        var lines = track.artists.filter { $0.id.isEmpty }.map(\.name)
        guard !lines.isEmpty else { return [] }
        if track.isDJSet {
            lines += split(track.title, titleParts).prefix(3).filter {
                $0.range(of: notAName, options: [.regularExpression, .caseInsensitive]) == nil
            }
        }
        var seen = Set<String>()
        // « NIKOLINA (DE) »: the catalog has no country.
        return lines.flatMap { split($0, separators) }
            .map { $0.replacingOccurrences(of: #"\s*\([^)]*\)\s*$"#, with: "", options: .regularExpression) }
            .filter { $0.count <= 40 && $0.uppercased() != "ID" && !key($0).isEmpty && seen.insert(key($0)).inserted }
    }

    private static func split(_ text: String, _ pattern: String) -> [String] {
        text.replacingOccurrences(of: pattern, with: "\u{1}", options: [.regularExpression, .caseInsensitive])
            .components(separatedBy: "\u{1}").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// How much each name (by `key`) was played and liked, as the profile
    /// weighs it.
    static func scores(_ library: UserLibrary, now: Date) -> [String: (name: String, score: Double)] {
        typealias W = TasteEngine.Weight
        var out: [String: (name: String, score: Double)] = [:]
        func add(_ track: Track, _ weight: Double) {
            for name in names(of: track) { out[key(name), default: (name, 0)].score += weight }
        }
        for h in library.history {
            add(h.track, W.play * TasteEngine.decay(h.playedAt, now: now, halfLife: W.playHalfLife)
                + W.playNow * TasteEngine.decay(h.playedAt, now: now, halfLife: W.playNowHalfLife))
        }
        let undated = TasteEngine.undatedLikes(library)
        for t in library.likedTracks where !undated.contains(t.addedAt) {
            add(t.item, W.like * TasteEngine.decay(t.addedAt, now: now, halfLife: W.likeHalfLife))
        }
        return out
    }

    /// The names worth asking the catalog about, the most played first.
    public static func toFind(_ library: UserLibrary, known: [String: Entry], limit: Int = 12, now: Date = Date()) -> [String] {
        Array(scores(library, now: now)
            .filter { k, v in
                guard v.score >= 0.5 else { return false }
                guard let entry = known[k] else { return true }
                return entry.artist == nil && now.timeIntervalSince(entry.at) > retryAfter
            }
            .sorted { $0.value.score != $1.value.score ? $0.value.score > $1.value.score : $0.key < $1.key }
            .prefix(limit).map(\.value.name))
    }

    // MARK: Catalog

    /// The artists of the listener's world: those they play, and those of
    /// the sub-styles Echo knows.
    public static func circle(_ profile: TasteProfile) -> Set<String> {
        Set(profile.topArtists(60).map(\.id)).union(SubStyle.all.flatMap { $0.artists.map(\.id) })
    }

    /// The catalog's artist of that name. A name is not enough: the catalog
    /// has several « A.N.I. », and a « Boiler Room » that is a band. It is the
    /// one with the most similar artists in the listener's `circle`, one at
    /// least. Throws when the catalog does not answer.
    public static func find(_ name: String, circle: Set<String>, catalog: any MusicCatalog, now: Date = Date()) async throws -> Entry {
        var best: (entry: Entry, common: Int)?
        for candidate in try await catalog.artists(named: name).prefix(3) {
            let related = try await catalog.relatedArtists(of: candidate.id)
            let common = related.count { circle.contains($0.id) } + (circle.contains(candidate.id) ? 1 : 0)
            guard common > best?.common ?? 0 else { continue }
            best = (Entry(artist: ArtistRef(id: candidate.id, name: candidate.name),
                          related: related.map { ArtistRef(id: $0.id, name: $0.name) }, at: now), common)
        }
        return best?.entry ?? Entry(artist: nil, at: now)
    }
}

public extension TasteProfile {
    /// The profile with the artists known by name found in the catalog.
    func adding(_ found: [String: NamedArtists.Entry], from library: UserLibrary, settings: TasteSettings,
                now: Date = Date()) -> TasteProfile {
        var scores: [String: Double] = [:]
        var names: [String: String] = [:]
        for a in artists { (scores[a.item.id], names[a.item.id]) = (a.score, a.item.name) }
        var changed = false
        for (key, value) in NamedArtists.scores(library, now: now) {
            guard let artist = found[key]?.artist, !settings.isHidden(artist: artist.id) else { continue }
            scores[artist.id, default: 0] += value.score
            names[artist.id] = names[artist.id] ?? artist.name
            changed = true
        }
        guard changed else { return self }
        var copy = self
        copy.artists = TasteEngine.ranked(scores).map {
            Scored(item: ArtistRef(id: $0.key, name: names[$0.key] ?? ""), score: $0.score, share: $0.share)
        }
        // Counted by id from now on, not twice.
        copy.namedScores = namedScores.filter { name, _ in
            !NamedArtists.names(of: Track(id: "", title: "", artists: [ArtistRef(id: "", name: name)]))
                .allSatisfy { found[NamedArtists.key($0)]?.artist != nil }
        }
        return copy.restyled(StyleIndex())
    }
}
