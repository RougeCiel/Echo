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
    /// Sub-style ids (`SubStyle`): what the catalog files as « Electro »,
    /// told apart by the artists who play it.
    public var styles: [Scored<String>] = []
    /// The part of the artists' scores the styles account for, 0…1: below
    /// a quarter, they say too little to make mixes from.
    public var styleCoverage = 0.0
    /// Scores of artists known by name only (SoundCloud, YouTube): they have
    /// no catalog page, but their name may tell their style.
    var namedScores: [String: Double] = [:]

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
    public func share(ofStyle id: String) -> Double { styles.first { $0.item == id }?.share ?? 0 }

    /// The styles worked out again with `index` (one that also knows the
    /// artists similar ones play).
    public func restyled(_ index: StyleIndex) -> TasteProfile {
        var copy = self
        var score: [String: Double] = [:]
        var covered = 0.0, total = 0.0
        func count(_ artist: ArtistRef, _ weight: Double) {
            guard weight > 0 else { return }
            total += weight
            guard let found = index.styles(of: artist) else { return }
            covered += weight * found.trust
            for (style, part) in found.parts { score[style, default: 0] += weight * part * found.trust }
        }
        for a in artists { count(a.item, a.score) }
        for (name, weight) in namedScores.sorted(by: { $0.key < $1.key }) { count(ArtistRef(id: "", name: name), weight) }
        copy.styles = TasteEngine.ranked(score).map { Scored(item: $0.key, score: $0.score, share: $0.share) }
        copy.styleCoverage = total > 0 ? covered / total : 0
        return copy
    }

    /// How intense their styles are on average (by share); nil without styles.
    public var styleEnergy: Double? {
        let known = styles.compactMap { s in SubStyle.of(s.item).map { ($0.energy, s.share) } }
        let weight = known.reduce(0) { $0 + $1.1 }
        return weight > 0 ? known.reduce(0) { $0 + $1.0 * $1.1 } / weight : nil
    }
}

/// How far to trust what an import brought. The likes, follows, saved
/// albums and playlists of another service say what the listener loved
/// there, often years ago; what they play in Echo says what they love now.
/// As they play here, imported signs fade to a quarter of their weight,
/// except for the artists they play here too (fully again at 3 plays).
public struct ImportTrust: Sendable {
    /// An imported sign of an artist never played here counts this much at
    /// least…
    public static let floor = 0.25
    /// …once this many plays were made in Echo (fully before any).
    public static let settledPlays = 100.0
    /// Plays of an artist that make their imported signs count fully.
    public static let trustedPlays = 3.0

    /// The first play in Echo, an hour early; nil before any.
    let since: Date?
    /// What an imported sign of an artist never played here counts.
    let base: Double
    /// Plays in Echo by artist key (`key(of:)`).
    private let plays: [String: Int]
    /// Instants an import gave to many items at once, for want of their own.
    private let importInstants: Set<Date>

    /// Nothing to weigh down: what an import brought counts in full.
    public static let none = ImportTrust(since: nil, base: 1, plays: [:], importInstants: [])

    private init(since: Date?, base: Double, plays: [String: Int], importInstants: Set<Date>) {
        self.since = since
        self.base = base
        self.plays = plays
        self.importInstants = importInstants
    }

    /// From the history and, when given, the stats (which keep the plays
    /// the history, 500 entries long, has forgotten).
    public init(_ library: UserLibrary, stats: ListeningStats?) {
        var plays: [String: Int] = [:]
        var total = 0
        func count(_ t: Track, _ n: Int) {
            total += n
            for a in t.artists.prefix(3) { plays[Self.key(of: a), default: 0] += n }
        }
        if let stats, !stats.months.isEmpty {
            for (_, month) in stats.months {
                for (id, n) in month.plays where n > 0 { if let t = stats.tracks[id] { count(t, n) } }
            }
        } else {
            for h in library.history { count(h.track, 1) }
        }
        let first = [stats?.since, library.history.last?.playedAt].compactMap { $0 }.min()
        var shared: [Date: Int] = [:]
        for d in library.likedTracks.map(\.addedAt) + library.followedArtists.map(\.addedAt) + library.savedReleases.map(\.addedAt) {
            shared[d, default: 0] += 1
        }
        self.init(since: first?.addingTimeInterval(-3600),
                  base: total == 0 ? 1 : max(Self.floor, 1 - Double(total) / Self.settledPlays),
                  plays: plays, importInstants: Set(shared.filter { $0.value > 5 }.keys))
    }

