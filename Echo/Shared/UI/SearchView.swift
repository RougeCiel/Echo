import EchoKit
import SwiftUI

/// Search: the web's search page (title, Tracks / Albums / Artists tabs,
/// track list and card grids). With no query, every genre to browse.
struct SearchView: View {
    typealias Filter = SearchModel.Filter
    @Environment(PlayerController.self) private var player
    @Bindable var model: SearchModel
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The page's width: the result grids' columns follow it.
    @State private var pageWidth: CGFloat = 0
    #endif

    static let fieldPrompt = "Artistes, albums, titres"

    private var query: String {
        _ = model.writes
        return model.query
    }
    private var results: SearchResults { model.results }
    private var error: String? { model.error }
    private var isSearching: Bool { model.isSearching }
    private var filter: Filter {
        get { model.filter }
        nonmutating set { model.filter = newValue }
    }

    private var hasResults: Bool { !(results.tracks.isEmpty && results.releases.isEmpty && results.artists.isEmpty && model.sets.isEmpty && model.youtubeSets.isEmpty && model.soundcloud.isEmpty) }

    var body: some View {
        ScrollView {
            // Not lazy: the lists inside are, and one lazy stack in another
            // measured itself without end once « Titres » was scrolled.
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if hasResults {
                    filters
                    content
                } else if let error {
                    MonoMessage(symbol: "wifi.exclamationmark", title: "Recherche impossible", message: error,
                                retry: { model.search() })
                        .padding(.top, 60)
                } else if model.searchedQuery == query, !isSearching {
                    MonoMessage(symbol: "magnifyingglass", title: "Aucun résultat",
                                message: "Rien ne correspond à « \(query) ».")
                        .padding(.top, 60)
                } else if query.trimmingCharacters(in: .whitespaces).count >= 2 {
                    // Debounce or request in flight.
                    SearchProgress(query: query).padding(.top, 120)
                } else {
                    recentSearches
                    BrowseView()
                }
            }
            .padding(.vertical, 16 * Metrics.scale)
        }
        .scrollIndicators(.hidden)
        .background(Mono.background.ignoresSafeArea())
        #if os(iOS)
        .modifier(HardTopEdge(active: UIDevice.current.userInterfaceIdiom == .pad))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        // The active field hides the navigation bar, and its edge effect
        // with it: the results ran behind the clock at full strength.
        .overlay(alignment: .top) {
            // Not on iPad, where the bar stays: this covered its title.
            if model.fieldActive, UIDevice.current.userInterfaceIdiom == .phone {
                Color.clear
                    .frame(height: 0)
                    .frame(maxWidth: .infinity)
                    .background(Mono.background.opacity(0.92), ignoresSafeAreaEdges: .top)
                    .allowsHitTesting(false)
            }
        }
        #endif
        .macPlayerBar()
        // Apple TV: the tab names the page; the bar's title would float,
        // faded, over the results.
        .monoNavigationTitle("Rechercher")
        .sectionTitleDisplay()
        #if os(iOS)
        // Bound so that tapping the Rechercher tab opens the field with its
        // keyboard (PhoneRoot), as in Apple Music.
        .searchable(text: $model.fieldText, isPresented: $model.fieldActive, placement: Self.fieldPlacement,
                    prompt: Self.fieldPrompt)
        .keepsTabsWhileSearching()
        #else
        .searchable(text: $model.fieldText, prompt: Self.fieldPrompt)
        #endif
        #if os(iOS)
        // Names, not sentences: « stromae » stays as typed, in the field
        // and in the recent searches.
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        #endif
        .onSubmit(of: .search) {
            // Still searching: kept once something is found (`search`).
            if model.searchedQuery == query {
                if hasResults { model.remember(query) }
            } else {
                model.submittedQuery = query
            }
        }
        // Opened or played from the results: the search led somewhere.
        .onChange(of: model.path.count) { old, new in
            if new > old, let q = model.searchedQuery, q == query, hasResults { model.remember(q) }
        }
        .onChange(of: player.current?.id) { _, id in
            guard let id, let q = model.searchedQuery, q == query else { return }
            if results.tracks.contains(where: { $0.id == id })
                || model.sets.contains(where: { $0.track.id == id })
                || model.youtubeSets.contains(where: { $0.track.id == id })
                || model.soundcloud.contains(where: { $0.track.id == id }) {
                model.remember(q)
            }
        }
        // By id: a link opened over a page of the same kind replaces it.
        .navigationDestination(for: Release.self) { ReleaseView(releaseId: $0.id, preview: $0).id($0.id).macPlayerBar() }
        .navigationDestination(for: ArtistLink.self) { ArtistView(artistId: $0.id).id($0.id).macPlayerBar() }
        .navigationDestination(for: DiscographyLink.self) { DiscographyView(artist: $0.artist, filter: $0.filter).macPlayerBar() }
        .navigationDestination(for: Genre.self) { GenreView(genre: $0).macPlayerBar() }
        .navigationDestination(for: CatalogPlaylist.self) { CatalogPlaylistView(playlist: $0).id($0.id).macPlayerBar() }
        .alert("Lien introuvable", isPresented: Binding(get: { model.linkError != nil }, set: { if !$0 { model.linkError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.linkError ?? "")
        }
    }

    #if os(iOS)
    /// iPad: always shown, across the page under the title. Left to itself
    /// the field shrinks to a second magnifier beside the tabs, and the text
    /// searched shows nowhere. On iPhone the search tab places it.
    private static var fieldPlacement: SearchFieldPlacement {
        UIDevice.current.userInterfaceIdiom == .pad ? .navigationBarDrawer(displayMode: .always) : .automatic
    }
    #endif

    // MARK: Recent searches

    @ViewBuilder
    private var recentSearches: some View {
        let queries = Array(model.recent.queries.prefix(8))
        if !queries.isEmpty {
            VStack(alignment: .leading, spacing: 4 * Metrics.scale) {
                SectionHeader(title: "Recherches récentes") {
                    Button("Effacer") { withAnimation { model.clearRecent() } }
                        .font(MonoFont.secondary.weight(.semibold))
                        .monoInlineActionStyle()
                        .accessibilityLabel("Effacer les recherches récentes")
                }
                .padding(.horizontal, 12 * Metrics.scale)
                ForEach(queries, id: \.self) { q in
                    HStack(spacing: 4) {
                        Button { model.query = q } label: {
                            HStack(spacing: 12 * Metrics.scale) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .monoMutedLinkForeground()
                                    .accessibilityHidden(true)
                                Text(q).monoLinkForeground(Mono.foreground).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12 * Metrics.scale)
                            .padding(.vertical, 10 * Metrics.scale)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(MonoRowButtonStyle())
                        .accessibilityHint("Relance cette recherche")
                        #if os(tvOS)
                        // A cross would be a second, tiny focus target on a TV: a long press
                        // removes the search instead.
                        .contextMenu {
                            Button(role: .destructive) { withAnimation { model.forget(q) } } label: {
                                Label("Retirer des recherches récentes", systemImage: "xmark")
                            }
                        }
                        #endif
                        #if !os(tvOS)
                        Button { withAnimation { model.forget(q) } } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Mono.mutedForeground)
                                .frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .monoIconLabel("Retirer « \(q) »")
                        #endif
                    }
                }
            }
            .padding(.horizontal, Metrics.pagePadding - 12 * Metrics.scale)
        }
    }

