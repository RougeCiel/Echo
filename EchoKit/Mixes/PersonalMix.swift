import Foundation

/// The mixes Echo makes for the listener and renews on its own ("Faits pour
/// vous"). Never stored in the library: only a mix saved as a playlist is.
public enum PersonalMix {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case onRepeat, favorites, discover, energy, chill, fresh

        public var title: String {
            switch self {
            case .onRepeat: return "En boucle"
            case .favorites: return "Favoris"
            case .discover: return "Découvertes"
            case .energy: return "Énergie"
            case .chill: return "Détente"
            case .fresh: return "Nouveautés"
            }
        }

        /// The mix page's description.
        public var blurb: String {
            switch self {
            case .onRepeat: return "Vos écoutes du moment, avec d'autres titres chaque jour."
            case .favorites: return "Vos titres préférés du moment, et quelques-uns à retrouver."
            case .discover: return "Des artistes nouveaux pour vous, proches de ce que vous écoutez ces jours-ci."
            case .energy: return "Des titres qui donnent envie de bouger, d'après vos goûts."
            case .chill: return "Des titres pour ralentir, d'après vos goûts."
            case .fresh: return "Les dernières sorties de vos artistes."
            }
        }

        /// Below this the mix is not shown: a few tracks do not make a mix.
        public var minimumTracks: Int {
            switch self {
            case .onRepeat: return 8
            case .favorites, .discover, .energy, .chill: return 12
            case .fresh: return 6
            }
        }

        /// The mood mixes and Découvertes are the generator's own path. A mood
        /// mix is half tracks they know, half new ones close to their taste.
        public var request: MixRequest? {
            switch self {
            case .energy: return MixRequest(mood: .energy, familiarity: .mixed, minutes: 100)
            case .chill: return MixRequest(mood: .chill, familiarity: .mixed, minutes: 100)
            case .discover: return MixRequest(familiarity: .discover, minutes: 100)
            default: return nil
            }
        }
    }

    /// The day ("2026-12-13", local) the mix belongs to: a new day, a new mix.
    public static func period(_ kind: Kind, now: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// A mix made for this period, outdated all the same: a listening session
    /// has passed since (8 plays, 2 hours at least). Not Favoris nor
    /// Nouveautés, which do not come from what just played.
    public static func isOutdated(_ kind: Kind, generatedAt: Date, history: [HistoryEntry], now: Date) -> Bool {
        guard kind != .favorites, kind != .fresh, now.timeIntervalSince(generatedAt) >= 2 * 3600 else { return false }
        return history.prefix(8).count { $0.playedAt > generatedAt } == 8
    }

    /// The same mix all day; "Renouveler le mix" bumps `reroll`.
    public static func seed(_ kind: Kind, period: String, reroll: Int) -> UInt64 {
        stableSeed(kind.rawValue, period, String(reroll))
    }
}

/// FNV-1a 64 over the UTF-8 of `parts` joined by "|". Never `hashValue`:
/// `Hasher` is seeded per launch, and a mix must not change on relaunch.
public func stableSeed(_ parts: String...) -> UInt64 { stableSeed(parts) }

func stableSeed(_ parts: [String]) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in parts.joined(separator: "|").utf8 {
        hash ^= UInt64(byte)
        hash = hash &* 0x0000_0100_0000_01b3
    }
    return hash
}

/// A per-song uniform draw strictly inside (0, 1), whatever the input order
/// and whichever other candidates exist. 52 bits, so that adding ½ stays
/// exact and the top value never rounds up to 1 (which would make the
/// Gumbel key infinite).
func unitDraw(seed: UInt64, key: String) -> Double {
    (Double(stableSeed(String(seed), key) >> 12) + 0.5) / 4_503_599_627_370_496 // 2^52
}

/// What the listener asked for in « J'ai envie de… ». Also the recipe of the
/// automatic mood mixes.
public struct MixRequest: Codable, Hashable, Sendable {
    public enum Mood: String, Codable, CaseIterable, Sendable {
        case energy, goodMood, party, chill, focus, melancholy

        public var title: String {
            switch self {
            case .energy: return "Énergie"
            case .goodMood: return "Bonne humeur"
            case .party: return "Soirée"
            case .chill: return "Détente"
            case .focus: return "Concentration"
            case .melancholy: return "Mélancolie"
            }
        }

