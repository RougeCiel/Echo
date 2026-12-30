import EchoKit
import Foundation

/// The home page's catalog data, kept across visits and refreshed after a
/// while, shaped by the listener's tastes (`profile`, from `TasteStore`):
/// their genres first, their artists' new releases, mixes made for them.
@MainActor
@Observable
final class HomeModel {
    static let shared = HomeModel()

    private(set) var feed: HomeFeed?
    private(set) var error: String?
    /// New releases of the artists followed and of those played most.
    private(set) var newReleases: [Release] = []
    /// `newReleases` was looked for at least once and the catalog answered
    /// (it may be empty): the Nouveautés mix waits for it.
    private(set) var newReleasesLoaded = false
    /// Some lookups of the last answer failed: `newReleases` may miss some,
    /// and a short Nouveautés then is no real shortage.
    private(set) var newReleasesIncomplete = false
    /// Every lookup of the last try failed (offline): what was found before
    /// stays, and the next visit tries again.
    private(set) var newReleasesFailed = false
    /// Artists similar to the profile's, that the library does not know yet.
    private(set) var recommended: [ArtistSummary] = []
    /// Artists similar to each of the profile's top artists, by artist id.
    private(set) var related: [String: [ArtistSummary]] = [:]
    /// Pictures of the profile's top artists, for their mixes.
    private(set) var avatars: [String: URL] = [:]
    private(set) var genres: [Genre] = []
    private(set) var sets: [DJSet] = []
    /// Charts per genre id, loaded when their pill is picked.
    private(set) var charts: [String: GenreFeed] = [:]
    private(set) var failedCharts: Set<String> = []
    /// The listener's tastes; the home page keeps it up to date.
    var profile: TasteProfile = .empty
    /// The genre whose chart the home page shows, when picked (remembered);
    /// nil: the listener's favourite.
    var selectedGenreId: String? = UserDefaults.standard.string(forKey: "home.genre") {
        didSet { UserDefaults.standard.set(selectedGenreId, forKey: "home.genre") }
    }

    /// Similar artists were looked for at least once, found or not.
    private(set) var recommendationsLoaded = false
    private var recommendedKey: [String] = []
    private var loadedAt: Date?
    private var newReleasesKey: [String] = []
    private var newReleasesAt: Date?
    private static let refreshAfter: TimeInterval = 30 * 60
    /// Releases newer than this count as new.
    private static let newWindow: TimeInterval = 90 * 24 * 3600
    private nonisolated static let perArtist = 3
    /// Ids of genres that are not music to rank (children's records).
    private static let unranked: Set<String> = ["95"]

    /// The genres with a chart worth showing, in the catalog's order.
    var pickableGenres: [Genre] { genres.filter { !Self.unranked.contains($0.id) } }

    /// The genres with a chart worth showing, the listener's first.
    var chartGenres: [Genre] {
        TasteEngine.ordered(pickableGenres, by: profile)
    }

    var selectedGenre: Genre? {
        chartGenres.first { $0.id == selectedGenreId } ?? chartGenres.first
    }

    /// The genre the listener is most into, when the profile knows one.
    var favoriteGenre: Genre? {
        for g in profile.genres { if let genre = genres.first(where: { $0.id == g.item }) { return genre } }
        return nil
    }

    /// The favourite genre's chart, once loaded.
    var favoriteChart: (genre: Genre, feed: GenreFeed)? {
        guard let g = favoriteGenre, let feed = charts[g.id] else { return nil }
        return (g, feed)
    }

    /// The hero's slides: for the listener first (new releases of their
    /// artists, the top album of their genre), then the top albums and the
    /// catalog's playlists of the moment in turn; the editors' picks when
    /// the chart is short.
    var heroSlides: [HeroSlide] {
        guard let feed else { return [] }
        var slides = newReleases.prefix(2).map { HeroSlide(item: .release($0), eyebrow: "Nouveauté pour vous") }
        if let fav = favoriteChart, let top = fav.feed.releases.first {
            slides.append(HeroSlide(item: .release(top), eyebrow: "N°1 en \(fav.genre.name)"))
        }
        let albums = feed.topReleases.prefix(4).enumerated().map {
            HeroSlide(item: .release($0.element), eyebrow: $0.offset == 0 ? "N°1 des albums" : "Album du moment")
        }
        let playlists = feed.playlists.prefix(3).map { HeroSlide(item: .playlist($0), eyebrow: "Playlist à la une") }
        for i in 0..<max(albums.count, playlists.count) {
            if i < albums.count { slides.append(albums[i]) }
            if i < playlists.count { slides.append(playlists[i]) }
        }
        if slides.count < 3 {
            slides += feed.selection.prefix(4).map { HeroSlide(item: .release($0), eyebrow: "Sélection de la rédaction") }
        }
        var seen = Set<String>()
        return Array(slides.filter { seen.insert($0.id).inserted }.prefix(9))
    }

