import EchoKit
import SwiftUI

/// The Accueil tab, in the manner of Apple Music and Spotify: what was played
/// last as quick tiles, the hero of albums and playlists of the moment, the
/// chart, the charts per genre, then shelves (new releases from followed
/// artists, artists to discover, popular albums and playlists, editors'
/// picks, DJ sets, genres). The page takes the colour of the slide on show.
struct HomeView: View {
    @State private var model = HomeModel.shared
    @State private var store = LibraryStore.shared
    @State private var heroSlide: HeroSlide.ID?

    /// The same song heard from two releases shows once, and an album once.
    private var quickPicks: [Track] {
        var songs = Set<String>()
        var releases = Set<String>()
        return store.library.recentTracks(limit: 40)
            .filter { songs.insert(TextNormalizer.songKey(title: $0.title, artist: $0.primaryArtist)).inserted }
            .filter { $0.releaseId.map { releases.insert($0).inserted } ?? true }
            .prefix(8).map { $0 }
    }

    private var heroArtwork: URL? {
        let slides = model.heroSlides
        return (slides.first { $0.id == heroSlide } ?? slides.first)?.artworkURL
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                HomeGreeting()
                if quickPicks.count >= 2 {
                    QuickPicksGrid(tracks: quickPicks)
                }
                if let feed = model.feed {
                    if !model.heroSlides.isEmpty {
                        HeroCarousel(slides: model.heroSlides, current: $heroSlide)
                    }
                    topChart(feed.topTracks)
                    GenreChartSection(model: model)
                    shelves(feed)
                } else if let error = model.error {
                    VStack(spacing: 14 * Metrics.scale) {
                        MonoMessage(symbol: "wifi.exclamationmark", title: "Accueil indisponible", message: error)
                        Button("Réessayer") { Task { await model.load(force: true) } }
                            .monoSecondaryButtonStyle()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                } else {
                    HomeSkeleton()
                }
            }
            .padding(.top, 4 * Metrics.scale)
            .padding(.bottom, 32 * Metrics.scale)
            // Behind the content, reaching up under the title bar: it
            // scrolls away with the top of the page.
            .background(alignment: .top) {
                HomeBackdrop(url: heroArtwork)
                    .frame(height: 1000 * Metrics.scale)
                    .offset(y: -360 * Metrics.scale)
                    .allowsHitTesting(false)
            }
        }
        .scrollIndicators(.hidden)
        .background(Mono.background.ignoresSafeArea())
        .modifier(HomeTitle())
        #if os(iOS)
        .refreshable { await model.load(force: true) }
        #endif
        .task { await model.load() }
        .task(id: Recommender.seeds(store.library).map(\.id)) {
            await model.loadRecommendations(store.library)
        }
        .task(id: store.library.followedArtists.map(\.item.id)) {
            await model.loadFollowedReleases(store.library.followedArtists.map(\.item))
        }
        .navigationDestination(for: Release.self) { ReleaseView(releaseId: $0.id, preview: $0) }
        .navigationDestination(for: ArtistLink.self) { ArtistView(artistId: $0.id) }
        .navigationDestination(for: Genre.self) { GenreView(genre: $0) }
        .navigationDestination(for: CatalogPlaylist.self) { CatalogPlaylistView(playlist: $0) }
    }

    // MARK: Sections

    @ViewBuilder
    private func topChart(_ tracks: [Track]) -> some View {
        if !tracks.isEmpty {
            VStack(alignment: .leading, spacing: 10 * Metrics.scale) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2 * Metrics.scale) {
                        SectionHeader("Top \(tracks.count) du moment")
                        Text("Les titres les plus écoutés aujourd'hui")
                            .font(MonoFont.secondary)
                            .foregroundStyle(Mono.mutedForeground)
                    }
                    Spacer(minLength: 12)
                    #if !os(tvOS)
                    PlayDiscButton(diameter: 40 * Metrics.scale) { tracks }
                    #endif
                }
                .padding(.horizontal, Metrics.pagePadding)
                RankedTrackColumns(tracks: tracks)
            }
        }
    }

    @ViewBuilder
    private func shelves(_ feed: HomeFeed) -> some View {
        Shelf(title: "Nouveautés de vos artistes", items: model.followedReleases) { release in
            NavigationLink(value: release) { PosterCard(release: release) }
                .buttonStyle(MonoTileButtonStyle())
        }
        Shelf(title: "Artistes à découvrir", items: model.recommended) { artist in
            NavigationLink(value: ArtistLink(id: artist.id)) { PosterCard(artist: artist) }
                .buttonStyle(MonoTileButtonStyle())
        }
        Shelf(title: "Albums populaires", items: feed.topReleases) { release in
            NavigationLink(value: release) { PosterCard(release: release, width: HomeMetrics.largePoster) }
                .buttonStyle(MonoTileButtonStyle())
        }
        Shelf(title: "Playlists du moment", items: feed.playlists) { playlist in
            NavigationLink(value: playlist) { PosterCard(playlist: playlist) }
                .buttonStyle(MonoTileButtonStyle())
        }
        Shelf(title: "Sélection de la rédaction", items: feed.selection) { release in
            NavigationLink(value: release) { PosterCard(release: release) }
                .buttonStyle(MonoTileButtonStyle())
        }
        Shelf(title: "Artistes populaires", items: feed.topArtists) { artist in
            NavigationLink(value: ArtistLink(id: artist.id)) { PosterCard(artist: artist) }
                .buttonStyle(MonoTileButtonStyle())
        }
        Shelf(title: "Sets du moment · hearthis.at", items: model.sets) { set in
            SetCard(set: set, shelf: model.sets)
        }
        Shelf(title: "Explorer par genre", items: model.genres) { genre in
            NavigationLink(value: genre) { GenreTile(genre: genre).frame(width: HomeMetrics.genreTile) }
                .buttonStyle(MonoTileButtonStyle())
        }
    }
}

