import EchoKit
import SwiftUI

/// The Accueil tab, in the manner of Apple Music and Spotify, made for the
/// listener (`TasteStore`): what was played last as quick tiles, the hero
/// (their artists' new releases, the top of their genre, then the albums and
/// playlists of the moment), the mixes Echo made for them (« Faits pour
/// vous »), their mixes, new releases, the charts per genre
/// (theirs first), what they play on repeat, artists like theirs, the chart,
/// songs to rediscover, then the catalog's shelves. With nothing to go on yet,
/// an invitation to pick genres and artists, and the catalog's page.
struct HomeView: View {
    @Environment(PlayerController.self) private var player
    @State private var model = HomeModel.shared
    @State private var store = LibraryStore.shared
    @State private var taste = TasteStore.shared
    @State private var mixStore = MixStore.shared
    /// Today, for the mixes: Home may stay open past midnight, or come back
    /// from the background the next morning with nothing else to redraw it.
    @State private var today = PersonalMix.period(.onRepeat, now: Date(), calendar: .current)
    @Environment(\.scenePhase) private var scenePhase
    @State private var heroSlide: HeroSlide.ID?

    /// Quick picks, albums of the moment, songs to rediscover (cached).
    private var shelves: HomeModel.LibraryShelves { model.libraryShelves(store.library) }

    private var heroArtwork: URL? {
        let slides = model.heroSlides
        return (slides.first { $0.id == heroSlide } ?? slides.first)?.artworkURL
    }

    /// What the artists of the new releases depend on (`ReleaseArtists`);
    /// nil until the similar ones were looked for.
    private var newReleasesKey: [String]? {
        guard model.recommendationsLoaded else { return nil }
        return recommendationKey + model.related.keys.sorted() + taste.namedRelated.keys.sorted()
    }

    /// What the recommendations depend on: the top artists, the hidden ones
    /// and the size of the library (what is "known").
    private var recommendationKey: [String] {
        taste.profile.topArtists(8).map(\.id) + taste.settings.hiddenArtists.map(\.id)
            + [String(store.library.history.count), String(store.library.likedTracks.count), String(store.library.followedArtists.count)]
    }

    /// The made-for-you mixes are made again each day, and Nouveautés once
    /// Home's new releases are known (`MixStore.refresh` skips what is up to date).
    private var mixRefreshKey: String {
        let releases = model.newReleasesLoaded ? model.newReleases.prefix(12).map(\.id).joined(separator: ",")
            : model.newReleasesFailed ? "unreachable" : "…"
        // After a listening session, or an import.
        return today + "|" + releases + (mixStore.hasOutdated ? "|outdated" : "")
    }

    /// Home's own first loads are done once its new releases are in (or out
    /// of reach): until then the mixes made from the catalog wait, so that
    /// both do not go over Deezer's quota together.
    private var homeSettled: Bool { model.newReleasesLoaded || model.newReleasesFailed }