        /// « Un mix … »
        var adjective: String {
            switch self {
            case .energy: return "énergique"
            case .goodMood: return "de bonne humeur"
            case .party: return "pour une soirée"
            case .chill: return "détente"
            case .focus: return "pour se concentrer"
            case .melancholy: return "mélancolique"
            }
        }
    }

    public enum Familiarity: String, Codable, CaseIterable, Sendable {
        case known, mixed, discover

        /// The share of tracks the listener already knows.
        public var familiarQuota: Double {
            switch self {
            case .known: return 0.85
            case .mixed: return 0.5
            case .discover: return 0.15
            }
        }
    }

    /// nil: « peu importe ».
    public var mood: Mood?
    /// Up to 3 catalog genre ids; empty: the listener's own styles.
    public var genres: [String]
    public var familiarity: Familiarity
    /// 30, 60 or 120.
    public var minutes: Int
    /// « Autour d'un artiste ».
    public var artist: ArtistRef?
    public var noExplicit: Bool

    public init(mood: Mood? = nil, genres: [String] = [], familiarity: Familiarity = .mixed, minutes: Int = 60,
                artist: ArtistRef? = nil, noExplicit: Bool = false) {
        self.mood = mood
        self.genres = genres
        self.familiarity = familiarity
        self.minutes = minutes
        self.artist = artist
        self.noExplicit = noExplicit
    }

    /// Lenient: the request lives in UserDefaults and in the mix cache, and a
    /// value from another build (an unknown mood) must not lose the rest.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mood = (try? c.decodeIfPresent(Mood.self, forKey: .mood)) ?? nil
        genres = (try? c.decodeIfPresent([String].self, forKey: .genres)) ?? []
        familiarity = (try? c.decodeIfPresent(Familiarity.self, forKey: .familiarity)) ?? .mixed
        minutes = (try? c.decodeIfPresent(Int.self, forKey: .minutes)) ?? 60
        artist = (try? c.decodeIfPresent(ArtistRef.self, forKey: .artist)) ?? nil
        noExplicit = (try? c.decodeIfPresent(Bool.self, forKey: .noExplicit)) ?? false
    }

    /// The same request gives the same mix; « Régénérer » bumps `reroll`.
    public func seed(reroll: Int) -> UInt64 { stableSeed(canonicalJSON, String(reroll)) }

    /// The same request on another day gives another mix.
    public func seed(day: String, reroll: Int) -> UInt64 { stableSeed(canonicalJSON, day, String(reroll)) }

    /// Sorted keys, so the seed does not depend on how the encoder orders them.
    var canonicalJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    /// « Détente · Jazz », « Détente », « Jazz, Soul & Funk », « Détente · autour de X »,
    /// « Autour de X », or « Mix du moment » when nothing is chosen.
    public func title(genreName: (String) -> String?) -> String {
        let names = genres.compactMap(genreName)
        if let artist {
            return mood.map { "\($0.title) · autour \(Self.of(artist.name))" } ?? "Autour \(Self.of(artist.name))"
        }
        if let first = names.first {
            return mood.map { "\($0.title) · \(first)" } ?? names.joined(separator: ", ")
        }
        return mood?.title ?? "Mix du moment"
    }

    /// « Un mix détente plutôt Jazz et Soul & Funk, entre valeurs sûres et
    /// découvertes, pendant 1 heure. »
    public func summary(genreName: (String) -> String?) -> String {
        let names = genres.compactMap(genreName)
        var what: [String] = []
        if let mood {
            what.append(mood.adjective)
        } else if names.isEmpty && artist == nil {
            what.append("d'après vos goûts")
        }
        if !names.isEmpty { what.append("plutôt " + Self.list(names)) }
        if let artist { what.append("autour \(Self.of(artist.name))") }
        let discovery: String
        switch familiarity {
        case .known: discovery = "avec vos valeurs sûres"
        case .mixed: discovery = "entre valeurs sûres et découvertes"
        case .discover: discovery = "plein de découvertes"
        }
        return "Un mix \(what.joined(separator: " ")), \(discovery), pendant \(Self.duration(minutes))."
    }

    /// « de Daft Punk », « d'Avicii ».
    static func of(_ name: String) -> String {
        let first = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).first
        return first.map { "aeiou".contains($0) } == true ? "d'\(name)" : "de \(name)"
    }

    /// « Jazz », « Jazz et Blues », « Jazz, Blues et Soul & Funk ».
    static func list(_ names: [String]) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " et " + names[names.count - 1]
    }

    /// « 30 minutes », « 1 heure », « 2 heures », « 1 h 40 ».
    static func duration(_ minutes: Int) -> String {
        let m = max(0, minutes)
        if m < 60 { return "\(m) minutes" }
        if m % 60 == 0 { return m == 60 ? "1 heure" : "\(m / 60) heures" }
        return String(format: "%d h %02d", m / 60, m % 60)
    }
}

