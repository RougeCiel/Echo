import Foundation

/// What the listener told the app about their tastes (genres and artists
/// picked, artists to stop recommending) and what it learned on the way:
/// tracks skipped early, the catalog genre of the releases they play. Kept on
/// the device, next to the library.
public struct TasteSettings: Codable, Equatable, Sendable {
    /// A track left within its first seconds.
    public struct Skip: Codable, Equatable, Sendable {
        public var trackId: String
        public var artistId: String
        public var releaseId: String?
        public var at: Date

        public init(trackId: String, artistId: String, releaseId: String?, at: Date) {
            self.trackId = trackId
            self.artistId = artistId
            self.releaseId = releaseId
            self.at = at
        }
    }

    public static let skipLimit = 300

    /// Genres picked by hand (catalog ids), first picked first.
    public private(set) var genres: [String] = []
    /// Artists picked by hand.
    public private(set) var artists: [ArtistRef] = []
    /// Artists never to recommend again.
    public private(set) var hiddenArtists: [ArtistRef] = []
    /// Newest first.
    public private(set) var skips: [Skip] = []
    /// The catalog genre of a release; "" when the catalog gives none.
    public private(set) var releaseGenres: [String: String] = [:]
    /// The genre of an artist known without any of their releases (a follow,
    /// an artist picked from a genre's chart); "" when unknown.
    public private(set) var artistGenres: [String: String] = [:]
    /// The home page's invitation to pick tastes was answered or dismissed.
    public var setupDone = false

    public init() {}

    // MARK: Picks

    public func isPicked(genre id: String) -> Bool { genres.contains(id) }
    public func isPicked(artist id: String) -> Bool { artists.contains { $0.id == id } }
    public func isHidden(artist id: String) -> Bool { hiddenArtists.contains { $0.id == id } }

    public mutating func toggle(genre id: String) {
        if let i = genres.firstIndex(of: id) { genres.remove(at: i) } else { genres.append(id) }
    }

    /// Picks or unpicks; `genre`, when known (the chart it was picked from),
    /// places the artist without asking the catalog.
    public mutating func toggle(artist: ArtistRef, genre: String? = nil) {
        if let i = artists.firstIndex(where: { $0.id == artist.id }) {
            artists.remove(at: i)
            return
        }
        artists.append(artist)
        hiddenArtists.removeAll { $0.id == artist.id }
        if let genre, !genre.isEmpty, artistGenres[artist.id]?.isEmpty ?? true { artistGenres[artist.id] = genre }
    }

    public mutating func hide(_ artist: ArtistRef) {
        guard !isHidden(artist: artist.id) else { return }
        hiddenArtists.insert(artist, at: 0)
        artists.removeAll { $0.id == artist.id }
    }

    public mutating func unhide(_ id: String) { hiddenArtists.removeAll { $0.id == id } }

    // MARK: Learning

    public mutating func recordSkip(_ track: Track, at date: Date = Date()) {
        guard let artist = track.artists.first, !artist.id.isEmpty else { return }
        skips.insert(Skip(trackId: track.id, artistId: artist.id, releaseId: track.releaseId, at: date), at: 0)
        if skips.count > Self.skipLimit { skips.removeLast(skips.count - Self.skipLimit) }
    }

    public mutating func learn(release id: String, genre: String?) { releaseGenres[id] = genre ?? "" }
    public mutating func learn(artist id: String, genre: String?) { artistGenres[id] = genre ?? "" }

    /// The listener's choices of another device's settings (picks, hidden
    /// artists, the invitation answered); what this device learned stays.
    public mutating func adoptChoices(of other: TasteSettings) {
        genres = other.genres
        artists = other.artists
        hiddenArtists = other.hiddenArtists
        setupDone = other.setupDone
    }

    /// Forgets the picks, the hidden artists and the skips; what was learned
    /// about genres stays (it is the catalog's, not the listener's).
    public mutating func reset() {
        genres = []
        artists = []
        hiddenArtists = []
        skips = []
        setupDone = false
    }

    // MARK: Storage