/// "Bonsoir" and the date: under the title on iOS 26 and the Mac, at the top
/// of the page before (and on Apple TV).
private struct HomeTitle: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            content.navigationTitle("Accueil").navigationSubtitle(HomeGreeting.line(Date()))
        } else {
            content.navigationTitle("Accueil")
        }
        #elseif os(macOS)
        content.navigationTitle("Accueil").navigationSubtitle(HomeGreeting.line(Date()))
        #else
        content
        #endif
    }
}

/// The greeting at the top of the page, where the title bar has no subtitle.
struct HomeGreeting: View {
    private static let french = Locale(identifier: "fr_FR")

    static func greeting(_ date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<12: return "Bonjour"
        case 12..<18: return "Bon après-midi"
        default: return "Bonsoir"
        }
    }

    static func day(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: french).weekday(.wide).day().month(.wide))
    }

    /// "Bonsoir · samedi 13 décembre".
    static func line(_ date: Date) -> String { "\(greeting(date)) · \(day(date))" }

    private var shown: Bool {
        #if os(iOS)
        if #available(iOS 26.0, *) { return false }
        return true
        #elseif os(macOS)
        return false
        #else
        return true
        #endif
    }

    var body: some View {
        if shown {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                VStack(alignment: .leading, spacing: 2 * Metrics.scale) {
                    Text(Self.day(context.date))
                        .font(MonoFont.eyebrow)
                        .textCase(.uppercase)
                        .tracking(0.8)
                        .foregroundStyle(Mono.mutedForeground)
                    Text(Self.greeting(context.date))
                        .font(MonoFont.pageTitle)
                        .foregroundStyle(Mono.foreground)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, Metrics.pagePadding)
        }
    }
}

/// The home page's catalog data, kept across visits and refreshed after a while.
@MainActor
@Observable
final class HomeModel {
    static let shared = HomeModel()

    private(set) var feed: HomeFeed?
    private(set) var error: String?
    private(set) var followedReleases: [Release] = []
    private(set) var recommended: [ArtistSummary] = []
    private(set) var genres: [Genre] = []
    private(set) var sets: [DJSet] = []
    /// Charts per genre id, loaded when their pill is picked.
    private(set) var charts: [String: GenreFeed] = [:]
    private(set) var failedCharts: Set<String> = []
    /// The genre whose chart the home page shows (remembered).
    var selectedGenreId: String? = UserDefaults.standard.string(forKey: "home.genre") {
        didSet { UserDefaults.standard.set(selectedGenreId, forKey: "home.genre") }
    }
    private var recommendedKey: [String] = []