    var body: some View {
        let profile = taste.profile
        let quickPicks = shelves.quickPicks
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                HomeGreeting()
                if taste.invitesSetup {
                    TasteSetupCard()
                        .padding(.horizontal, Metrics.pagePadding)
                }
                if quickPicks.count >= 2 {
                    QuickPicksGrid(tracks: quickPicks)
                }
                RecapCard()
                if let feed = model.feed {
                    if !model.heroSlides.isEmpty {
                        HeroCarousel(slides: model.heroSlides, current: $heroSlide)
                    }
                    ForYouShelf()
                    YourPlaylistsShelf()
                    mixesShelf
                    Shelf(title: "Nouveautés pour vous", items: model.newReleases) { release in
                        NavigationLink(value: release) { ReleaseCard(release: release) }
                            .buttonStyle(MonoTileButtonStyle())
                    }
                    GenreChartSection(model: model)
                    personalShelves(profile)
                    topChart(feed.topTracks)
                    rediscover
                    catalogShelves(feed)
                } else if let error = model.error {
                    // Offline, the mixes already made stay at hand: En boucle
                    // and Favoris need no network, nor do the playlists.
                    ForYouShelf()
                    YourPlaylistsShelf()
                    VStack(spacing: 14 * Metrics.scale) {
                        MonoMessage(symbol: "wifi.exclamationmark", title: "Catalogue indisponible", message: error)
                        Button("Réessayer") { Task { await model.load(force: true) } }
                            .monoSecondaryButtonStyle()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                } else {
                    #if os(tvOS)
                    ForYouShelf()
                    HomeSkeleton()
                    #else
                    // The hero's place first, where the hero comes in: the
                    // page does not jump when the feed arrives.
                    HomeSkeleton(part: .hero)
                    ForYouShelf()
                    HomeSkeleton(part: .shelves)
                    #endif
                }
                #if os(tvOS)
                // The other platforms open « Vos goûts » from the title bar,
                // which Apple TV does not show.
                TasteEntry()
                #endif
            }
            #if os(macOS)
            .padding(.top, 16)
            #else
            .padding(.top, 4 * Metrics.scale)
            #endif
            .padding(.bottom, 32 * Metrics.scale)
            #if os(tvOS)
            // The TV's safe margins, inside the page: its colour reaches the edges.
            .padding(.horizontal, 80)
            #endif
            // Behind the content, reaching up under the title bar: it
            // scrolls away with the top of the page.
            .background(alignment: .top) {
                HomeBackdrop(url: heroArtwork)
                    .frame(height: 1000 * Metrics.scale)
                    .offset(y: -360 * Metrics.scale)
                    .allowsHitTesting(false)
                    #if !os(tvOS)
                    // To the screen's edges (an iPhone in landscape), not the safe area's.
                    .ignoresSafeArea(.container, edges: .horizontal)
                    #endif
            }
        }
        .scrollIndicators(.hidden)
        #if os(tvOS)
        .ignoresSafeArea(.container, edges: .horizontal)
        #endif
        .background(Mono.background.ignoresSafeArea())
        .macPlayerBar()
        .modifier(HomeTitle())
        .modifier(HomeTopEdge())
        #if !os(tvOS)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink(value: TasteRoute.profile) {
                    Image(systemName: "person.crop.circle")
                }
                .accessibilityLabel("Vos goûts")
                .help("Vos goûts")
            }
        }
        #endif
        #if os(iOS)
        .refreshable { await model.load(force: true) }
        #endif
        .onChange(of: profile, initial: true) { _, new in model.profile = new }
        .task { await model.load() }
        .task(id: recommendationKey) {
            let library = store.library
            let known = Recommender.known(library).union(taste.settings.hiddenArtists.map(\.id)).union(taste.namedRelated.keys)
            let pictures = Dictionary(library.followedArtists.compactMap { f in f.item.avatarURL.map { (f.item.id, $0) } }) { a, _ in a }
            // As many as Découvertes starts from (`MixEngine.plan`).
            await model.loadRecommendations(seeds: profile.topArtists(8), known: known, pictures: pictures)
        }
        .task(id: newReleasesKey) {
            guard model.recommendationsLoaded else { return }
            // The artists of these months, then similar ones.
            await model.loadNewReleases(of: ReleaseArtists.pick(
                store.library, stats: StatsStore.shared.stats, settings: taste.settings,
                profile: taste.profile,
                related: model.related.merging(taste.namedRelated) { a, _ in a }, named: taste.named))
        }
        .task(id: [String(store.library.history.count)] + profile.topArtists(8).map(\.id)) {
            await taste.learnNames()
            await taste.learnGenres()
        }
        .task(id: model.favoriteGenre?.id) {
            if let genre = model.favoriteGenre { await model.loadChart(of: genre) }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .active { noteDay() } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in noteDay() }
        .task(id: mixRefreshKey) {
            await MixStore.shared.refresh(catalog: homeSettled)
        }
        .navigationDestination(for: Release.self) { ReleaseView(releaseId: $0.id, preview: $0).macPlayerBar() }
        .navigationDestination(for: ArtistLink.self) { ArtistView(artistId: $0.id).macPlayerBar() }
        .navigationDestination(for: DiscographyLink.self) { DiscographyView(artist: $0.artist, filter: $0.filter).macPlayerBar() }
        .navigationDestination(for: Genre.self) { GenreView(genre: $0).macPlayerBar() }
        .navigationDestination(for: CatalogPlaylist.self) { CatalogPlaylistView(playlist: $0).macPlayerBar() }
        .navigationDestination(for: TasteRoute.self) { _ in TasteView(opensArtists: false).macPlayerBar() }
        .navigationDestination(for: RecapRoute.self) { _ in RecapView().macPlayerBar() }
        .navigationDestination(for: LibraryRoute.self) { LibraryDestination(route: $0).macPlayerBar() }
        .navigationDestination(for: MixRoute.self) { route in
            switch route {
            case .personal(let kind): MixView(content: .personal(kind)).macPlayerBar()
            }
        }
    }

    private func noteDay() { today = PersonalMix.period(.onRepeat, now: Date(), calendar: .current) }

    // MARK: Made for the listener

    @ViewBuilder
    private var mixesShelf: some View {
        // Favoris, once ready, says more than the liked tracks shuffled.
        let mixes = model.mixes(library: store.library, hasFavorites: mixStore.ready(.favorites) != nil,
                                hasDiscoveries: mixStore.ready(.discover) != nil)
        Shelf(title: "Vos mix", items: mixes) { mix in
            MixCard(mix: mix) { Task { await model.play(mix, with: player) } }
                .contextMenu {
                    if let artist = mix.artist {
                        Button { taste.hide(artist) } label: {
                            Label("Ne plus recommander \(artist.name)", systemImage: "hand.thumbsdown")
                        }
                    }
                }
        }
    }

    @ViewBuilder
    private func personalShelves(_ profile: TasteProfile) -> some View {
        // « En boucle » is the name of a mix now (« Faits pour vous »).
        Shelf(title: "Vos albums du moment", items: shelves.heavyRotation) { release in
            NavigationLink(value: release) { ReleaseCard(release: release) }
                .buttonStyle(MonoTileButtonStyle())
        }
        let hidden = Set(taste.settings.hiddenArtists.map(\.id))
        let seed = profile.topArtists(3).first { !(model.related[$0.id] ?? []).isEmpty }
        let related = seed.map { (model.related[$0.id] ?? []).filter { !hidden.contains($0.id) } } ?? []
        if let seed {
            Shelf(title: "Parce que vous écoutez \(seed.name)", items: related) { artist in
                artistCard(artist)
            }
        }
        // Not the artists the shelf above just showed.
        let shown = Set(related.map(\.id))
        Shelf(title: "Artistes à découvrir", items: model.recommended.filter { !shown.contains($0.id) }) { artist in
            artistCard(artist)
        }
    }

    private func artistCard(_ artist: ArtistSummary) -> some View {
        NavigationLink(value: ArtistLink(id: artist.id)) { PosterCard(artist: artist) }
            .buttonStyle(MonoTileButtonStyle())
            .contextMenu {
                Button { taste.hide(ArtistRef(id: artist.id, name: artist.name)) } label: {
                    Label("Ne plus recommander", systemImage: "hand.thumbsdown")
                }
            }
    }

    @ViewBuilder
    private var rediscover: some View {
        let tracks = shelves.rediscover
        if tracks.count >= 4 {
            VStack(alignment: .leading, spacing: 10 * Metrics.scale) {
                VStack(alignment: .leading, spacing: 2 * Metrics.scale) {
                    SectionHeader("À redécouvrir")
                    Text("Des titres que vous aimiez, pas écoutés depuis un moment")
                        .font(MonoFont.secondary)
                        .foregroundStyle(Mono.mutedForeground)
                }
                .padding(.horizontal, Metrics.pagePadding)
                RankedTrackColumns(tracks: tracks, ranked: false)
            }
        }
    }

    // MARK: Catalog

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

    /// The catalog's shelves; albums and playlists of the favourite genre
    /// when its chart is in.
    @ViewBuilder
    private func catalogShelves(_ feed: HomeFeed) -> some View {
        let favorite = model.favoriteChart
        let albums = favorite.map { $0.feed.releases }.flatMap { $0.isEmpty ? nil : $0 }
        Shelf(title: albums != nil ? "Albums populaires · \(favorite!.genre.name)" : "Albums populaires",
              items: albums ?? feed.topReleases) { release in
            NavigationLink(value: release) { ReleaseCard(release: release, width: HomeMetrics.largePoster) }
                .buttonStyle(MonoTileButtonStyle())
        }
        let playlists = favorite.map { $0.feed.playlists }.flatMap { $0.isEmpty ? nil : $0 }
        Shelf(title: playlists != nil ? "Playlists · \(favorite!.genre.name)" : "Playlists du moment",
              items: playlists ?? feed.playlists) { playlist in
            NavigationLink(value: playlist) { PosterCard(playlist: playlist) }
                .buttonStyle(MonoTileButtonStyle())
        }
        Shelf(title: "Sélection de la rédaction", items: feed.selection) { release in
            NavigationLink(value: release) { ReleaseCard(release: release) }
                .buttonStyle(MonoTileButtonStyle())
        }
        Shelf(title: "Artistes populaires", items: feed.topArtists) { artist in
            NavigationLink(value: ArtistLink(id: artist.id)) {
                ArtistCard(name: artist.name, avatarURL: artist.avatarURL, id: artist.id, width: HomeMetrics.poster)
            }
                .buttonStyle(MonoTileButtonStyle())
        }
        Shelf(title: "Sets du moment · hearthis.at", items: model.sets) { set in
            SetCard(set: set, shelf: model.sets)
        }
        Shelf(title: "Explorer par genre", items: model.chartGenres) { genre in
            NavigationLink(value: genre) { GenreTile(genre: genre).frame(width: HomeMetrics.genreTile) }
                .buttonStyle(MonoTileButtonStyle())
        }
    }
}