    public static func load(from url: URL) -> TasteSettings {
        guard let data = try? Data(contentsOf: url) else { return TasteSettings() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode(TasteSettings.self, from: data)) ?? TasteSettings()
    }

    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    enum CodingKeys: String, CodingKey {
        case genres, artists, hiddenArtists, skips, releaseGenres, artistGenres, setupDone
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
        artists = try c.decodeIfPresent([ArtistRef].self, forKey: .artists) ?? []
        hiddenArtists = try c.decodeIfPresent([ArtistRef].self, forKey: .hiddenArtists) ?? []
        skips = try c.decodeIfPresent([Skip].self, forKey: .skips) ?? []
        releaseGenres = try c.decodeIfPresent([String: String].self, forKey: .releaseGenres) ?? [:]
        artistGenres = try c.decodeIfPresent([String: String].self, forKey: .artistGenres) ?? [:]
        setupDone = try c.decodeIfPresent(Bool.self, forKey: .setupDone) ?? false
    }
}

/// The listener's tastes, worked out from the library and the settings: the
/// artists and genres they are into, strongest first.
public struct TasteProfile: Equatable, Sendable {
    public struct Scored<Item: Equatable & Sendable>: Equatable, Sendable {
        public var item: Item
        public var score: Double
        /// Of all the positive scores of its kind, 0…1.
        public var share: Double
    }

    public var artists: [Scored<ArtistRef>]
    /// Catalog genre ids.
    public var genres: [Scored<String>]

    public static let empty = TasteProfile(artists: [], genres: [])

    public init(artists: [Scored<ArtistRef>], genres: [Scored<String>]) {
        self.artists = artists
        self.genres = genres
    }

    /// Nothing to go on yet: the home page stays the catalog's.
    public var isEmpty: Bool { artists.isEmpty && genres.isEmpty }

    public func topArtists(_ limit: Int) -> [ArtistRef] { artists.prefix(limit).map(\.item) }
    public func topGenres(_ limit: Int) -> [String] { genres.prefix(limit).map(\.item) }
    public func share(ofGenre id: String) -> Double { genres.first { $0.item == id }?.share ?? 0 }
}

/// The genre of a track or an artist as far as the listener's own signs
/// tell: the release's known genre ("" means none, keep looking), else the
/// genre most of the artist's releases carry (weighted like the profile),
/// else the genre known for the artist directly. The profile uses it too.
public struct GenreIndex: Sendable {
    private let releaseGenres: [String: String]
    private let artistGenres: [String: String]
    /// The dominant genre of each artist's releases.
    private let dominant: [String: String]

    public init(_ library: UserLibrary, _ settings: TasteSettings, now: Date = Date()) {
        self.init(signs: TasteEngine.signs(library, settings, now: now), settings)
    }

    init(signs: [TasteEngine.Sign], _ settings: TasteSettings) {
        releaseGenres = settings.releaseGenres
        artistGenres = settings.artistGenres
        var weights: [String: [String: Double]] = [:]
        for s in signs where s.weight > 0 {
            if let r = s.releaseId, let g = settings.releaseGenres[r], !g.isEmpty {
                weights[s.artist.id, default: [:]][g, default: 0] += s.weight
            }
        }
        dominant = weights.compactMapValues { genres in
            genres.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key
        }
    }

    public func genre(of track: Track) -> String? {
        genre(release: track.releaseId, artist: track.artists.first?.id ?? "")
    }

    public func genre(ofArtist id: String) -> String? {
        if let g = dominant[id] { return g }
        if let g = artistGenres[id], !g.isEmpty { return g }
        return nil
    }

    func genre(release: String?, artist: String) -> String? {
        if let r = release, let g = releaseGenres[r], !g.isEmpty { return g }
        return artist.isEmpty ? nil : genre(ofArtist: artist)
    }
}

/// Builds the profile and the personal shelves. Pure logic: the app feeds it
/// the library, the settings and the date.
public enum TasteEngine {
    /// How much each sign counts, and how fast it fades (half-life).
    public enum Weight {
        public static let play = 1.0
        public static let like = 3.0
        public static let savedRelease = 2.5
        public static let follow = 4.0
        public static let inPlaylist = 0.8
        /// A saved catalog playlist or a saved mix weighs like this many
        /// tracks at most: 200 tracks picked by someone else, or by the
        /// mixes themselves, would otherwise drown what was really heard.
        public static let sourcedPlaylistTracks = 20.0
        public static let pickedArtist = 5.0
        public static let skip = -1.5
        /// An explicit genre pick weighs at least this…
        public static let pickedGenre = 6.0
        /// …or this share of everything else, so it still shows once the
        /// history has grown.
        public static let pickedGenreShare = 0.12