    // MARK: Library shelves

    /// The shelves made from the library (quick picks, albums of the moment,
    /// songs to rediscover), worked out again only when the plays, the liked
    /// tracks or the day change: each normalizes song titles, too slow to run
    /// on every redraw of the page.
    struct LibraryShelves {
        var quickPicks: [Track] = []
        var heavyRotation: [Release] = []
        var rediscover: [Track] = []
    }

    /// The inputs the shelves were made from. Whole arrays, not a summary key:
    /// a cover filled in after a play, or older plays merged from another
    /// device into a full history, must refresh the shelves too. Comparing
    /// arrays that share storage (the usual, unchanged case) returns at once.
    /// The day: the shelves use 30-day windows, and the page may stay open
    /// across midnight.
    private struct ShelvesInputs: Equatable {
        var history: [HistoryEntry]
        var liked: [Saved<Track>]
        var day: Date
    }

    @ObservationIgnored private var shelvesCache: (inputs: ShelvesInputs, shelves: LibraryShelves)?

    func libraryShelves(_ library: UserLibrary, now: Date = .now) -> LibraryShelves {
        let inputs = ShelvesInputs(history: library.history, liked: library.likedTracks,
                                   day: Calendar.current.startOfDay(for: now))
        if let cache = shelvesCache, cache.inputs == inputs { return cache.shelves }
        var songs = Set<String>()
        var releases = Set<String>()
        // The same song heard from two releases shows once, and an album once.
        let picks = library.recentTracks(limit: 40)
            .filter { songs.insert(TextNormalizer.listeningKey(title: $0.title, artist: $0.primaryArtist)).inserted }
            .filter { $0.releaseId.map { releases.insert($0).inserted } ?? true }
            .prefix(8).map { $0 }
        let shelves = LibraryShelves(quickPicks: picks,
                                     heavyRotation: TasteEngine.heavyRotation(library, now: now),
                                     rediscover: TasteEngine.rediscover(library, now: now))
        shelvesCache = (inputs, shelves)
        return shelves
    }

    // MARK: Mixes

    /// "Vos mix": a mix per favourite artist (their radio: them and similar
    /// artists), per favourite genre (its chart, shuffled), the liked tracks
    /// shuffled, and a discovery mix around an artist new to the listener.
    /// `hasFavorites`: the Favoris mix is ready (« Faits pour vous »), and the
    /// liked tracks would only repeat it; `hasDiscoveries`: likewise Découvertes.
    func mixes(library: UserLibrary, hasFavorites: Bool = false, hasDiscoveries: Bool = false) -> [HomeMix] {
        let artists = profile.topArtists(4).map { a -> HomeMix in
            let others = (related[a.id] ?? []).prefix(2).map(\.name)
            let subtitle = others.isEmpty ? "\(a.name) et des artistes proches" : ([a.name] + others).joined(separator: ", ") + " et plus"
            return HomeMix(kind: .artist(a), title: a.name, subtitle: subtitle,
                           artworkURL: avatars[a.id] ?? Self.cover(of: a.id, in: library))
        }
        let genreMixes = profile.genres.prefix(2).compactMap { g -> HomeMix? in
            guard let genre = genres.first(where: { $0.id == g.item }) else { return nil }
            return HomeMix(kind: .genre(genre), title: genre.name, subtitle: "Les titres \(genre.name) du moment, dans le désordre",
                           artworkURL: genre.pictureURL)
        }
        var extras: [HomeMix] = []
        if !hasDiscoveries, let r = recommended.first {
            extras.append(HomeMix(kind: .discovery(r), title: "Découvertes",
                                  subtitle: "\(r.name) et d'autres artistes nouveaux pour vous", artworkURL: r.avatarURL))
        }
        let liked = library.likedTracks
        if liked.count >= 8, !hasFavorites {
            extras.append(HomeMix(kind: .liked, title: "Titres aimés",
                                  subtitle: "\(Format.number(liked.count)) titres, dans un nouvel ordre", artworkURL: liked.first?.item.artworkURL))
        }
        // Artists and genres in turn, the extras in between.
        var out: [HomeMix] = []
        var queues = [artists, genreMixes, extras]
        while queues.contains(where: { !$0.isEmpty }) {
            for i in queues.indices where !queues[i].isEmpty { out.append(queues[i].removeFirst()) }
        }
        return out
    }