    // MARK: Results

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8 * Metrics.scale) {
                ForEach(availableFilters) { f in
                    Button(f.rawValue) { withAnimation(.easeInOut(duration: 0.2)) { filter = f } }
                        .buttonStyle(MonoPillButtonStyle(selected: filter == f))
                        .accessibilityAddTraits(filter == f ? .isSelected : [])
                }
            }
            .padding(.horizontal, Metrics.pagePadding)
            .padding(.vertical, 8 * Metrics.scale)
        }
        #if os(tvOS)
        .scrollClipDisabled()
        #endif
    }

    private var availableFilters: [Filter] {
        [.all] + [(Filter.tracks, results.tracks.isEmpty), (.albums, results.releases.isEmpty), (.artists, results.artists.isEmpty)]
            .filter { !$0.1 }.map(\.0)
    }

    @ViewBuilder
    private var content: some View {
        switch availableFilters.contains(filter) ? filter : .all {
        case .all:
            if let named = namedArtist {
                artistsShelf(named)
            }
            if !results.tracks.isEmpty {
                VStack(alignment: .leading, spacing: 10 * Metrics.scale) {
                    SectionHeader(title: "Titres") {
                        if results.tracks.count > 5 {
                            Button("Tout afficher") { withAnimation { filter = .tracks } }
                                .font(MonoFont.secondary.weight(.semibold))
                                .monoInlineActionStyle()
                        }
                    }
                    .padding(.horizontal, 12 * Metrics.scale)
                    TrackList(tracks: Array(results.tracks.prefix(5)), numbered: false)
                }
                .padding(.horizontal, Metrics.pagePadding - 12 * Metrics.scale)
            }
            Shelf(title: "Albums", items: results.releases) { release in
                NavigationLink(value: release) { ReleaseCard(release: release) }
                    .buttonStyle(MonoCardButtonStyle())
            }
            if namedArtist == nil {
                artistsShelf(nil)
            }
            Shelf(title: "SoundCloud", items: model.soundcloud) { item in
                SoundCloudCard(item: item, shelf: model.soundcloud)
            }
            Shelf(title: "Sets et lives · hearthis.at", items: model.sets) { set in
                SetCard(set: set, shelf: model.sets)
            }
            Shelf(title: "Sets · YouTube", items: model.youtubeSets) { set in
                SetCard(set: set, shelf: model.youtubeSets)
            }
        case .tracks:
            TrackList(tracks: results.tracks, numbered: false)
                .padding(.horizontal, Metrics.pagePadding - 12 * Metrics.scale)
            more(.tracks)
        case .albums:
            grid(minimum: Metrics.cardWidth) { width in
                ForEach(results.releases) { release in
                    NavigationLink(value: release) { ReleaseCard(release: release, width: width) }
                        .buttonStyle(MonoCardButtonStyle())
                }
            }
            more(.releases)
        case .artists:
            grid(minimum: Metrics.artistCardWidth) { width in
                ForEach(results.artists) { artist in
                    NavigationLink(value: ArtistLink(id: artist.id)) {
                        ArtistCard(name: artist.name, avatarURL: artist.avatarURL, id: artist.id, width: width)
                    }
                        .buttonStyle(MonoCardButtonStyle())
                }
            }
            more(.artists)
        }
    }

    /// The artist the query names (« daft punk »), if one of the results:
    /// the listener most likely wants them, not their tracks' namesakes.
    private var namedArtist: ArtistSummary? {
        let wanted = TextNormalizer.normalize(query)
        guard !wanted.isEmpty else { return nil }
        return results.artists.first { TextNormalizer.normalize($0.name) == wanted }
    }

    /// The Artistes shelf; above the tracks, the artist named first.
    private func artistsShelf(_ named: ArtistSummary?) -> some View {
        let artists = named.map { n in [n] + results.artists.filter { $0.id != n.id } } ?? results.artists
        return Shelf(title: "Artistes", items: artists) { artist in
            NavigationLink(value: ArtistLink(id: artist.id)) { ArtistCard(name: artist.name, avatarURL: artist.avatarURL, id: artist.id) }
                .buttonStyle(MonoCardButtonStyle())
        }
    }

    /// The end of a list with more pages: loads the next one when it shows.
    @ViewBuilder
    private func more(_ kind: SearchKind) -> some View {
        if results.hasMore(kind) {
            // Lazy: shows, and so loads, only once scrolled to.
            LazyVStack {
                if model.moreFailed.contains(kind) {
                    Button("Réessayer") { Task { await model.loadMore(kind) } }
                        .buttonStyle(MonoPillButtonStyle(selected: false))
                } else {
                    // New id per page: a page of only duplicates leaves the
                    // spinner on screen, and it must fire again.
                    ProgressView()
                        .id(results.nextOffsets[kind])
                        .onAppear { Task { await model.loadMore(kind) } }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12 * Metrics.scale)
        }
    }

    /// .card-grid: as many columns as fit, each card given its width. On iOS
    /// the library grids' columns, which the cards fill: narrower than their
    /// column, they sat inset from the page's margins.
    private func grid<Content: View>(minimum: CGFloat, @ViewBuilder content: (CGFloat) -> Content) -> some View {
        #if os(iOS)
        let width = max(0, pageWidth - 2 * Metrics.pagePadding)
        let count = LibraryGridColumns.count(width: width, compact: sizeClass == .compact)
        let card = LibraryGridColumns.cardWidth(width: width, count: count)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: LibraryGridColumns.spacing, alignment: .top), count: count),
                         alignment: .leading, spacing: 20 * Metrics.scale) { content(card) }
            .padding(.horizontal, Metrics.pagePadding)
        #else
        #if os(macOS)
        let alignment = Alignment.topLeading
        #else
        let alignment = Alignment.top
        #endif
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 16 * Metrics.scale, alignment: alignment)],
                         alignment: .leading, spacing: 20 * Metrics.scale) { content(minimum) }
            .padding(.horizontal, Metrics.pagePadding)
        #endif
    }
}