        static let day: TimeInterval = 24 * 3600
        public static let playHalfLife = 21 * day
        public static let likeHalfLife = 180 * day
        public static let playlistHalfLife = 120 * day
        public static let skipHalfLife = 30 * day
        public static let followHalfLife = 365 * day
    }

    static func decay(_ date: Date, now: Date, halfLife: TimeInterval) -> Double {
        pow(0.5, max(0, now.timeIntervalSince(date)) / halfLife)
    }

    /// One sign: an artist, the release it came with (for its genre), a weight.
    struct Sign {
        let artist: ArtistRef
        let releaseId: String?
        let weight: Double
    }

    static func signs(_ library: UserLibrary, _ settings: TasteSettings, now: Date) -> [Sign] {
        typealias W = Weight
        var out: [Sign] = []
        func add(_ artists: [ArtistRef], _ releaseId: String?, _ weight: Double) {
            // The main artist counts fully, guests a little.
            for (i, a) in artists.prefix(3).enumerated() where !a.id.isEmpty {
                out.append(Sign(artist: a, releaseId: releaseId, weight: i == 0 ? weight : weight * 0.3))
            }
        }
        for h in library.history {
            add(h.track.artists, h.track.releaseId, W.play * decay(h.playedAt, now: now, halfLife: W.playHalfLife))
        }
        for t in library.likedTracks {
            add(t.item.artists, t.item.releaseId, W.like * decay(t.addedAt, now: now, halfLife: W.likeHalfLife))
        }
        for r in library.savedReleases {
            add(r.item.artists, r.item.id, W.savedRelease * decay(r.addedAt, now: now, halfLife: W.likeHalfLife))
        }
        for f in library.followedArtists {
            add([ArtistRef(id: f.item.id, name: f.item.name)], nil,
                W.follow * decay(f.addedAt, now: now, halfLife: W.followHalfLife))
        }
        for p in library.playlists {
            let fade = decay(p.updatedAt, now: now, halfLife: W.playlistHalfLife)
            let scale = p.source == nil ? 1 : min(1, W.sourcedPlaylistTracks / Double(max(1, p.tracks.count)))
            for t in p.tracks { add(t.artists, t.releaseId, W.inPlaylist * fade * scale) }
        }
        for a in settings.artists { add([a], nil, W.pickedArtist) }
        for s in settings.skips {
            out.append(Sign(artist: ArtistRef(id: s.artistId, name: ""), releaseId: s.releaseId,
                            weight: W.skip * decay(s.at, now: now, halfLife: W.skipHalfLife)))
        }
        return out
    }

    public static func profile(_ library: UserLibrary, _ settings: TasteSettings, now: Date = Date()) -> TasteProfile {
        let signs = signs(library, settings, now: now)
        var artistScore: [String: Double] = [:]
        var names: [String: String] = [:]
        for s in signs {
            artistScore[s.artist.id, default: 0] += s.weight
            if !s.artist.name.isEmpty { names[s.artist.id] = s.artist.name }
        }
        let index = GenreIndex(signs: signs, settings)

        var genreScore: [String: Double] = [:]
        for s in signs {
            if let g = index.genre(release: s.releaseId, artist: s.artist.id) { genreScore[g, default: 0] += s.weight }
        }
        let mass = genreScore.values.filter { $0 > 0 }.reduce(0, +)
        for id in settings.genres {
            genreScore[id, default: 0] += max(Weight.pickedGenre, mass * Weight.pickedGenreShare)
        }

        let hidden = Set(settings.hiddenArtists.map(\.id))
        let artists = ranked(artistScore.filter { !hidden.contains($0.key) && names[$0.key] != nil })
            .map { TasteProfile.Scored(item: ArtistRef(id: $0.key, name: names[$0.key] ?? ""), score: $0.score, share: $0.share) }
        let genres = ranked(genreScore).map { TasteProfile.Scored(item: $0.key, score: $0.score, share: $0.share) }
        return TasteProfile(artists: artists, genres: genres)
    }

    /// Positive scores, highest first (ties by id), with their share.
    private static func ranked(_ scores: [String: Double]) -> [(key: String, score: Double, share: Double)] {
        let positive = scores.filter { $0.value > 0.01 }
        let total = positive.values.reduce(0, +)
        return positive
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { ($0.key, $0.value, total > 0 ? $0.value / total : 0) }
    }

    // MARK: Personal shelves