    func play(_ mix: HomeMix, with player: PlayerController) async {
        switch mix.kind {
        case .artist(let a): player.startRadio(artist: a)
        case .discovery(let a): player.startRadio(artist: ArtistRef(id: a.id, name: a.name))
        case .liked: player.playShuffled(LibraryStore.shared.library.likedTracks.map(\.item))
        case .genre(let g):
            if charts[g.id] == nil { await loadChart(of: g) }
            if let tracks = charts[g.id]?.tracks, !tracks.isEmpty { player.playShuffled(tracks) }
        case .personal(let k):
            // In the mix's own order (its energy curve).
            if let mix = MixStore.shared.ready(k) { MixStore.shared.play(mix) }
        }
    }

    /// The cover of the artist's latest track in the library.
    private static func cover(of artistId: String, in library: UserLibrary) -> URL? {
        library.history.first { $0.track.artists.first?.id == artistId && $0.track.artworkURL != nil }?.track.artworkURL
            ?? library.likedTracks.first { $0.item.artists.first?.id == artistId && $0.item.artworkURL != nil }?.item.artworkURL
    }

    // MARK: Loading

    func load(force: Bool = false) async {
        if !force, feed != nil, let loadedAt, Date().timeIntervalSince(loadedAt) < Self.refreshAfter {
            // Out of reach the last time, the genres are asked for again:
            // without them, two sections of the page are missing.
            await loadGenres()
            return
        }
        if force { error = nil }
        // The home feed, the genres and the sets together.
        let needsGenres = genres.isEmpty || force
        async let home = Catalog.shared.home()
        async let genreList = Self.fetchGenres(needsGenres)
        async let popularSets = HearthisSource.shared.popular()
        do {
            let f = try await home
            feed = f
            if let list = await genreList, !list.isEmpty { genres = list }
            sets = await popularSets
            error = nil
            loadedAt = Date()
            // Not a word on the page about missing genres: one more try, now
            // that the feed is on show.
            if genres.isEmpty {
                try? await Task.sleep(for: .seconds(2))
                await loadGenres()
            }
            // Charts move during the day: the ones on show are fetched again.
            charts = [:]
            failedCharts = []
            if let genre = selectedGenre { await loadChart(of: genre) }
            if let genre = favoriteGenre { await loadChart(of: genre) }
            homeRetries = 0
        } catch {
            guard feed == nil, !Task.isCancelled else { return }
            // A busy catalog answers again seconds later: the skeleton stays
            // up meanwhile, and the error only shows if it lasts.
            if error is CatalogError, homeRetries < 2 {
                homeRetries += 1
                try? await Task.sleep(for: .seconds(homeRetries * 3))
                guard !Task.isCancelled, feed == nil else { return }
                await load(force: force)
                return
            }
            homeRetries = 0
            self.error = error.localizedDescription
        }
    }

    /// The home feed's failures in a row, asked again by itself (`load`).
    @ObservationIgnored private var homeRetries = 0

    private nonisolated static func fetchGenres(_ needed: Bool) async -> [Genre]? {
        guard needed else { return nil }
        return try? await Catalog.shared.genres()
    }

    /// The genres alone (the search page's grid), without the rest of the feed.
    func loadGenres() async {
        guard genres.isEmpty, let list = try? await Catalog.shared.genres() else { return }
        genres = list
    }

    func loadChart(of genre: Genre) async {
        guard charts[genre.id] == nil else { return }
        failedCharts.remove(genre.id)
        do {
            charts[genre.id] = try await Catalog.shared.genreFeed(id: genre.id)
        } catch {
            if !Task.isCancelled { failedCharts.insert(genre.id) }
        }
    }

