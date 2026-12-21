import EchoKit
import SwiftUI

/// Search: the web's search page (title, Tracks / Albums / Artists tabs,
/// track list and card grids). With no query, every genre to browse.
struct SearchView: View {
    typealias Filter = SearchModel.Filter
    @Environment(PlayerController.self) private var player
    @Bindable var model: SearchModel

    private var query: String { model.query }
    private var results: SearchResults { model.results }
    private var error: String? { model.error }
    private var isSearching: Bool { model.isSearching }
    private var filter: Filter {
        get { model.filter }
        nonmutating set { model.filter = newValue }
    }

    private var hasResults: Bool { !(results.tracks.isEmpty && results.releases.isEmpty && results.artists.isEmpty && model.sets.isEmpty && model.audiomack.isEmpty && model.soundcloud.isEmpty) }

    var body: some View {
        ScrollView {
            // Lazy: the end-of-list spinner loads the next page only once
            // scrolled to.
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if hasResults {
                    filters
                    content
                } else if let error {
                    MonoMessage(symbol: "exclamationmark.triangle", title: "Recherche impossible", message: error)
                        .padding(.top, 60)
                } else if model.searchedQuery == query, !isSearching {
                    MonoMessage(symbol: "magnifyingglass", title: "Aucun résultat",
                                message: "Rien ne correspond à « \(query) ».")
                        .padding(.top, 60)
                } else if query.trimmingCharacters(in: .whitespaces).count >= 2 {
                    // Debounce or request in flight.
                    ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(.top, 120)
                } else {
                    recentSearches
                    BrowseView()
                }
            }
            .padding(.vertical, 16 * Metrics.scale)
        }
        .scrollIndicators(.hidden)
        .background(Mono.background.ignoresSafeArea())
        // Apple TV: the tab names the page; the bar's title would float,
        // faded, over the results.
        .monoNavigationTitle("Rechercher")
        .searchable(text: $model.query, placement: Self.fieldPlacement, prompt: "Artistes, albums, titres")
        #if os(iOS)
        // Names, not sentences: « stromae » stays as typed, in the field
        // and in the recent searches.
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        #endif
        .onSubmit(of: .search) { if hasResults || isSearching { model.remember(query) } }
        // Opened or played from the results: the search led somewhere.
        .onChange(of: model.path.count) { old, new in
            if new > old, let q = model.searchedQuery, q == query, hasResults { model.remember(q) }
        }
        .onChange(of: player.current?.id) { _, id in
            guard let id, let q = model.searchedQuery, q == query else { return }
            if results.tracks.contains(where: { $0.id == id })
                || model.sets.contains(where: { $0.track.id == id })
                || model.audiomack.contains(where: { $0.track.id == id })
                || model.soundcloud.contains(where: { $0.track.id == id }) {
                model.remember(q)
            }
        }
        .task(id: query) { await search() }
        .navigationDestination(for: Release.self) { ReleaseView(releaseId: $0.id, preview: $0) }
        .navigationDestination(for: ArtistLink.self) { ArtistView(artistId: $0.id) }
        .navigationDestination(for: DiscographyLink.self) { DiscographyView(artist: $0.artist, filter: $0.filter) }
        .navigationDestination(for: Genre.self) { GenreView(genre: $0) }
        .navigationDestination(for: CatalogPlaylist.self) { CatalogPlaylistView(playlist: $0) }
        .alert("Lien introuvable", isPresented: Binding(get: { model.linkError != nil }, set: { if !$0 { model.linkError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.linkError ?? "")
        }
    }

    #if os(iOS)
    /// iPad: the field always shown at the top of the page; in the toolbar
    /// it was only a magnifier to tap once more after the Rechercher tab.
    /// iPhone: in the tab bar, as before.
    private static var fieldPlacement: SearchFieldPlacement {
        UIDevice.current.userInterfaceIdiom == .pad ? .navigationBarDrawer(displayMode: .always) : .automatic
    }
    #else
    private static let fieldPlacement = SearchFieldPlacement.automatic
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
                        .accessibilityLabel("Retirer « \(q) »")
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
            Shelf(title: "Audiomack", items: model.audiomack) { song in
                AudiomackCard(song: song, shelf: model.audiomack)
            }
            Shelf(title: "Sets DJ · hearthis.at", items: model.sets) { set in
                SetCard(set: set, shelf: model.sets)
            }
        case .tracks:
            TrackList(tracks: results.tracks, numbered: false)
                .padding(.horizontal, Metrics.pagePadding - 12 * Metrics.scale)
            more(.tracks)
        case .albums:
            grid(minimum: Metrics.cardWidth) {
                ForEach(results.releases) { release in
                    NavigationLink(value: release) { ReleaseCard(release: release) }
                        .buttonStyle(MonoCardButtonStyle())
                }
            }
            more(.releases)
        case .artists:
            grid(minimum: Metrics.artistCardWidth) {
                ForEach(results.artists) { artist in
                    NavigationLink(value: ArtistLink(id: artist.id)) { ArtistCard(name: artist.name, avatarURL: artist.avatarURL, id: artist.id) }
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
            Group {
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

    /// .card-grid: auto-fill columns of fixed-width cards.
    private func grid<Content: View>(minimum: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 16 * Metrics.scale, alignment: .top)],
                  alignment: .leading, spacing: 20 * Metrics.scale, content: content)
            .padding(.horizontal, Metrics.pagePadding)
    }

    private func search() async {
        let q = query
        guard q.trimmingCharacters(in: .whitespaces).count >= 2 else {
            model.results = .empty
            model.sets = []
            model.audiomack = []
            model.soundcloud = []
            model.error = nil
            model.searchedQuery = nil
            return
        }
        // A pasted album, artist or track link opens it.
        if let link = DeepLink(text: q) {
            if case .search = link {} else {
                model.query = ""
                await model.open(link, player: player)
                return
            }
        }
        // Back on the page with the same query: keep what is shown.
        guard q != model.searchedQuery else { return }
        // A new query: the last one's failure no longer stands (the spinner
        // shows instead, then this one's answer).
        model.error = nil
        try? await Task.sleep(nanoseconds: 350_000_000) // debounce
        guard !Task.isCancelled else { return }
        model.isSearching = true
        defer { model.isSearching = false }
        do {
            let r = try await Catalog.shared.search(q)
            guard !Task.isCancelled else { return }
            model.results = r
            model.sets = []
            model.audiomack = []
            model.soundcloud = []
            Task { [model] in
                let songs = await AudiomackSource.shared.search(songs: q)
                if model.searchedQuery == q { model.audiomack = songs }
            }
            Task { [model] in
                let tracks = await SoundCloudSource.shared.search(tracks: q)
                if model.searchedQuery == q { model.soundcloud = tracks }
            }
            // The query names an artist: their sets, not their namesakes'.
            let artist = r.artists.first { TextNormalizer.normalize($0.name) == TextNormalizer.normalize(q) }
            Task { [model] in
                let sets = if let artist { await HearthisSource.shared.sets(of: artist.name) }
                           else { await HearthisSource.shared.search(sets: q) }
                if model.searchedQuery == q { model.sets = sets }
            }
            model.moreFailed = []
            model.error = nil
            model.searchedQuery = q
            model.filter = .all
        } catch {
            if !Task.isCancelled { model.error = error.localizedDescription }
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

    var query = ""
    var results = SearchResults.empty
    /// hearthis.at sets for the query, loaded after the catalog's results.
    var sets: [DJSet] = []
    /// Audiomack songs for the query (with a key), loaded after the catalog's results.
    var audiomack: [AudiomackSong] = []
    /// SoundCloud tracks for the query (setting on), loaded after the catalog's results.
    var soundcloud: [SoundCloudTrack] = []
    var error: String?
    var isSearching = false
    var filter: Filter = .all
    /// The query `results` answer.
    var searchedQuery: String?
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