/// A track's energy as a mood source vouches for it (a mood radio).
public struct MoodHint: Hashable, Sendable {
    /// 0 calm … 1 intense.
    public var energy: Double
    public var confidence: Double

    public init(energy: Double, confidence: Double) {
        self.energy = energy
        self.confidence = confidence
    }
}

/// A track from the catalog, with what its source said about it.
public struct MixCandidate: Hashable, Sendable {
    public var track: Track
    /// A genre chart's id, or the release's genre.
    public var genre: String?
    /// It came from a mood radio.
    public var mood: MoodHint?
    /// Nouveautés: the release it came with.
    public var releaseDate: Date?
    public var releaseKind: Release.Kind?
    /// The artist whose radio brought it.
    public var radioOf: String?

    public init(track: Track, genre: String? = nil, mood: MoodHint? = nil, releaseDate: Date? = nil,
                releaseKind: Release.Kind? = nil, radioOf: String? = nil) {
        self.track = track
        self.genre = genre
        self.mood = mood
        self.releaseDate = releaseDate
        self.releaseKind = releaseKind
        self.radioOf = radioOf
    }
}

/// Everything a mix is made from, snapshotted by the app: the engine is pure.
public struct MixContext: Sendable {
    public var library: UserLibrary
    public var stats: ListeningStats
    public var settings: TasteSettings
    public var profile: TasteProfile
    /// Similar artists by artist id (the home page's).
    public var related: [String: [ArtistSummary]]
    /// Genre names by id, for titles.
    public var genreNames: [String: String]
    /// Track ids no source was found for.
    public var unavailable: Set<String>
    /// Song keys removed from this mix (« Retirer du mix », 30 days).
    public var removed: Set<String>
    public var now: Date
    public var calendar: Calendar
    /// Song keys of the last draws of this mix, and how many draws ago each
    /// held it (1: the one on show): a new one brings other songs.
    public var shown: [String: [Int]]
    /// What is known of tracks' tempos, by track id (`TempoCache`): the
    /// energy curves of the mood mixes keep neighbours close in tempo.
    public var tempos: [String: TrackTempo]

    public init(library: UserLibrary, stats: ListeningStats, settings: TasteSettings, profile: TasteProfile,
                related: [String: [ArtistSummary]] = [:], genreNames: [String: String] = [:],
                unavailable: Set<String> = [], removed: Set<String> = [], now: Date = Date(),
                calendar: Calendar = .current, tempos: [String: TrackTempo] = [:], shown: [String: [Int]] = [:]) {
        self.library = library
        self.stats = stats
        self.settings = settings
        self.profile = profile
        self.related = related
        self.genreNames = genreNames
        self.unavailable = unavailable
        self.removed = removed
        self.now = now
        self.calendar = calendar
        self.tempos = tempos
        self.shown = shown
    }
}

/// A mix as made: a snapshot, shown and played until the next one is ready.
public struct GeneratedMix: Codable, Equatable, Sendable, Identifiable {
    /// Why the mix is not quite what was asked.
    public enum Note: String, Codable, Sendable {
        /// Too few tracks in the chosen styles: tracks of close styles came in.
        case widenedStyles
        /// Too few known tracks: more discoveries.
        case fewerKnown
        /// Too few discoveries: more known tracks.
        case fewerNew
        /// Shorter than asked: nothing more fits.
        case shorter
    }