    /// Artists similar to the profile's top artists (`seeds`); those in
    /// `known` (the library's, the hidden ones) are not recommended. Also the
    /// seeds' pictures, for their mixes.
    func loadRecommendations(seeds: [ArtistRef], known: Set<String>, pictures: [String: URL]) async {
        let key = seeds.map(\.id) + [String(known.count), String(known.hashValue)]
        guard key != recommendedKey else { return }
        guard !seeds.isEmpty else {
            recommended = []
            related = [:]
            recommendedKey = key
            recommendationsLoaded = true
            return
        }
        let cachedRelated = related
        let cachedAvatars = avatars.merging(pictures) { a, _ in a }
        let found = await withTaskGroup(of: (String, [ArtistSummary]?, URL?).self) { group in
            for seed in seeds {
                group.addTask {
                    async let list: [ArtistSummary]? = cachedRelated[seed.id] == nil
                        ? (try? await Catalog.shared.relatedArtists(of: seed.id)) : nil
                    async let summary: ArtistSummary? = cachedAvatars[seed.id] == nil
                        ? (try? await Catalog.shared.artistSummary(id: seed.id)) : nil
                    return (seed.id, await list, await summary?.avatarURL)
                }
            }
            var out: [(String, [ArtistSummary]?, URL?)] = []
            for await r in group { out.append(r) }
            return out
        }
        if Task.isCancelled { return }
        var lists = cachedRelated
        var pics = cachedAvatars
        for (id, list, picture) in found {
            if let list { lists[id] = list }
            if let picture { pics[id] = picture }
        }
        related = lists
        avatars = pics
        recommended = Recommender.artists(related: seeds.compactMap { lists[$0.id] }, known: known)
        recommendedKey = key
        recommendationsLoaded = true
    }

    /// New releases (last 90 days, 3 per artist) of `artists`
    /// (`ReleaseArtists`).
    func loadNewReleases(of artists: [ArtistRef]) async {
        let picked = artists
        let key = picked.map(\.id).sorted()
        if key == newReleasesKey, let newReleasesAt, Date().timeIntervalSince(newReleasesAt) < Self.refreshAfter { return }
        guard !picked.isEmpty else {
            newReleases = []
            newReleasesKey = key
            newReleasesLoaded = true
            newReleasesIncomplete = false
            newReleasesFailed = false
            return
        }
        let cutoff = Date().addingTimeInterval(-Self.newWindow)
        var found: [Release] = []
        var failures = 0
        // A few at a time: stays well under Deezer's quota.
        for chunk in picked.chunks(of: 4) {
            await withTaskGroup(of: [Release]?.self) { group in
                for artist in chunk {
                    group.addTask {
                        // nil: no answer, unlike an artist with nothing new.
                        guard let releases = try? await Catalog.shared.latestReleases(of: artist) else { return nil }
                        // Newest first: a prolific artist's run of singles stays short.
                        return Array(releases.filter { ($0.releaseDate ?? .distantPast) >= cutoff }.prefix(Self.perArtist))
                    }
                }
                for await releases in group {
                    if let releases { found += releases } else { failures += 1 }
                }
            }
            if Task.isCancelled { return }
        }
        guard failures < picked.count else {
            // Offline: an empty list would read as "nothing new" and empty
            // Nouveautés for the day.
            newReleasesFailed = true
            return
        }
        var seen = Set<String>()
        newReleases = found
            .filter { seen.insert($0.id).inserted }
            .sorted { ($0.releaseDate ?? .distantPast) > ($1.releaseDate ?? .distantPast) }
        newReleasesKey = key
        // A partial answer is asked again on the next visit.
        newReleasesAt = failures > 0 ? nil : Date()
        newReleasesIncomplete = failures > 0
        newReleasesFailed = false
        newReleasesLoaded = true
    }
}

/// A mix made for the listener (see `HomeModel.mixes`).
struct HomeMix: Identifiable, Hashable {
    enum Kind: Hashable {
        case artist(ArtistRef)
        case genre(Genre)
        case liked
        case discovery(ArtistSummary)
        /// « Faits pour vous »: a mix Echo made (`MixStore`).
        case personal(PersonalMix.Kind)
    }

    let kind: Kind
    let title: String
    let subtitle: String
    let artworkURL: URL?

    var id: String {
        switch kind {
        case .artist(let a): return "artist-\(a.id)"
        case .genre(let g): return "genre-\(g.id)"
        case .liked: return "liked"
        case .discovery: return "discovery"
        case .personal(let k): return "personal-\(k.rawValue)"
        }
    }

    /// The artist a mix is built around, to stop recommending.
    var artist: ArtistRef? {
        switch kind {
        case .artist(let a): return a
        case .discovery(let a): return ArtistRef(id: a.id, name: a.name)
        default: return nil
        }
    }
}