#if os(tvOS)
/// The way to « Vos goûts » at the end of the page (Apple TV).
private struct TasteEntry: View {
    var body: some View {
        HStack(spacing: 24 * Metrics.scale) {
            VStack(alignment: .leading, spacing: 4 * Metrics.scale) {
                Text("Vos goûts")
                    .font(MonoFont.body.weight(.bold))
                    .foregroundStyle(Mono.foreground)
                Text("Les genres et les artistes d'après lesquels Echo fait cet accueil.")
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
            }
            Spacer(minLength: 0)
            NavigationLink(value: TasteRoute.profile) {
                Label("Modifier vos goûts", systemImage: "person.crop.circle")
            }
            .monoSecondaryButtonStyle()
        }
        .padding(.horizontal, Metrics.pagePadding)
        .focusSection()
    }
}
#endif

/// Home's name in the bar, with "Bonsoir" and the date under it on the Mac.
/// Elsewhere the greeting is in the page, where it has one (`HomeGreeting`).
private struct HomeTitle: ViewModifier {
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        // Tabs at the top: they name the page, and the greeting is its title.
        // The system's large title did not come back after a pushed page.
        let tabsAtTop = tabsAtTop(sizeClass)
        // On iPhone, on the row of « Vos goûts » (see `sectionTitleDisplay`).
        content
            .navigationTitle(tabsAtTop ? "" : "Accueil")
            .sectionTitleDisplay()
        #elseif os(macOS)
        content.navigationTitle("Accueil").navigationSubtitle(HomeGreeting.line(Date()))
        #else
        content
        #endif
    }
}

/// iPad, iOS 26: covers and buttons scrolled under the clock and the tabs stop
/// on a firm edge. Not at the top of the page, whose colour runs up there.
private struct HomeTopEdge: ViewModifier {
    #if os(iOS)
    @State private var scrolled = false
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *), UIDevice.current.userInterfaceIdiom == .pad {
            content
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 40 } action: { scrolled = $1 }
                .scrollEdgeEffectStyle(scrolled ? .hard : nil, for: .top)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// The greeting at the top of the page, where the title bar has no subtitle.
struct HomeGreeting: View {
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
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
        if #available(iOS 26.0, *) { return tabsAtTop(sizeClass) }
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