    /// The kind's raw value, or "wish".
    public var id: String
    public var kind: PersonalMix.Kind?
    public var request: MixRequest?
    public var title: String
    public var tracks: [Track]
    /// Up to 3 most frequent main artists (ties: first to appear).
    public var leadArtists: [String]
    public var notes: [Note]
    /// "" for a wish.
    public var period: String
    public var reroll: Int
    /// Nouveautés: the release ids it was made from, sorted; else "".
    public var inputKey: String
    public var generatedAt: Date

    public init(id: String, kind: PersonalMix.Kind?, request: MixRequest?, title: String, tracks: [Track],
                leadArtists: [String], notes: [Note], period: String, reroll: Int, inputKey: String,
                generatedAt: Date) {
        self.id = id
        self.kind = kind
        self.request = request
        self.title = title
        self.tracks = tracks
        self.leadArtists = leadArtists
        self.notes = notes
        self.period = period
        self.reroll = reroll
        self.inputKey = inputKey
        self.generatedAt = generatedAt
    }

    public var duration: TimeInterval { tracks.reduce(0) { $0 + $1.duration } }
}

/// The latest mixes and what was removed from them
/// (Caches/Monochrome/personal-mixes.json). Purgeable: anything worth
/// keeping is saved as a playlist, and a lost cache only means remaking them.
public struct MixCache: Codable, Sendable {
    /// « Retirer du mix » holds this long.
    public static let removalLifetime: TimeInterval = 30 * 24 * 3600

    public var mixes: [GeneratedMix] = []
    public var lastWish: GeneratedMix?
    /// Mix id (kind raw value) → song key → when it was removed.
    public var removed: [String: [String: Date]] = [:]
    /// Mix id → the song keys of its last draws, latest first.
    public var shown: [String: [[String]]] = [:]

    /// Draws remembered per mix.
    public static let drawsKept = 3

    public init(mixes: [GeneratedMix] = [], lastWish: GeneratedMix? = nil, removed: [String: [String: Date]] = [:],
                shown: [String: [[String]]] = [:]) {
        self.mixes = mixes
        self.lastWish = lastWish
        self.removed = removed
        self.shown = shown
    }

    /// `shown` came later: a file without it is still good.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mixes = try c.decode([GeneratedMix].self, forKey: .mixes)
        lastWish = try c.decodeIfPresent(GeneratedMix.self, forKey: .lastWish)
        removed = try c.decode([String: [String: Date]].self, forKey: .removed)
        shown = try c.decodeIfPresent([String: [[String]]].self, forKey: .shown) ?? [:]
    }

    /// Notes a draw on show; `replacing`: the same one, topped up.
    public mutating func note(_ keys: [String], for mixId: String, replacing: Bool = false) {
        var draws = shown[mixId] ?? []
        if replacing, !draws.isEmpty { draws.removeFirst() }
        shown[mixId] = Array(([keys] + draws).prefix(Self.drawsKept))
    }

    /// `MixContext.shown`; `skippingLatest` when the draw on show is made again.
    public func shownAgo(_ mixId: String, skippingLatest: Bool = false) -> [String: [Int]] {
        var out: [String: [Int]] = [:]
        for (i, keys) in (shown[mixId] ?? []).dropFirst(skippingLatest ? 1 : 0).enumerated() {
            for key in Set(keys) { out[key, default: []].append(i + 1) }
        }
        return out
    }

    /// Any error (no file, a damaged one, a kind from a later build) gives an
    /// empty cache: the mixes are made again.
    public static func load(from url: URL) -> MixCache {
        guard let data = try? Data(contentsOf: url) else { return MixCache() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode(MixCache.self, from: data)) ?? MixCache()
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// Without the removals older than 30 days.
    public func pruned(now: Date) -> MixCache {
        var copy = self
        copy.removed = removed
            .mapValues { $0.filter { now.timeIntervalSince($0.value) < Self.removalLifetime } }
            .filter { !$0.value.isEmpty }
        return copy
    }

    /// The song keys still removed from a mix (`MixContext.removed`).
    public func removedKeys(_ mixId: String, now: Date) -> Set<String> {
        Set((removed[mixId] ?? [:]).filter { now.timeIntervalSince($0.value) < Self.removalLifetime }.keys)
    }

    /// The mix of a kind, if any.
    public func mix(_ kind: PersonalMix.Kind) -> GeneratedMix? { mixes.first { $0.kind == kind } }
}