/// Waiting for the results; after a few seconds, a line says that the search
/// is still going.
private struct SearchProgress: View {
    let query: String
    @State private var slow = false

    var body: some View {
        VStack(spacing: 14 * Metrics.scale) {
            ProgressView().controlSize(.large)
            if slow {
                Text("La recherche prend plus de temps que prévu…")
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Metrics.pagePadding)
        .task(id: query) {
            slow = false
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { withAnimation { slow = true } }
        }
    }
}

/// The search page's state, held by the root so that it survives a trip to
/// another section (the Mac sidebar rebuilds the page).
@MainActor
@Observable
final class SearchModel {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "Tout", tracks = "Titres", albums = "Albums", artists = "Artistes"
        var id: Self { self }
    }

    var query = "" {
        didSet { if query != oldValue { search() } }
    }
    /// `query`, as the search field writes it (see `SearchText`).
    var fieldText: String {
        get { query }
        set {
            guard newValue != query else { return }
            query = newValue
            DispatchQueue.main.async { self.writes &+= 1 }
        }
    }
    private(set) var writes = 0
    /// The search field is active, keyboard up (iOS: set when the
    /// Rechercher tab is chosen).
    var fieldActive = false
    var results = SearchResults.empty
    /// hearthis.at sets for the query, loaded after the catalog's results.
    var sets: [DJSet] = []
    /// YouTube sets (videos of 20 min to 6 h) for the query (YouTube on), loaded after the catalog's results.
    var youtubeSets: [YouTubeSet] = []
    /// SoundCloud tracks for the query (setting on), loaded after the catalog's results.
    var soundcloud: [SoundCloudTrack] = []
    var error: String?
    var isSearching = false
    var filter: Filter = .all
    /// The query `results` answer.
    var searchedQuery: String?
    /// A query submitted before its results came: remembered if there are some.
    var submittedQuery: String?
    /// The search stack's pages (opened links push here).
    var path = NavigationPath()
    /// A link that led nowhere.
    var linkError: String?
    /// Lists whose next page is loading, or failed to.
    private var loadingMore: Set<SearchKind> = []
    var moreFailed: Set<SearchKind> = []
    /// The latest searches the listener acted on, kept on the device.
    private(set) var recent: SearchHistory = SearchModel.loadRecent()