    /// Songs the listener cared about (liked, or played 3 times or more) and
    /// has not heard for `minAge`: the "À redécouvrir" shelf. Most cared
    /// about first, one per song.
    public static func rediscover(_ library: UserLibrary, now: Date = Date(),
                                  minAge: TimeInterval = 30 * 24 * 3600, limit: Int = 12) -> [Track] {
        var plays: [String: (count: Int, last: Date, track: Track)] = [:]
        for h in library.history {
            let key = songKey(h.track)
            if let p = plays[key] {
                plays[key] = (p.count + 1, max(p.last, h.playedAt), p.track)
            } else {
                plays[key] = (1, h.playedAt, h.track)
            }
        }
        var score: [String: (Double, Track)] = [:]
        for (key, p) in plays where p.count >= 3 && now.timeIntervalSince(p.last) >= minAge {
            score[key] = (Double(p.count), p.track)
        }
        for liked in library.likedTracks {
            let key = songKey(liked.item)
            let last = plays[key]?.last ?? liked.addedAt
            guard now.timeIntervalSince(last) >= minAge else { continue }
            score[key] = ((score[key]?.0 ?? Double(plays[key]?.count ?? 0)) + 3, liked.item)
        }
        return score.sorted { $0.value.0 != $1.value.0 ? $0.value.0 > $1.value.0 : $0.key < $1.key }
            .prefix(limit).map(\.value.1)
    }

    /// The releases played most within `window` (2 plays or more): "En boucle".
    public static func heavyRotation(_ library: UserLibrary, now: Date = Date(),
                                     window: TimeInterval = 30 * 24 * 3600, limit: Int = 10) -> [Release] {
        var count: [String: (n: Int, last: Date, track: Track)] = [:]
        for h in library.history where now.timeIntervalSince(h.playedAt) <= window {
            // Catalog releases only: direct sources (ids with ":") have no page.
            guard let r = h.track.releaseId, !r.isEmpty, !r.contains(":") else { continue }
            if let c = count[r] {
                count[r] = (c.n + 1, max(c.last, h.playedAt), c.track)
            } else {
                count[r] = (1, h.playedAt, h.track)
            }
        }
        return count.filter { $0.value.n >= 2 }
            .sorted { $0.value.n != $1.value.n ? $0.value.n > $1.value.n : $0.value.last > $1.value.last }
            .prefix(limit)
            .map { id, c in
                Release(id: id, title: c.track.releaseTitle ?? c.track.title, artists: Array(c.track.artists.prefix(1)),
                        artworkURL: c.track.artworkURL)
            }
    }

    /// The catalog's genres, the listener's first (strongest first), then the
    /// others in the catalog's order.
    public static func ordered(_ genres: [Genre], by profile: TasteProfile) -> [Genre] {
        let rank = Dictionary(uniqueKeysWithValues: profile.genres.enumerated().map { ($0.element.item, $0.offset) })
        return genres.enumerated().sorted { a, b in
            switch (rank[a.element.id], rank[b.element.id]) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    // MARK: Genres to learn

    /// Releases whose genre is unknown, the ones weighing most first.
    public static func releasesToClassify(_ library: UserLibrary, _ settings: TasteSettings,
                                          now: Date = Date(), limit: Int) -> [String] {
        var weight: [String: Double] = [:]
        for s in signs(library, settings, now: now) where s.weight > 0 {
            guard let r = s.releaseId, !r.isEmpty, !r.contains(":"), settings.releaseGenres[r] == nil else { continue }
            weight[r, default: 0] += s.weight
        }
        return weight.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit).map(\.key)
    }

    /// Top artists whose genre is known neither from their releases nor
    /// directly (an artist followed or picked, never played).
    public static func artistsToClassify(_ library: UserLibrary, _ settings: TasteSettings,
                                         now: Date = Date(), limit: Int) -> [String] {
        let signs = signs(library, settings, now: now)
        var placed = Set(settings.artistGenres.keys)
        for s in signs {
            if let r = s.releaseId, let g = settings.releaseGenres[r], !g.isEmpty { placed.insert(s.artist.id) }
        }
        var weight: [String: Double] = [:]
        for s in signs where s.weight > 0 && !placed.contains(s.artist.id) && !s.artist.id.contains(":") {
            // Only artists no sign places: a release still to classify will.
            if let r = s.releaseId, settings.releaseGenres[r] == nil { continue }
            weight[s.artist.id, default: 0] += s.weight
        }
        return weight.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit).map(\.key)
    }

    private static func songKey(_ t: Track) -> String { TextNormalizer.songKey(title: t.title, artist: t.primaryArtist) }
}