    private var loadedAt: Date?
    private var followedKey: [String] = []
    private var followedAt: Date?
    private static let refreshAfter: TimeInterval = 30 * 60
    /// Releases newer than this count as new.
    private static let newWindow: TimeInterval = 90 * 24 * 3600
    /// Artists checked, most recently followed first (Deezer allows 50 requests per 5 s).
    private static let followedLimit = 24
    private nonisolated static let perArtist = 3
    /// Ids of genres that are not music to rank (children's records).
    private static let unranked: Set<String> = ["95"]

    /// The genres with a chart worth showing.
    var chartGenres: [Genre] { genres.filter { !Self.unranked.contains($0.id) } }

    var selectedGenre: Genre? {
        chartGenres.first { $0.id == selectedGenreId } ?? chartGenres.first
    }

    /// The hero's slides: the top albums and the catalog's playlists of the
    /// moment, in turn; the editors' picks when the chart is short.
    var heroSlides: [HeroSlide] {
        guard let feed else { return [] }
        let albums = feed.topReleases.prefix(4).enumerated().map {
            HeroSlide(item: .release($0.element), eyebrow: $0.offset == 0 ? "N°1 des albums" : "Album du moment")
        }
        let playlists = feed.playlists.prefix(3).map { HeroSlide(item: .playlist($0), eyebrow: "Playlist à la une") }
        var slides: [HeroSlide] = []
        for i in 0..<max(albums.count, playlists.count) {
            if i < albums.count { slides.append(albums[i]) }
            if i < playlists.count { slides.append(playlists[i]) }
        }
        if slides.count < 3 {
            slides += feed.selection.prefix(4).map { HeroSlide(item: .release($0), eyebrow: "Sélection de la rédaction") }
        }
        var seen = Set<String>()
        return slides.filter { seen.insert($0.id).inserted }
    }

    func load(force: Bool = false) async {
        if !force, feed != nil, let loadedAt, Date().timeIntervalSince(loadedAt) < Self.refreshAfter { return }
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
            // Charts move during the day: the one on show is fetched again.
            charts = [:]
            failedCharts = []
            if let genre = selectedGenre { await loadChart(of: genre) }
        } catch {
            if feed == nil { self.error = error.localizedDescription }
        }
    }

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

    /// Artists similar to the ones the library is most about.
    func loadRecommendations(_ library: UserLibrary) async {
        let seeds = Recommender.seeds(library)
        let key = seeds.map(\.id)
        guard key != recommendedKey else { return }
        guard !seeds.isEmpty else { recommended = []; recommendedKey = key; return }
        let related = await withTaskGroup(of: [ArtistSummary].self) { group in
            for seed in seeds { group.addTask { (try? await Catalog.shared.relatedArtists(of: seed.id)) ?? [] } }
            var all: [[ArtistSummary]] = []
            for await list in group { all.append(list) }
            return all
        }
        if Task.isCancelled { return }
        recommended = Recommender.artists(related: related, known: Recommender.known(library))
        recommendedKey = key
    }

    func loadFollowedReleases(_ artists: [FollowedArtist]) async {
        let picked = Array(artists.prefix(Self.followedLimit))
        let key = picked.map(\.id)
        if key == followedKey, let followedAt, Date().timeIntervalSince(followedAt) < Self.refreshAfter { return }
        guard !picked.isEmpty else {
            followedReleases = []
            followedKey = key
            return
        }
        let cutoff = Date().addingTimeInterval(-Self.newWindow)
        var found: [Release] = []
        // A few at a time: stays well under Deezer's quota.
        for chunk in stride(from: 0, to: picked.count, by: 4).map({ Array(picked[$0..<min($0 + 4, picked.count)]) }) {
            await withTaskGroup(of: [Release].self) { group in
                for artist in chunk {
                    group.addTask {
                        let releases = (try? await Catalog.shared.latestReleases(of: ArtistRef(id: artist.id, name: artist.name))) ?? []
                        // Newest first: a prolific artist's run of singles stays short.
                        return Array(releases.filter { ($0.releaseDate ?? .distantPast) >= cutoff }.prefix(Self.perArtist))
                    }
                }
                for await releases in group { found += releases }
            }
            if Task.isCancelled { return }
        }
        var seen = Set<String>()
        followedReleases = found
            .filter { seen.insert($0.id).inserted }
            .sorted { ($0.releaseDate ?? .distantPast) > ($1.releaseDate ?? .distantPast) }
        followedKey = key
        followedAt = Date()
    }
}