    private static let recentKey = "search.recent"

    private static func loadRecent() -> SearchHistory {
        guard let data = UserDefaults.standard.data(forKey: recentKey),
              let history = try? JSONDecoder().decode(SearchHistory.self, from: data) else { return SearchHistory() }
        return history
    }

    private func saveRecent() {
        UserDefaults.standard.set(try? JSONEncoder().encode(recent), forKey: Self.recentKey)
    }

    /// Keeps the query searched, once something came of it.
    func remember(_ query: String) {
        recent.record(query)
        saveRecent()
    }

    func forget(_ query: String) {
        recent.remove(query)
        saveRecent()
    }

    func clearRecent() {
        recent.clear()
        saveRecent()
    }

    @ObservationIgnored private var searching: Task<Void, Never>?

    /// Searches for the query as it stands. Started by the query itself, not
    /// by the page: typed while the page was drawn, the last letter never
    /// restarted the page's task, and its spinner stayed.
    func search() {
        searching?.cancel()
        isSearching = false
        searching = Task { await search(query) }
    }

    private func search(_ q: String) async {
        guard q.trimmingCharacters(in: .whitespaces).count >= 2 else {
            results = .empty
            sets = []
            youtubeSets = []
            soundcloud = []
            error = nil
            searchedQuery = nil
            return
        }
        // A pasted album, artist or track link opens it.
        if let link = DeepLink(text: q) {
            if case .search = link {} else {
                // Its own task: emptying the field cancels this one.
                Task { await open(link, player: .shared) }
                query = ""
                return
            }
        }
        // Back on the page with the same query: keep what is shown.
        guard q != searchedQuery else { return }
        // A new query: the last one's failure no longer stands (the spinner
        // shows instead, then this one's answer).
        error = nil
        try? await Task.sleep(nanoseconds: 350_000_000) // debounce
        guard !Task.isCancelled else { return }
        isSearching = true
        // Unless a newer search is under way.
        defer { if !Task.isCancelled { isSearching = false } }
        do {
            let r = try await Catalog.shared.search(q)
            guard !Task.isCancelled, q == query else { return }
            results = r
            sets = []
            youtubeSets = []
            soundcloud = []
            Task {
                let tracks = await SoundCloudSource.shared.search(tracks: q)
                if searchedQuery == q { soundcloud = tracks }
            }
            // The query names an artist: their sets, not their namesakes'.
            let artist = r.artists.first { TextNormalizer.normalize($0.name) == TextNormalizer.normalize(q) }
            Task {
                let found = if let artist { await HearthisSource.shared.sets(of: artist.name) }
                           else { await HearthisSource.shared.search(sets: q) }
                if searchedQuery == q { sets = found }
            }
            if SourceSettings.shared.youtubeFallback {
                Task {
                    let found = await YouTubeSource.shared.searchSets(q)
                    if searchedQuery == q { youtubeSets = found }
                }
            }
            moreFailed = []
            error = nil
            searchedQuery = q
            filter = .all
            if submittedQuery == q, !(r.tracks.isEmpty && r.releases.isEmpty && r.artists.isEmpty) { remember(q) }
            submittedQuery = nil
        } catch {
            guard !Task.isCancelled, q == query else { return }
            // Not the last query's results under this one, and « Réessayer » retries.
            results = .empty
            sets = []
            youtubeSets = []
            soundcloud = []
            searchedQuery = nil
            self.error = error.localizedDescription
        }
    }