    static func key(of a: ArtistRef) -> String {
        a.id.isEmpty ? "name:" + TextNormalizer.normalize(a.name) : a.id
    }

    /// Plays in Echo of an artist.
    func plays(of a: ArtistRef) -> Int { plays[Self.key(of: a)] ?? 0 }

    /// A like, follow or save of that date came from an import: before the
    /// first play in Echo, or at an instant many items share.
    func isImported(_ date: Date) -> Bool {
        guard let since else { return false }
        return date < since || importInstants.contains(date)
    }

    /// A playlist's song: its date (nil: unknown) tells, else whether an
    /// import wrote the playlist.
    func isImported(added date: Date?, playlistImported: Bool) -> Bool {
        guard since != nil else { return false }
        if let date { return isImported(date) }
        return playlistImported
    }

    /// What an imported sign of this artist counts, 0…1.
    public func scale(_ artist: ArtistRef) -> Double {
        guard base < 1 else { return 1 }
        return min(1, base + (1 - base) * min(1, Double(plays(of: artist)) / Self.trustedPlays))
    }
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
        /// On top, for what plays these very hours: today's listening leads.
        public static let playNow = 1.5
        /// What a play of a song given up on counts, of a play.
        public static let dropped = -0.3
        public static let like = 3.0
        public static let savedRelease = 2.5
        public static let follow = 4.0
        public static let inPlaylist = 0.8
        /// A song added to the library it was imported from, on its own date.
        public static let added = 2.0
        /// A song of a playlist that sums up a year (« Replay 2026 »).
        public static let yearPlaylist = 1.5
        /// A saved catalog playlist or a saved mix weighs like this many
        /// tracks at most: 200 tracks picked by someone else, or by the
        /// mixes themselves, would otherwise drown what was really heard.
        public static let sourcedPlaylistTracks = 20.0
        public static let pickedArtist = 5.0
        /// Twice that at first: a skip answers the play just before it.
        public static let skip = -1.5
        /// An explicit genre pick weighs at least this…
        public static let pickedGenre = 6.0
        /// …or this share of everything else, so it still shows once the
        /// history has grown.
        public static let pickedGenreShare = 0.12