    /// Appends the next page of one list of results.
    func loadMore(_ kind: SearchKind) async {
        guard let q = searchedQuery, let offset = results.nextOffsets[kind], !loadingMore.contains(kind) else { return }
        loadingMore.insert(kind)
        moreFailed.remove(kind)
        defer { loadingMore.remove(kind) }
        do {
            let page = try await Catalog.shared.searchPage(q, kind: kind, offset: offset)
            // A new search started meanwhile.
            guard searchedQuery == q, results.nextOffsets[kind] == offset else { return }
            results = results.appending(page, of: kind)
        } catch {
            if searchedQuery == q { moreFailed.insert(kind) }
        }
    }

    /// Opens a link on top of the search page; a track also starts playing.
    func open(_ link: DeepLink, player: PlayerController) async {
        linkError = nil
        do {
            switch link {
            case .search(let q):
                path = NavigationPath()
                query = q
            case .artist(let id):
                path = NavigationPath()
                path.append(ArtistLink(id: id))
            case .album(let id):
                let release = try await Catalog.shared.release(id: id)
                path = NavigationPath()
                path.append(release)
            case .playlist(let id):
                let playlist = try await Catalog.shared.playlist(id: id)
                path = NavigationPath()
                path.append(playlist)
            case .track(let id):
                guard let track = try await Catalog.shared.track(id: id) else { throw CatalogError.decoding("track") }
                player.play([track])
                if let releaseId = track.releaseId, let release = try? await Catalog.shared.release(id: releaseId) {
                    path = NavigationPath()
                    path.append(release)
                }
            }
        } catch {
            linkError = "Ce lien ne mène à rien dans le catalogue."
        }
    }
}