        static let day: TimeInterval = 24 * 3600
        public static let playHalfLife = 21 * day
        public static let playNowHalfLife = 1 * day
        public static let addedHalfLife = 45 * day
        public static let yearHalfLife = 180 * day
        public static let likeHalfLife = 180 * day
        public static let playlistHalfLife = 120 * day
        public static let skipHalfLife = 30 * day
        public static let followHalfLife = 365 * day
    }

    static func decay(_ date: Date, now: Date, halfLife: TimeInterval) -> Double {
        pow(0.5, max(0, now.timeIntervalSince(date)) / halfLife)
    }

    /// The last day of a year; `decay` takes a day still to come as today.
    static func end(ofYear year: Int) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .gmt
        return c.date(from: DateComponents(year: year, month: 12, day: 31)) ?? .distantPast
    }

    /// The year whose songs a playlist holds. One made in Echo since that
    /// year (« Années 2000 ») is a playlist like another: it is loved now.
    static func summedYear(_ p: Playlist, imported: Set<UUID>, now: Date) -> Int? {
        guard p.isHandMade, let year = p.year(now: now) else { return nil }
        return imported.contains(p.id) || p.createdAt <= end(ofYear: year + 1) ? year : nil
    }

    /// When the library last showed a liking for each track (id): liked,
    /// added, in a year's playlist, put in a playlist made in Echo.
    static func lastLoved(_ library: UserLibrary, now: Date) -> [String: Date] {
        var out: [String: Date] = [:]
        func note(_ id: String, _ date: Date) { out[id] = max(out[id] ?? .distantPast, min(date, now)) }
        let undated = undatedLikes(library)
        for t in library.likedTracks where !undated.contains(t.addedAt) { note(t.item.id, t.addedAt) }
        let imported = library.importedPlaylists
        for p in library.playlists where p.isHandMade {
            if let year = summedYear(p, imported: imported, now: now) {
                let date = end(ofYear: year)
                for t in p.tracks { note(t.id, max(date, p.addedDates?[t.id] ?? .distantPast)) }
            } else {
                for t in p.tracks {
                    if let date = p.addedDates?[t.id] { note(t.id, date) } else if !imported.contains(p.id) {
                        // Added before Echo kept dates: some time since it was made.
                        note(t.id, p.addedDates == nil ? p.updatedAt : p.createdAt)
                    }
                }
            }
        }
        return out
    }

    /// The instants of imports that gave no date to the likes (Spotify's
    /// file): they all got the import's own, which says nothing of them.
    static func undatedLikes(_ library: UserLibrary) -> Set<Date> {
        var count: [Date: Int] = [:]
        for t in library.likedTracks { count[t.addedAt, default: 0] += 1 }
        return Set(count.filter { $0.value > 20 }.keys)
    }

    /// What the tastes lean on right now, to tell the listener.
    public struct Basis: Equatable, Sendable {
        /// Plays of the last 24 hours.
        public var playsToday = 0
        /// Songs liked or added within the last 30 days.
        public var addedLately = 0
        /// The latest playlist of a year, this year's or last year's.
        public var yearPlaylist: String?
    }

    public static func basis(_ library: UserLibrary, now: Date = Date()) -> Basis {
        var out = Basis()
        out.playsToday = library.history.prefix { now.timeIntervalSince($0.playedAt) <= Weight.day }.count
        let since = now.addingTimeInterval(-30 * Weight.day)
        let undated = undatedLikes(library)
        var added = Set(library.likedTracks.filter { $0.addedAt >= since && !undated.contains($0.addedAt) }.map(\.item.id))
        for p in library.playlists {
            // Of the songs it still holds.
            guard let dates = p.addedDates else { continue }
            for t in p.tracks { if let date = dates[t.id], date >= since { added.insert(t.id) } }
        }
        out.addedLately = added.count
        let current = Calendar(identifier: .gregorian).component(.year, from: now)
        out.yearPlaylist = library.playlists.filter(\.isHandMade)
            .compactMap { p in p.year(now: now).map { (p.name, $0) } }
            .filter { $0.1 >= current - 1 }.max { $0.1 < $1.1 }?.0
        return out
    }

    /// One sign: an artist, the release it came with (for its genre), a weight.
    struct Sign {
        let artist: ArtistRef
        let releaseId: String?
        let weight: Double
    }

    static func signs(_ library: UserLibrary, _ settings: TasteSettings, trust: ImportTrust = .none, stats: ListeningStats? = nil,
                      now: Date) -> [Sign] {
        typealias W = Weight
        var out: [Sign] = []
        func add(_ artists: [ArtistRef], _ releaseId: String?, _ weight: Double, imported: Bool = false) {
            // The main artist counts fully, guests a little.
            for (i, a) in artists.prefix(3).enumerated() where !a.id.isEmpty {
                let w = (i == 0 ? weight : weight * 0.3) * (imported ? trust.scale(a) : 1)
                out.append(Sign(artist: a, releaseId: releaseId, weight: w))
            }
        }
        // A DJ set is credited to its channel (« Boiler Room »), not to an artist the listener likes.
        for h in library.history where !h.track.isDJSet {
            // Given up on halfway: a small sign against, not one for.
            // Not the one playing now, heard in part so far.
            let dropped = now.timeIntervalSince(h.playedAt) > h.track.duration + 60
                && (stats?.heardShare(of: [h.track.id]).map { $0 < ListeningStats.droppedShare } ?? false)
            add(h.track.artists, h.track.releaseId, (dropped ? W.dropped : 1)
                * (W.play * decay(h.playedAt, now: now, halfLife: W.playHalfLife)
                    + W.playNow * decay(h.playedAt, now: now, halfLife: W.playNowHalfLife)))
        }
        // Likes a file gave no date to say what they like, not that they like
        // it now: all together they count like an imported playlist.
        let sameInstant = undatedLikes(library)
        let undatedCount = library.likedTracks.count { sameInstant.contains($0.addedAt) }
        let undatedScale = min(1, W.sourcedPlaylistTracks / Double(max(1, undatedCount)))
        var likedOn: [String: Date] = [:]
        for t in library.likedTracks {
            let undated = sameInstant.contains(t.addedAt)
            if !undated { likedOn[t.item.id] = t.addedAt }
            add(t.item.artists, t.item.releaseId, W.like * (undated ? undatedScale : 1)
                * decay(t.addedAt, now: now, halfLife: W.likeHalfLife), imported: trust.isImported(t.addedAt))
        }
        for r in library.savedReleases {
            add(r.item.artists, r.item.id, W.savedRelease * decay(r.addedAt, now: now, halfLife: W.likeHalfLife),
                imported: trust.isImported(r.addedAt))
        }
        for f in library.followedArtists {
            add([ArtistRef(id: f.item.id, name: f.item.name)], nil,
                W.follow * decay(f.addedAt, now: now, halfLife: W.followHalfLife), imported: trust.isImported(f.addedAt))
        }
        let imported = library.importedPlaylists
        // The last time each song was added somewhere; one liked since then
        // already counts on that date.
        var addedOn: [String: Date] = [:]
        for p in library.playlists where summedYear(p, imported: imported, now: now) == nil {
            guard let dates = p.addedDates else { continue }
            for t in p.tracks { if let date = dates[t.id] { addedOn[t.id] = max(addedOn[t.id] ?? .distantPast, date) } }
        }
        func added(_ date: Date) -> Double { W.added * decay(date, now: now, halfLife: W.addedHalfLife) }
        var dated = Set<String>()
        for p in library.playlists {
            let wasImported = imported.contains(p.id)
            if let year = summedYear(p, imported: imported, now: now) {
                // « Replay 2026 » is what they love now, « Replay 2015 » what
                // they loved then, whenever both were imported.
                let weight = W.yearPlaylist * decay(end(ofYear: year), now: now, halfLife: W.yearHalfLife)
                // One added to it since counts on that day.
                for t in p.tracks {
                    let date = p.addedDates?[t.id]
                    add(t.artists, t.releaseId, max(weight, date.map(added) ?? 0),
                        imported: wasImported && trust.isImported(added: date, playlistImported: true))
                }
                continue
            }
            // An imported playlist's own date is the import's: its songs
            // count on theirs, once each, and those without a date little.
            let undated = p.tracks.filter { p.addedDates?[$0.id] == nil }
            for t in p.tracks {
                guard p.addedDates?[t.id] != nil, let date = addedOn[t.id], dated.insert(t.id).inserted,
                      likedOn[t.id].map({ $0 < date }) ?? true else { continue }
                add(t.artists, t.releaseId, added(date), imported: trust.isImported(date))
            }
            // Once songs have dates, the others were there before.
            let fade = decay(p.addedDates == nil ? p.updatedAt : p.createdAt, now: now, halfLife: W.playlistHalfLife)
            let capped = !p.isHandMade || wasImported
            let scale = capped ? min(1, W.sourcedPlaylistTracks / Double(max(1, undated.count))) : 1
            for t in undated {
                add(t.artists, t.releaseId, W.inPlaylist * fade * scale,
                    imported: trust.isImported(added: nil, playlistImported: wasImported))
            }
        }
        for a in settings.artists { add([a], nil, W.pickedArtist) }
        for s in settings.skips {
            out.append(Sign(artist: ArtistRef(id: s.artistId, name: ""), releaseId: s.releaseId,
                            weight: W.skip * (decay(s.at, now: now, halfLife: W.skipHalfLife)
                                + decay(s.at, now: now, halfLife: W.playNowHalfLife))))
        }
        return out
    }

    /// `stats`, when given, tells how much was played in Echo, and whom:
    /// what an import brought then counts less (`ImportTrust`).
    public static func profile(_ library: UserLibrary, _ settings: TasteSettings, stats: ListeningStats? = nil,
                               now: Date = Date()) -> TasteProfile {
        let trust = stats.map { ImportTrust(library, stats: $0) } ?? .none
        let signs = signs(library, settings, trust: trust, stats: stats, now: now)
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
        var profile = TasteProfile(artists: artists, genres: genres)
        // Artists with no catalog id (SoundCloud, YouTube) count for the
        // styles only, played or liked here.
        var named: [String: Double] = [:]
        func name(_ artists: [ArtistRef], _ weight: Double) {
            guard let a = artists.first, a.id.isEmpty, !a.name.isEmpty else { return }
            named[a.name, default: 0] += weight
        }
        // A set's "artist" is a channel (« Boiler Room »): no taste of the listener.
        for h in library.history where !h.track.isDJSet {
            name(h.track.artists, Weight.play * decay(h.playedAt, now: now, halfLife: Weight.playHalfLife)
                + Weight.playNow * decay(h.playedAt, now: now, halfLife: Weight.playNowHalfLife))
        }
        for t in library.likedTracks where !t.item.isDJSet {
            name(t.item.artists, Weight.like * decay(t.addedAt, now: now, halfLife: Weight.likeHalfLife))
        }
        profile.namedScores = named
        return profile.restyled(StyleIndex())
    }

    /// Positive scores, highest first (ties by id), with their share.
    static func ranked(_ scores: [String: Double]) -> [(key: String, score: Double, share: Double)] {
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
        for h in library.history where !h.track.isDJSet {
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
        for liked in library.likedTracks where !liked.item.isDJSet {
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
