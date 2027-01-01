import EchoKit
import SwiftUI

/// The pages of the Bibliothèque tab.
enum LibraryRoute: Hashable {
    case liked, history, downloads, recap
    /// Every playlist (Home's « Vos playlists »).
    case playlists
    case playlist(UUID)
    case folder(UUID)
    #if os(tvOS)
    /// The library search, on a page of its own (`LibrarySearchPage`).
    case search
    #endif
}

/// A Bibliothèque page, wherever it is opened from (the tab, Home).
struct LibraryDestination: View {
    let route: LibraryRoute

    var body: some View {
        switch route {
        case .liked: LikedTracksView()
        case .history: HistoryView()
        case .downloads: DownloadsView()
        case .recap: RecapView()
        case .playlists: LibraryPlaylistsPage()
        case .playlist(let id): PlaylistView(id: id)
        case .folder(let id): FolderView(id: id)
        #if os(tvOS)
        case .search: LibrarySearchPage()
        #endif
        }
    }
}

/// The Bibliothèque tab, as Home is laid out: chips (Playlists, Albums,
/// Artistes), four tiles (Titres aimés, Téléchargés, Historique, Récap),
/// the playlists as large covers, then what was played last, the albums and
/// the artists. A chip shows one kind alone.
struct LibraryView: View {
    @State private var store = LibraryStore.shared
    @State private var ownPath = NavigationPath()
    /// The root view owns the stack: links from the full player open
    /// on it, and on Apple TV BACK from the tab bar closes the page on top
    /// instead of leaving the app.
    private let outerPath: Binding<NavigationPath>?
    @State private var naming: PlaylistNaming?
    @State private var importer = LibraryImporter.shared
    @SearchText private var query
    @State private var scope: LibraryScope = .all
    @State private var filter: LibraryFilter?
    #if !os(tvOS)
    /// The matches for `searchedQuery`, worked out off the main thread once
    /// typing pauses (`search()`), never in the body: thousands of tracks.
    @State private var results: LibrarySearch.Results?
    /// Bumped when the library changes, to search it again.
    @State private var libraryRevision = 0
    #endif
    @Environment(\.dynamicTypeSize) private var typeSize

    init(path: Binding<NavigationPath>? = nil) {
        outerPath = path
    }

    private var path: Binding<NavigationPath> { outerPath ?? $ownPath }
    private var library: UserLibrary { store.library }
    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationStack(path: path) {
            Group {
                if isSearching {
                    #if os(tvOS)
                    searchList
                    #else
                    // The scopes in the page. `searchScopes` puts them in the
                    // bar: the Mac's window grew, and on iPhone the room they
                    // would take swallowed the touches meant for the chips.
                    VStack(spacing: 0) {
                        scopePills
                        searchList
                    }
                    #endif
                } else {
                    collection
                }
            }
            .background(Mono.background.ignoresSafeArea())
            .macPlayerBar()
            // Apple TV: the tab names the page; the bar's title would float,
            // faded, over the chips and tiles.
            .monoNavigationTitle("Bibliothèque")
            .sectionTitleDisplay()
            // tvOS: a search field and its keyboard above the library would
            // come first, and take the focus; « Rechercher » in the chips
            // opens the search on a page of its own (LibrarySearchPage).
            #if !os(tvOS)
            .modifier(LibrarySearchField(query: $query))
            .task(id: "\(libraryRevision)|\(query)") { await search() }
            .onChange(of: store.library) { if isSearching { libraryRevision += 1 } }
            // The next search starts from everything, not from the scope the
            // last one ended in.
            .onChange(of: isSearching) { _, searching in if !searching { scope = .all } }
            #endif
            .navigationDestination(for: LibraryRoute.self) { LibraryDestination(route: $0).macPlayerBar() }
            .navigationDestination(for: Release.self) { ReleaseView(releaseId: $0.id, preview: $0).macPlayerBar() }
            .navigationDestination(for: ArtistLink.self) { ArtistView(artistId: $0.id).macPlayerBar() }
            .navigationDestination(for: DiscographyLink.self) { DiscographyView(artist: $0.artist, filter: $0.filter).macPlayerBar() }
            .navigationDestination(for: Genre.self) { GenreView(genre: $0).macPlayerBar() }
            .navigationDestination(for: CatalogPlaylist.self) { CatalogPlaylistView(playlist: $0).macPlayerBar() }
            // A playlist made here opens.
            .playlistNaming($naming, showsShortcuts: true) { path.wrappedValue.append(LibraryRoute.playlist($0)) }
            #if !os(tvOS)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { naming = .new(tracks: []) } label: {
                            Label("Nouvelle playlist", systemImage: "plus")
                        }
                        Button { naming = .newFolder } label: {
                            Label("Nouveau dossier", systemImage: "folder.badge.plus")
                        }
                        Button { MixWish.shared.open() } label: {
                            Label("J'ai envie de…", systemImage: "wand.and.stars")
                        }
                        Divider()
                        Button { importer.present() } label: {
                            Label("Importer…", systemImage: "square.and.arrow.down")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .monoIconLabel("Ajouter")
                }
            }
            .sheet(isPresented: $importer.isPresented, onDismiss: {
                importer.reset()
                // « Voir la playlist » after a link import.
                if let id = importer.playlistToOpen {
                    importer.playlistToOpen = nil
                    path.wrappedValue.append(LibraryRoute.playlist(id))
                }
            }) {
                ImportSheet()
            }
            // « Importer » in the playlist editor.
            .onChange(of: store.requestsImport) { _, asked in
                guard asked else { return }
                store.requestsImport = false
                importer.present()
            }
            #endif
        }
    }

    /// The matches for the search.
    private var searchList: some View {
        #if os(tvOS)
        List {
            LibrarySearchResults(results: LibrarySearch.search(query, in: library), scope: $scope)
        }
        #else
        // As Rechercher's results, not a List: on the Mac, made empty then
        // filled with the first matches, it kept rows a line high.
        ScrollViewReader { proxy in
            ScrollView {
                if let results {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        LibrarySearchResults(results: results, scope: $scope)
                    }
                    .padding(.horizontal, Metrics.pagePadding - 12)
                    .padding(.bottom, 16)
                    .id(Self.topID)
                }
            }
            #if os(iOS)
            .scrollDismissesKeyboard(.immediately)
            #endif
            // Another scope starts from its top.
            .onChange(of: scope) { proxy.scrollTo(Self.topID, anchor: .top) }
        }
        #endif
    }

    #if !os(tvOS)
    /// What the search looks in, above its matches.
    private var scopePills: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LibraryScope.allCases) { s in
                        Button(s.rawValue) { scope = s }
                            .buttonStyle(MonoPillButtonStyle(selected: scope == s))
                            .accessibilityAddTraits(scope == s ? .isSelected : [])
                            .id(s)
                    }
                }
                .padding(.horizontal, Metrics.pagePadding)
                .padding(.vertical, 10)
            }
            .fixedSize(horizontal: false, vertical: true)
            // The last one starts cut at a phone's edge.
            .onChange(of: scope) { _, s in
                withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(s, anchor: .center) }
            }
        }
    }
    #endif

    #if !os(tvOS)
    /// The matches, once typing pauses, searched off the main thread.
    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { results = nil; return }
        // The first letters come at once; later ones wait for a pause.
        if results != nil {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
        }
        let library = self.library
        let found = await Task.detached(priority: .userInitiated) { LibrarySearch.search(q, in: library) }.value
        guard !Task.isCancelled else { return }
        results = found
    }
    #endif

    /// The library when not searching.
    private var collection: some View {
        ScrollViewReader { proxy in
            ScrollView {
                collectionContent
            }
            .scrollIndicators(.hidden)
            #if os(iOS)
            .modifier(HardTopEdge())
            #endif
            // A chip, or « Tout afficher » low on the page: the new list from its top.
            .onChange(of: filter) { proxy.scrollTo(Self.topID, anchor: .top) }
        }
    }

    private static let topID = "library-top"

    private var collectionContent: some View {
        LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing * 0.85) {
            LibraryFilterBar(filter: $filter, counts: [.playlists: library.playlists.count,
                                                      .albums: library.savedReleases.count,
                                                      .artists: library.followedArtists.count])
                .padding(.bottom, -Metrics.sectionSpacing * 0.4)
                // Within what is scrolled to: outside, the page jumped by as
                // much when a chip was chosen.
                .padding(.top, 4 * Metrics.scale)
                .id(Self.topID)
            switch filter {
            case nil:
                LibraryTilesGrid()
                // The first few: with dozens, the page was a wall of covers.
                PlaylistsSection(naming: $naming) {
                    withAnimation(.easeInOut(duration: 0.2)) { filter = .playlists }
                }
                recentlyPlayed
                albumsShelf
                artistsShelf
            case .playlists:
                PlaylistsSection(naming: $naming)
            case .albums:
                SavedReleasesGrid()
            case .artists:
                FollowedArtistsGrid()
            }
        }
        .padding(.bottom, 32 * Metrics.scale)
    }

    @ViewBuilder
    private var recentlyPlayed: some View {
        let recent = library.recentTracks(limit: 12)
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 10 * Metrics.scale) {
                Group {
                    // At accessibility sizes, side by side, both were hyphenated.
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 4 * Metrics.scale) {
                            SectionHeader("Écoutés récemment")
                            seeAllHistory
                        }
                    } else {
                        SectionHeader(title: "Écoutés récemment") { seeAllHistory }
                    }
                }
                .padding(.horizontal, Metrics.pagePadding)
                RankedTrackColumns(tracks: recent, ranked: false)
            }
        }
    }

    private var seeAllHistory: some View {
        // No colour of its own: on Apple TV the focused button turns it dark.
        NavigationLink(value: LibraryRoute.history) {
            Text("Tout afficher")
                .font(MonoFont.secondary.weight(.semibold))
        }
        .monoInlineActionStyle()
    }

    private var albumsShelf: some View {
        Shelf(title: "Albums", items: Array(library.savedReleases.prefix(12).map(\.item)),
              onSeeAll: { withAnimation(.easeInOut(duration: 0.2)) { filter = .albums } }) { release in
            NavigationLink(value: release) { ReleaseCard(release: release) }
                .buttonStyle(MonoCardButtonStyle())
        }
    }

    private var artistsShelf: some View {
        Shelf(title: "Artistes", items: Array(library.followedArtists.prefix(12).map(\.item)),
              onSeeAll: { withAnimation(.easeInOut(duration: 0.2)) { filter = .artists } }) { artist in
            NavigationLink(value: ArtistLink(id: artist.id)) { ArtistCard(name: artist.name, avatarURL: artist.avatarURL, id: artist.id) }
                .buttonStyle(MonoCardButtonStyle())
        }
    }
}

#if !os(tvOS)
/// The library's search field. Its scopes are in the page.
private struct LibrarySearchField: ViewModifier {
    @Binding var query: String

    func body(content: Content) -> some View {
        #if os(iOS)
        // Always in view: once hidden with the large title, the field still
        // took the touches meant for the chips under the bar.
        content.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                           prompt: "Dans la bibliothèque")
            .keepsTabsWhileSearching()
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #else
        content.searchable(text: $query, prompt: "Dans la bibliothèque")
        #endif
    }
}
#endif

#if os(iOS)
extension View {
    /// iPad: an active search hid the tabs and the title, with no « Annuler »;
    /// only erasing the text brought them back.
    @ViewBuilder
    func keepsTabsWhileSearching() -> some View {
        if #available(iOS 17.1, *), UIDevice.current.userInterfaceIdiom == .pad {
            searchPresentationToolbarBehavior(.avoidHidingContent)
        } else {
            self
        }
    }
}

/// iOS 26: what scrolls up stops on a firm edge under the bar and its search
/// field; the soft one left names readable through the field.
struct HardTopEdge: ViewModifier {
    var active = true

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectStyle(active ? .hard : nil, for: .top)
        } else {
            content
        }
    }
}
#endif

/// What the library search looks in.
enum LibraryScope: String, CaseIterable, Identifiable {
    case all = "Tout", tracks = "Titres", albums = "Albums", artists = "Artistes", playlists = "Playlists"
    var id: Self { self }
}

#if os(tvOS)
/// The library search on tvOS: the search field, its keyboard and scopes,
/// then the matches.
private struct LibrarySearchPage: View {
    @State private var store = LibraryStore.shared
    @SearchText private var query
    @State private var scope: LibraryScope = .all

    var body: some View {
        List {
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                LibrarySearchResults(results: LibrarySearch.search(query, in: store.library), scope: $scope)
            } else {
                // Not a blank page under the keyboard: what is searched.
                MonoMessage(symbol: "magnifyingglass", title: "Rechercher dans la bibliothèque",
                            message: "Vos titres aimés, playlists, albums, artistes et votre historique.")
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                    .listRowBackground(Color.clear)
            }
        }
        .background(Mono.background.ignoresSafeArea())
        .searchable(text: $query, prompt: "Dans la bibliothèque")
        .searchScopes($scope) {
            ForEach(LibraryScope.allCases) { Text($0.rawValue).tag($0) }
        }
    }
}
#endif

/// The library's matches for the search, by kind.
private struct LibrarySearchResults: View {
    let results: LibrarySearch.Results
    @Binding var scope: LibraryScope

    /// Nothing in the scope chosen (« Playlists » while only tracks match):
    /// a blank page otherwise.
    private var shownEmpty: Bool {
        switch scope {
        case .all: return results.isEmpty
        case .tracks: return results.tracks.isEmpty
        case .albums: return results.releases.isEmpty
        case .artists: return results.artists.isEmpty
        case .playlists: return results.playlists.isEmpty
        }
    }

    var body: some View {
        let all = scope == .all
        if shownEmpty {
            MonoMessage(symbol: "magnifyingglass", title: "Aucun résultat",
                        message: all || results.isEmpty
                            ? "Rien de tel dans vos titres aimés, playlists, albums, artistes ou votre historique."
                            : "Rien dans « \(scope.rawValue) ». Essayez « Tout ».")
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
                .listRowBackground(Color.clear)
                #if !os(tvOS)
                .listRowSeparator(.hidden)
                #endif
        }
        if (all || scope == .tracks) && !results.tracks.isEmpty {
            Section {
                ForEach(all ? Array(results.tracks.prefix(5)) : results.tracks) { track in
                    TrackButton(track: track, queue: results.tracks)
                }
                if all && results.tracks.count > 5 {
                    #if os(tvOS)
                    Button { withAnimation { scope = .tracks } } label: {
                        Text("Afficher les \(Format.number(results.tracks.count)) titres")
                            .monoMutedLinkForeground()
                            .libraryRowLabel()
                    }
                    .libraryListRow()
                    #else
                    Button { scope = .tracks } label: {
                        Text("Afficher les \(Format.number(results.tracks.count)) titres")
                            .monoMutedLinkForeground()
                            .padding(.vertical, 4)
                            .searchRowLabel()
                    }
                    .buttonStyle(MonoRowButtonStyle())
                    #endif
                }
            } header: { LibrarySearchHeader("Titres") }
        }
        if (all || scope == .albums) && !results.releases.isEmpty {
            Section {
                ForEach(results.releases) { release in
                    NavigationLink(value: release) {
                        ResultRow(title: release.title, detail: release.artistLine, artwork: release.artworkURL)
                            .searchRowLabel()
                    }
                    .searchRow()
                }
            } header: { LibrarySearchHeader("Albums") }
        }
        if (all || scope == .artists) && !results.artists.isEmpty {
            Section {
                ForEach(results.artists) { artist in
                    NavigationLink(value: ArtistLink(id: artist.id)) {
                        ArtistResultRow(id: artist.id, name: artist.name, avatarURL: artist.avatarURL)
                            .searchRowLabel()
                    }
                    .searchRow()
                }
            } header: { LibrarySearchHeader("Artistes") }
        }
        if (all || scope == .playlists) && !results.playlists.isEmpty {
            Section {
                ForEach(results.playlists) { playlist in
                    NavigationLink(value: LibraryRoute.playlist(playlist.id)) {
                        PlaylistRow(playlist: playlist, side: searchRowArtwork / Metrics.scale).searchRowLabel()
                    }
                    .searchRow()
                }
            } header: { LibrarySearchHeader("Playlists") }
        }
    }
}

/// The covers of the search's rows: the track rows' size, for one column of
/// covers (their own on Apple TV).
#if os(tvOS)
private let searchRowArtwork: CGFloat = 48 * Metrics.scale
#else
private let searchRowArtwork: CGFloat = Metrics.rowArtwork
#endif

/// A cover (or a round photo), a name and a detail line.
private struct ResultRow: View {
    let title: String
    let detail: String?
    let artwork: URL?
    var round = false

    var body: some View {
        // The track rows' gap: the names under one another.
        HStack(spacing: 14 * Metrics.scale) {
            ArtworkView(url: artwork, cornerRadius: 6, circle: round, placeholderSymbol: round ? "person.fill" : "music.note")
                .frame(width: searchRowArtwork, height: searchRowArtwork)
            // Dark on the white plate of a focused row (tvOS).
            VStack(alignment: .leading, spacing: 2) {
                Text(title).monoLinkForeground(Mono.foreground).lineLimit(1)
                if let detail {
                    Text(detail).font(MonoFont.secondary).monoMutedLinkForeground().lineLimit(1)
                }
            }
        }
    }
}

/// An artist found in the library. One only met in its tracks comes without a
/// photo: looked up once the row shows.
private struct ArtistResultRow: View {
    let id: String
    let name: String
    let avatarURL: URL?
    @State private var found: URL?

    var body: some View {
        ResultRow(title: name, detail: nil, artwork: avatarURL ?? found, round: true)
            .task(id: id) {
                guard avatarURL == nil, found == nil else { return }
                // Typing on takes the row away: no request for it then.
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                found = try? await Catalog.shared.artistSummary(id: id)?.avatarURL
            }
    }
}

/// A List row's side inset: on Apple TV the page's margins less the row's
/// own padding (the List already keeps to the safe area), as the pages
/// built on a ScrollView.
#if os(tvOS)
let libraryRowSide = Metrics.pagePadding - 12 * Metrics.scale
#else
let libraryRowSide: CGFloat = 4
#endif

extension View {
    /// The row's insets in a library List (`libraryRowSide`).
    func libraryRowInsets(vertical: CGFloat = 0) -> some View {
        listRowInsets(EdgeInsets(top: vertical, leading: libraryRowSide, bottom: vertical, trailing: libraryRowSide))
    }

    /// tvOS: a section header at the page's margins. Mac: above the covers of
    /// a List's rows. Nothing on iOS.
    @ViewBuilder
    func libraryHeaderInsets() -> some View {
        #if os(tvOS)
        listRowInsets(EdgeInsets(top: 0, leading: Metrics.pagePadding, bottom: 0, trailing: Metrics.pagePadding))
        #elseif os(macOS)
        padding(.leading, libraryRowSide + 12)
        #else
        self
        #endif
    }

    /// tvOS: a List row drawn as the app's rows (a white plate, dark text
    /// when focused), within the page's margins. Mac: the app's rows too, lit
    /// under the pointer. Nothing on iOS.
    @ViewBuilder
    func libraryListRow() -> some View {
        #if os(tvOS)
        buttonStyle(MonoRowButtonStyle()).libraryRowInsets()
        #elseif os(macOS)
        buttonStyle(MonoRowButtonStyle())
        #else
        self
        #endif
    }

    /// tvOS: the padding of a `libraryListRow`'s label. Nothing elsewhere.
    @ViewBuilder
    func libraryRowLabel() -> some View {
        #if os(tvOS)
        padding(.horizontal, 12 * Metrics.scale)
            .padding(.vertical, 6 * Metrics.scale)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        #else
        self
        #endif
    }

    /// The label of a search match that is not a track: a track row's
    /// padding, so that every cover starts on the same line.
    @ViewBuilder
    fileprivate func searchRowLabel() -> some View {
        #if os(tvOS)
        libraryRowLabel()
        #else
        padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        #endif
    }

    /// A search match: a List's row on Apple TV, a row of the page elsewhere.
    @ViewBuilder
    fileprivate func searchRow() -> some View {
        #if os(tvOS)
        libraryListRow()
        #else
        buttonStyle(MonoRowButtonStyle())
        #endif
    }

    /// The rows of a playlist's or a mix's page: bare on iOS and the Mac, as
    /// the album page's (and as wide on iOS: a track row pads itself by 12),
    /// the library's on Apple TV.
    @ViewBuilder
    func trackPageRow(vertical: CGFloat = 0) -> some View {
        #if os(iOS)
        listRowInsets(EdgeInsets(top: vertical, leading: Metrics.pagePadding - 12, bottom: vertical, trailing: Metrics.pagePadding - 12))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        #elseif os(macOS)
        modifier(HoverPlate())
            .libraryRowInsets(vertical: vertical)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        #else
        libraryRowInsets(vertical: vertical).monoRow()
        #endif
    }

    /// The header row of those pages, on the covers' own margin.
    @ViewBuilder
    func trackPageHeaderRow() -> some View {
        #if os(iOS)
        listRowInsets(EdgeInsets(top: 0, leading: Metrics.pagePadding, bottom: 0, trailing: Metrics.pagePadding))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        #elseif os(macOS)
        // The List adds a margin of its own to these.
        listRowInsets(EdgeInsets(top: 0, leading: libraryRowSide + 12, bottom: 0, trailing: libraryRowSide + 12))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        #else
        // The page's margins, as the album pages'.
        listRowInsets(EdgeInsets(top: 0, leading: Metrics.pagePadding, bottom: 0, trailing: Metrics.pagePadding))
            .listRowBackground(Color.clear)
        #endif
    }

    /// The List of those pages: a plain page on iOS, as the album's.
    @ViewBuilder
    func trackPageList() -> some View {
        #if os(iOS)
        listStyle(.plain).contentMargins(.top, 0, for: .scrollContent)
        #else
        self
        #endif
    }
}

#if os(macOS)
/// The plate of `MonoRowButtonStyle` under the pointer, for the rows of a
/// List that reorders: their buttons stay plain, their drag untouched.
private struct HoverPlate: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background {
                if hovering {
                    RoundedRectangle(cornerRadius: Mono.radiusSmall, style: .continuous).fill(Mono.secondary)
                }
            }
            .onHover { hovering = $0 }
    }
}
#endif

/// The search field and the order menu of a library page.
private struct LibraryPageControls: ViewModifier {
    @Binding var query: String
    var order: Binding<LibrarySearch.Order>?
    var orders: [LibrarySearch.Order] = LibrarySearch.Order.allCases
    var prompt = "Rechercher"
    /// What "title" means on the page ("Nom" for artists).
    var titleLabel = "Titre"

    func body(content: Content) -> some View {
        #if os(tvOS)
        // No search field (a keyboard atop the list), nor toolbar: the page
        // shows its order menu itself (TrackListPage).
        content
        #else
        content
            #if os(iOS)
            // iPad: under the title, as in the library; on the tabs' own row,
            // the active field took their place.
            .searchable(text: $query,
                        placement: UIDevice.current.userInterfaceIdiom == .pad ? .navigationBarDrawer(displayMode: .always) : .automatic,
                        prompt: prompt)
            .keepsTabsWhileSearching()
            #else
            .searchable(text: $query, prompt: prompt)
            #endif
            .toolbar {
                if let order {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Picker("Trier par", selection: order) {
                                ForEach(orders, id: \.self) { Text(label($0)).tag($0) }
                            }
                        } label: {
                            Image(systemName: "arrow.up.arrow.down")
                        }
                        .monoIconLabel("Trier")
                    }
                }
            }
        #endif
    }

    private func label(_ order: LibrarySearch.Order) -> String {
        switch order {
        case .recent: return "Ajout récent"
        case .title: return titleLabel
        case .artist: return "Artiste"
        }
    }
}



struct LibraryHeader: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(MonoFont.eyebrow).textCase(.uppercase).foregroundStyle(Mono.mutedForeground)
    }
}

/// The name of a kind of matches, as in Rechercher (a List's header on Apple TV).
private struct LibrarySearchHeader: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        #if os(tvOS)
        LibraryHeader(text).libraryHeaderInsets()
        #else
        SectionHeader(text)
            .padding(.horizontal, 12)
            .padding(.top, 18)
            .padding(.bottom, 6)
        #endif
    }
}

/// A track row of the search that plays `queue` from this track.
private struct TrackButton: View {
    @Environment(PlayerController.self) private var player
    let track: Track
    let queue: [Track]

    var body: some View {
        Button {
            player.play(queue, startAt: queue.firstIndex(of: track) ?? 0)
        } label: {
            TrackRow(track: track)
        }
        .buttonStyle(MonoRowButtonStyle())
        .trackMenu(track)
        .libraryRowInsets()
    }
}

// MARK: - Playlists

/// A folder: its playlists, as the Bibliothèque shows them.
private struct FolderView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = LibraryStore.shared
    @State private var naming: PlaylistNaming?
    @State private var confirmDelete = false
    @AppStorage("library.playlists.order") private var order: PlaylistOrder = .recent
    @AppStorage("library.playlists.list") private var asList = false
    let id: UUID

    var body: some View {
        if let folder = store.library.folder(id: id) {
            let playlists = UserLibrary.sorted(store.library.playlists(in: id), by: order)
            ScrollView {
                #if os(tvOS)
                header(folder)
                #endif
                if playlists.isEmpty {
                    MonoMessage(symbol: "folder", title: "Dossier vide",
                                message: Self.emptyMessage)
                        .padding(.top, 60)
                } else {
                    PlaylistGrid(entries: playlists.map(LibraryEntry.playlist), asList: asList, naming: $naming)
                        .padding(.vertical, 16 * Metrics.scale)
                }
            }
            .scrollIndicators(.hidden)
            .background(Mono.background.ignoresSafeArea())
            #if !os(tvOS)
            .navigationTitle(folder.name)
            .inlineTitleOnPad()
            .settingsTitleEdge()
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        FolderActions(folder: folder, naming: $naming, onDelete: { confirmDelete = true })
                    } label: {
                        Image(systemName: MonoSymbol.more)
                    }
                    .monoIconLabel("Plus")
                }
            }
            #endif
            .playlistNaming($naming)
            .confirmationDialog("Supprimer le dossier « \(folder.name) » ?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Supprimer le dossier", role: .destructive) {
                    dismiss()
                    store.update { $0.deleteFolder(id) }
                }
            } message: {
                Text("Ses playlists sont gardées.")
            }
        } else {
            MonoMessage(symbol: "folder", title: "Dossier supprimé")
        }
    }

    #if os(tvOS)
    private static let emptyMessage = "Dans la Bibliothèque, appuyez longuement sur une playlist, puis choisissez Déplacer vers."

    /// The name and the folder's actions, in the page: tvOS shows neither the
    /// title nor the toolbar of a pushed page in a usable way.
    private func header(_ folder: PlaylistFolder) -> some View {
        VStack(alignment: .leading, spacing: 14 * Metrics.scale) {
            Text(folder.name)
                .font(MonoFont.pageTitle)
                .foregroundStyle(Mono.foreground)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            Menu {
                FolderActions(folder: folder, naming: $naming, onDelete: { confirmDelete = true })
            } label: {
                Label("Options", systemImage: "ellipsis")
            }
            .monoSecondaryButtonStyle()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Metrics.pagePadding)
        .padding(.top, 16 * Metrics.scale)
    }
    #elseif os(macOS)
    private static let emptyMessage = "Faites un clic droit sur une playlist, puis choisissez Déplacer vers."
    #else
    private static let emptyMessage = "Touchez longuement une playlist, puis Déplacer vers."
    #endif
}

/// A playlist: cover, name, Play / Shuffle, then its tracks (reorder and
/// remove where the platform allows).
struct PlaylistView: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }
    /// A phone on its side: too low for a cover above the text.
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var headerShape: TrackPageHeaderShape { TrackPageHeaderShape(compactWidth: compact, compactHeight: verticalSizeClass == .compact) }
    #elseif os(macOS)
    private let compact = false
    private let headerShape = TrackPageHeaderShape.beside
    #else
    private let compact = false
    private let headerShape = TrackPageHeaderShape.stacked
    #endif
    @State private var store = LibraryStore.shared
    @State private var naming: PlaylistNaming?
    @State private var confirmDelete = false
    @State private var confirmUpdate = false
    @State private var updating = false
    @Environment(\.openPage) private var openPage
    @State private var addingTracks = false
    let id: UUID

    var body: some View {
        if let playlist = store.library.playlist(id: id) {
            List {
                Section {
                    header(playlist).trackPageHeaderRow()
                }
                Section {
                    if playlist.tracks.isEmpty {
                        emptyState
                            .listRowBackground(Color.clear)
                            #if !os(tvOS)
                            .listRowSeparator(.hidden)
                            #endif
                    }
                    // Keyed by track (and copy): a row removed or moved takes its
                    // own identity along, not its neighbour's.
                    ForEach(TrackKeys.keyed(playlist.tracks), id: \.key) { row in
                        let i = row.index, track = row.track
                        let removal = TrackRemoval(title: "Retirer de la playlist") {
                            store.update { $0.removeTracks(at: [i], from: id) }
                        }
                        Button { player.play(playlist.tracks, startAt: i) } label: {
                            TrackRow(track: track, removal: removal)
                        }
                        #if os(tvOS)
                        .buttonStyle(MonoRowButtonStyle())
                        .trackMenu(track, removal: removal)
                        #else
                        .buttonStyle(.plain)
                        #endif
                        .trackPageRow()
                    }
                    #if !os(tvOS)
                    .onDelete { offsets in store.update { $0.removeTracks(at: offsets, from: id) } }
                    .onMove { source, destination in store.update { $0.moveTracks(from: source, to: destination, in: id) } }
                    #endif
                }
                if !playlist.tracks.isEmpty {
                    Section {
                        Button { addingTracks = true } label: {
                            HStack(spacing: 14 * Metrics.scale) {
                                Image(systemName: "plus")
                                    .font(.system(size: 16 * Metrics.scale, weight: .semibold))
                                    .frame(width: Metrics.rowArtwork, height: Metrics.rowArtwork)
                                    .background(RoundedRectangle(cornerRadius: Mono.radiusSmall, style: .continuous).fill(Mono.secondary))
                                Text("Ajouter des titres").font(MonoFont.body)
                            }
                            .foregroundStyle(Mono.foreground)
                            .padding(.horizontal, 12 * Metrics.scale)
                            #if os(macOS)
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            #endif
                        }
                        .buttonStyle(.plain)
                        .trackPageRow(vertical: 4)
                    }
                }
            }
            .trackPageList()
            #if !os(tvOS)
            .scrollContentBackground(.hidden)
            #endif
            // The first cover's colour from the top, as a mix's page has its own.
            .background {
                ArtworkTinted(url: playlist.coverURL ?? playlist.artworkURLs.first) { PageWash(color: $0.color) }
            }
            // The bar's title once the header's is gone, as on catalog playlists
            // (none on tvOS: the header shows the name).
            .modifier(ScrollRevealedTitle(title: playlist.name, after: headerShape.titleScroll(cover: Metrics.headerArtwork * 0.7)))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !playlist.tracks.isEmpty { EditButton() }
            }
            #endif
            .playlistNaming($naming)
            #if os(tvOS)
            .fullScreenCover(isPresented: $addingTracks) { AddTracksSheet(playlist: playlist).remotePlayPause() }
            #else
            .sheet(isPresented: $addingTracks) { AddTracksSheet(playlist: playlist) }
            #endif
            #if os(tvOS)
            .confirmationDialog("Supprimer « \(playlist.name) » ?", isPresented: $confirmDelete, titleVisibility: .visible) {
                deleteButton
            }
            #endif
            .confirmationDialog("Mettre à jour « \(playlist.name) » ?", isPresented: $confirmUpdate, titleVisibility: .visible) {
                Button("Mettre à jour") { Task { await update(playlist) } }
            } message: {
                Text("Les titres seront remplacés par la version actuelle de Deezer. Vos ajouts et retraits seront perdus.")
            }
        } else {
            MonoMessage(symbol: "music.note.list", title: "Playlist supprimée")
        }
    }

    private var deleteButton: some View {
        Button("Supprimer", role: .destructive) {
            dismiss()
            store.update { $0.deletePlaylist(id) }
        }
    }

    /// The catalog playlist a saved copy comes from.
    private static func catalogPlaylist(of playlist: Playlist) -> CatalogPlaylist? {
        guard let source = playlist.source, let id = source.catalogId else { return nil }
        return CatalogPlaylist(id: id, title: playlist.name, curator: source.curator, trackCount: nil,
                               pictureURL: source.pictureURL)
    }

    /// « Mettre à jour depuis Deezer »: the catalog's tracks replace the copy's.
    /// An empty answer is taken for a failure, never for an empty playlist.
    private func update(_ playlist: Playlist) async {
        guard let catalogId = playlist.source?.catalogId, !updating else { return }
        updating = true
        defer { updating = false }
        guard let tracks = try? await Catalog.shared.playlistTracks(id: catalogId), !tracks.isEmpty else {
            ToastCenter.shared.show("Mise à jour impossible pour l'instant", symbol: "wifi.exclamationmark")
            return
        }
        let current = store.library.playlist(id: playlist.id)?.tracks ?? []
        if tracks.map(\.id) == current.map(\.id) {
            ToastCenter.shared.show("Playlist déjà à jour", symbol: "checkmark")
        } else {
            store.update { $0.replaceTracks(of: playlist.id, with: tracks) }
            ToastCenter.shared.show("Playlist mise à jour", symbol: "checkmark")
        }
    }

    /// An empty playlist: an invitation to fill it.
    private var emptyState: some View {
        VStack(spacing: 12 * Metrics.scale) {
            Text("Cette playlist est vide")
                .font(MonoFont.sectionTitle)
                .foregroundStyle(Mono.foreground)
            Text("Ajoutez des titres du catalogue, de vos titres aimés ou de vos écoutes récentes.")
                .font(MonoFont.secondary)
                .foregroundStyle(Mono.mutedForeground)
                .multilineTextAlignment(.center)
            Button { addingTracks = true } label: {
                Label("Ajouter des titres", systemImage: "plus").labelStyle(CompactLabelStyle(iconOnly: false)).fixedSize()
            }
            .buttonStyle(MonoPrimaryButtonStyle())
            .initialFocus()
            .padding(.top, 4 * Metrics.scale)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24 * Metrics.scale)
    }

    /// The cover, then the name and the buttons: under it on a phone, beside
    /// it where the page is wide or low.
    private func header(_ playlist: Playlist) -> some View {
        let side = headerShape.coverSide(Metrics.headerArtwork * 0.7)
        return headerShape.layout {
            PlaylistCover(playlist: playlist)
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                .frame(maxWidth: headerShape == .stacked ? .infinity : nil)
            headerInfo(playlist)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 8)
        // The first cover of the list is not one with the header's.
        #if os(iOS)
        .padding(.bottom, 20)
        #else
        .padding(.bottom, 8)
        #endif
    }

    private func headerInfo(_ playlist: Playlist) -> some View {
        VStack(alignment: .leading, spacing: 14 * Metrics.scale) {
            let fromCatalog = playlist.source?.catalogId != nil
            Text(fromCatalog ? "PLAYLIST DEEZER" : "PLAYLIST")
                .font(MonoFont.eyebrow).tracking(1).foregroundStyle(Mono.foreground.opacity(0.85))
            Text(playlist.name)
                .font(Format.heroFont(for: playlist.name))
                .foregroundStyle(Mono.foreground)
                .lineLimit(2)
                .minimumScaleFactor(0.5)
            if fromCatalog, let curator = playlist.source?.curator, !curator.isEmpty {
                Text("Par \(curator)").font(MonoFont.body).foregroundStyle(Mono.foreground.opacity(0.85))
            }
            if let notes = playlist.notes {
                Text(notes)
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
                    .lineLimit(3)
            }
            HStack(spacing: 8 * Metrics.scale) {
                Text([Format.titles(playlist.tracks.count), Format.totalLength(playlist.duration)].compactMap { $0 }.joined(separator: " · "))
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
                // « Mettre à jour depuis Deezer » at work: a few paced requests.
                if updating {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Mise à jour…")
                }
            }
            DJPrepareStatus(source: .playlist(playlist.id), tracks: playlist.tracks)
            actions(playlist)
                .buttonStyle(.borderless)
        }
    }

    @ViewBuilder
    private func actions(_ playlist: Playlist) -> some View {
        #if os(tvOS)
        actionRow(playlist, iconOnly: false)
        #else
        // Each at its full width, or the row measured would be a clipped one.
        ViewThatFits(in: .horizontal) {
            if !compact {
                actionRow(playlist, iconOnly: false).fixedSize(horizontal: true, vertical: false)
            }
            actionRow(playlist, iconOnly: true).fixedSize(horizontal: true, vertical: false)
            // Large text: the row pushed the page wider than the screen.
            VStack(alignment: .leading, spacing: 10) {
                playButton(playlist)
                HStack(spacing: 10) { secondaryActions(playlist, iconOnly: true) }
                    .monoActionRow()
            }
        }
        #endif
    }

    private func actionRow(_ playlist: Playlist, iconOnly: Bool) -> some View {
        HStack(spacing: 10 * Metrics.scale) {
            playButton(playlist)
            secondaryActions(playlist, iconOnly: iconOnly)
        }
        .monoActionRow()
    }

    private func playButton(_ playlist: Playlist) -> some View {
        Button { player.play(playlist.tracks) } label: { Label("Lire", systemImage: "play.fill").labelStyle(CompactLabelStyle(iconOnly: false)).fixedSize() }
            .buttonStyle(MonoPrimaryButtonStyle())
            .disabled(playlist.tracks.isEmpty)
            // Empty, the page opens on « Ajouter des titres ».
            .initialFocus(!playlist.tracks.isEmpty)
    }

    @ViewBuilder
    private func secondaryActions(_ playlist: Playlist, iconOnly: Bool) -> some View {
        Button { player.playShuffled(playlist.tracks) } label: {
            Label("Aléatoire", systemImage: "shuffle").labelStyle(CompactLabelStyle(iconOnly: iconOnly))
        }
        .monoSecondaryButtonStyle()
        .disabled(playlist.tracks.count < 2)
        .monoIconLabel("Aléatoire")
        TracksDownloadButton(tracks: playlist.tracks, iconOnly: iconOnly)
        Menu {
            Button { addingTracks = true } label: { Label("Ajouter des titres", systemImage: "plus") }
            FlowMenuItem(tracks: playlist.tracks)
            QueueMenuItems(tracks: playlist.tracks)
            DJPrepareMenuItem(source: .playlist(playlist.id), tracks: playlist.tracks)
            #if !os(tvOS)
            ShareLink(item: ShareText.playlist(named: playlist.name, tracks: playlist.tracks), subject: Text(playlist.name)) {
                Label("Partager", systemImage: "square.and.arrow.up")
            }
            .disabled(playlist.tracks.isEmpty)
            #endif
            if playlist.source?.catalogId != nil {
                Divider()
                Button { confirmUpdate = true } label: {
                    Label("Mettre à jour depuis Deezer", systemImage: "arrow.clockwise")
                }
                .disabled(updating)
                Button {
                    if let page = Self.catalogPlaylist(of: playlist) { openPage(page) }
                } label: {
                    Label("Voir la playlist Deezer", systemImage: "music.note.list")
                }
            }
            Divider()
            let pinned = store.library.isPinned(playlist.id)
            Button { store.update { $0.togglePin(playlist.id) } } label: {
                Label(pinned ? "Désépingler" : "Épingler", systemImage: pinned ? "pin.slash" : "pin")
            }
            // Not « Modifier »: the bar's own button reorders and removes tracks.
            Button { naming = .rename(playlist) } label: { Label("Nom et description…", systemImage: "pencil") }
            Button(role: .destructive) { confirmDelete = true } label: { Label("Supprimer", systemImage: "trash") }
        } label: {
            MonoMoreLabel()
        }
        .monoMoreMenuStyle()
        .monoIconLabel("Plus")
        .learnsTempos(of: playlist.tracks)
        #if !os(tvOS)
        // From the button that asked (not over the cover); the name in
        // the message, where a long one wraps well.
        .confirmationDialog("Supprimer la playlist ?", isPresented: $confirmDelete, titleVisibility: .visible) {
            deleteButton
        } message: {
            Text("« \(playlist.name) » sera supprimée de la bibliothèque.")
        }
        #endif
    }
}

/// How the header of a playlist's or a mix's page is laid out.
enum TrackPageHeaderShape {
    /// The cover above the text: a phone upright, Apple TV.
    case stacked
    /// Side by side, as on the album page: iPad, Mac.
    case beside
    /// Side by side with a smaller cover: a phone on its side.
    case low

    init(compactWidth: Bool, compactHeight: Bool) {
        self = compactHeight ? .low : (compactWidth ? .stacked : .beside)
    }

    var layout: AnyLayout {
        switch self {
        case .stacked: return AnyLayout(VStackLayout(alignment: .leading, spacing: 14 * Metrics.scale))
        case .beside: return AnyLayout(HStackLayout(alignment: .bottom, spacing: 32))
        case .low: return AnyLayout(HStackLayout(alignment: .center, spacing: 24))
        }
    }

    /// On an iPad, the album page's cover on every page.
    func coverSide(_ side: CGFloat) -> CGFloat {
        switch self {
        case .low: return 130
        case .stacked: return side
        case .beside:
            #if os(iOS)
            return Metrics.headerArtwork
            #else
            return side
            #endif
        }
    }

    /// How far the page scrolls before its name, gone, shows in the bar.
    func titleScroll(cover: CGFloat) -> CGFloat {
        switch self {
        case .stacked: return cover + 90
        case .beside: return coverSide(cover)
        case .low: return 90
        }
    }
}

/// Making or editing a playlist (`PlaylistEditorSheet`), or naming a
/// folder (an alert with a text field).
enum PlaylistNaming: Identifiable {
    /// `name`: the name suggested (an album's title, « File du 13 déc. »);
    /// empty, the listener types one (else « Playlist N »).
    case new(tracks: [Track], name: String = "")
    /// A mix kept as a playlist (`MixStore.save`), named after it.
    case mix(GeneratedMix)
    case rename(Playlist)
    case newFolder
    case renameFolder(PlaylistFolder)

    var id: String {
        switch self {
        case .new: return "new"
        case .mix(let m): return "mix-\(m.id)"
        case .rename(let p): return p.id.uuidString
        case .newFolder: return "new-folder"
        case .renameFolder(let f): return f.id.uuidString
        }
    }

    /// « 13 déc. »
    static func day(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).locale(Locale(identifier: "fr_FR")))
    }

    /// The queue's name: « Radio · X » while a radio plays, else « File du 13 déc. ».
    static func queueName(radioName: String?, on date: Date = Date()) -> String {
        if let radioName, !radioName.isEmpty { return "Radio · \(radioName)" }
        return "File du \(day(date))"
    }

    /// « Énergie · 13 déc. » (the day it was made); a « J'ai envie de… » mix keeps its title.
    static func name(of mix: GeneratedMix) -> String {
        mix.kind == nil ? mix.title : "\(mix.title) · \(day(mix.generatedAt))"
    }

    /// Playlists open the editor; folders only need a name.
    var opensEditor: Bool {
        switch self {
        case .new, .mix, .rename: return true
        case .newFolder, .renameFolder: return false
        }
    }
}

private struct PlaylistNamingModifier: ViewModifier {
    @Binding var naming: PlaylistNaming?
    var showsShortcuts = false
    var onCreate: ((UUID) -> Void)?
    @State private var name = ""
    @State private var store = LibraryStore.shared

    /// The playlist being made or edited, for the sheet.
    private var editing: Binding<PlaylistNaming?> {
        Binding(get: { naming?.opensEditor == true ? naming : nil }, set: { if $0 == nil { naming = nil } })
    }

    func body(content: Content) -> some View {
        content
            #if os(tvOS)
            .fullScreenCover(item: editing) { editor(for: $0).remotePlayPause() }
            #else
            .sheet(item: editing) { editor(for: $0) }
            #endif
            .alert(title, isPresented: Binding(get: { naming?.opensEditor == false }, set: { if !$0 { naming = nil } })) {
                TextField("Nom", text: $name)
                Button("Annuler", role: .cancel) { naming = nil }
                Button(isRename ? "Renommer" : "Créer") { commit() }
            }
            .onChange(of: naming?.id, initial: true) {
                switch naming {
                case .new(_, let suggested): name = suggested
                case .mix(let mix): name = PlaylistNaming.name(of: mix)
                case .rename(let p): name = p.name
                case .renameFolder(let f): name = f.name
                case .newFolder: name = ""
                case nil: break
                }
            }
    }

    @ViewBuilder
    private func editor(for naming: PlaylistNaming) -> some View {
        switch naming {
        case .new(let tracks, let name):
            PlaylistEditorSheet(mode: .create(tracks: tracks, name: name), showsShortcuts: showsShortcuts, onCreate: onCreate)
        case .mix(let mix):
            PlaylistEditorSheet(mode: .mix(mix), onCreate: onCreate)
        case .rename(let playlist):
            PlaylistEditorSheet(mode: .edit(playlist))
        case .newFolder, .renameFolder:
            EmptyView()
        }
    }

    private var isRename: Bool {
        switch naming {
        case .rename, .renameFolder: return true
        default: return false
        }
    }

    private var title: String {
        switch naming {
        case .renameFolder: return "Renommer le dossier"
        default: return "Nouveau dossier"
        }
    }

    private func commit() {
        switch naming {
        case .newFolder: store.update { $0.createFolder(named: name) }
        case .renameFolder(let f): store.update { $0.renameFolder(f.id, to: name) }
        default: break
        }
        naming = nil
    }
}

extension View {
    /// `onCreate`: the id of the playlist just made (`.new`, `.mix`).
    /// `showsShortcuts`: the editor offers « J'ai envie de… » and « Importer ».
    func playlistNaming(_ naming: Binding<PlaylistNaming?>, showsShortcuts: Bool = false,
                        onCreate: ((UUID) -> Void)? = nil) -> some View {
        modifier(PlaylistNamingModifier(naming: naming, showsShortcuts: showsShortcuts, onCreate: onCreate))
    }
}


/// Picking the playlist to add tracks to (`LibraryStore.pendingPlaylistTracks`).
struct AddToPlaylistSheet: View {
    @State private var store = LibraryStore.shared
    @State private var naming: PlaylistNaming?
    @Environment(\.dismiss) private var dismiss
    let tracks: [Track]
    /// Suggested for « Nouvelle playlist » (`LibraryStore.pendingPlaylistName`).
    var suggestedName = ""

    /// A long name ran under the button beside it (the page has room for it
    /// on Apple TV).
    private var title: String {
        guard tracks.count == 1 else { return "Ajouter \(Format.titles(tracks.count))" }
        #if !os(tvOS)
        if tracks[0].title.count > 24 { return "Ajouter à une playlist" }
        #endif
        return "Ajouter « \(tracks[0].title) »"
    }

    private func add(to playlist: Playlist) {
        store.update { $0.add(tracks, to: playlist.id) }
        ToastCenter.shared.show(tracks.count == 1 ? "Ajouté à « \(playlist.name) »"
                                                  : "\(Format.number(tracks.count)) titres ajoutés à « \(playlist.name) »",
                                symbol: "checkmark")
        dismiss()
    }

    #if os(tvOS)
    /// A page, as the playlist editor: the system's sheet was too narrow for
    /// the title, and its focus white under white names. BACK closes it.
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4 * Metrics.scale) {
                Text(title)
                    .font(MonoFont.pageTitle)
                    .foregroundStyle(Mono.foreground)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 12 * Metrics.scale)
                    .padding(.bottom, 16 * Metrics.scale)
                Button { naming = .new(tracks: tracks, name: suggestedName) } label: {
                    HStack(spacing: 14 * Metrics.scale) {
                        Image(systemName: "plus")
                            .font(.system(size: 18 * Metrics.scale, weight: .semibold))
                            // White on its square, which stays dark in focus.
                            .foregroundStyle(Mono.foreground)
                            .frame(width: 48 * Metrics.scale, height: 48 * Metrics.scale)
                            .background(RoundedRectangle(cornerRadius: Mono.radiusSmall, style: .continuous).fill(Mono.secondary))
                        Text("Nouvelle playlist").monoLinkForeground(Mono.foreground)
                    }
                    .modifier(TVRow())
                }
                .buttonStyle(MonoRowButtonStyle())
                ForEach(store.library.playlists) { playlist in
                    Button { add(to: playlist) } label: {
                        PlaylistRow(playlist: playlist).modifier(TVRow())
                    }
                    .buttonStyle(MonoRowButtonStyle())
                }
            }
            .font(MonoFont.body)
            .frame(maxWidth: 560 * Metrics.scale)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20 * Metrics.scale)
        }
        .scrollIndicators(.hidden)
        .background(Mono.background.ignoresSafeArea())
        // A playlist created here already holds the tracks.
        .playlistNaming($naming, onCreate: { _ in dismiss() })
        .preferredColorScheme(.dark)
    }

    private struct TVRow: ViewModifier {
        func body(content: Content) -> some View {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12 * Metrics.scale)
                .padding(.vertical, 6 * Metrics.scale)
        }
    }
    #else
    var body: some View {
        NavigationStack {
            List {
                Button { naming = .new(tracks: tracks, name: suggestedName) } label: {
                    // The size of the covers below: the names line up.
                    HStack(spacing: 14) {
                        NewPlaylistSquare().frame(width: 48, height: 48)
                        Text("Nouvelle playlist").foregroundStyle(Mono.foreground)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .monoRow()
                ForEach(store.library.playlists) { playlist in
                    Button { add(to: playlist) } label: {
                        PlaylistRow(playlist: playlist).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .monoRow()
                }
            }
            .scrollContentBackground(.hidden)
            .background(Mono.background.ignoresSafeArea())
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
            }
            // A playlist created here already holds the tracks.
            // Said once the sheets are gone: shown under them, the editor's
            // toast was missed.
            .playlistNaming($naming, onCreate: { id in
                let name = store.library.playlist(id: id)?.name
                let count = tracks.count
                dismiss()
                guard let name else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    ToastCenter.shared.show(count == 1 ? "Ajouté à « \(name) »" : "\(Format.number(count)) titres ajoutés à « \(name) »",
                                            symbol: "checkmark")
                }
            })
        }
        #if os(macOS)
        .frame(minWidth: 360, minHeight: 420)
        #endif
        .preferredColorScheme(.dark)
    }
    #endif
}

// MARK: - Collection pages

private struct TrackListPage<Empty: View>: View {
    let title: String
    let tracks: [Track]
    @ViewBuilder var empty: Empty
    /// The row's last button; `true`: icon only, for a narrow row.
    var trailing: ((_ iconOnly: Bool) -> AnyView)?
    /// The order chosen, when the page offers one.
    var order: Binding<LibrarySearch.Order>?
    @Environment(PlayerController.self) private var player
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }
    #else
    private let compact = false
    #endif
    #if !os(tvOS)
    @Environment(\.dynamicTypeSize) private var typeSize
    #endif
    @SearchText private var query
    /// The tracks shown, and what they were worked out from: filtered and
    /// sorted off the body (thousands of liked tracks), again only when the
    /// query, the order or the tracks change.
    @State private var shown: (key: ShownKey, tracks: [Track])?

    private struct ShownKey: Equatable, Sendable {
        let query: String
        let order: LibrarySearch.Order?
        let tracks: [Track]
    }

    private static var topID: String { "track-list-top" }

    private var key: ShownKey { ShownKey(query: query, order: order?.wrappedValue, tracks: tracks) }

    var body: some View {
        #if os(tvOS)
        // As before on Apple TV: in the body, the buttons there from the first
        // frame for the focus.
        let tracks = Self.filtered(key)
        let pending = false
        let searched = query
        #else
        let tracks = shown?.tracks ?? []
        let pending = shown == nil
        // What the shown list was searched for: typing, `query` runs ahead.
        let searched = shown?.key.query ?? query
        #endif
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16 * Metrics.scale) {
                    TVPageTitle(title)
                    if self.tracks.isEmpty {
                        empty.padding(.top, 60)
                    } else if pending {
                        // Worked out in a moment: no « Aucun résultat » meanwhile.
                        EmptyView()
                    } else if tracks.isEmpty {
                        MonoMessage(symbol: "magnifyingglass", title: "Aucun résultat", message: "Rien ne correspond à « \(searched) ».")
                            .padding(.top, 60)
                    } else {
                        actionRow(tracks)
                            .padding(.horizontal, Metrics.pagePadding)
                        TrackList(tracks: tracks, numbered: false)
                            .padding(.horizontal, Metrics.pagePadding - 12 * Metrics.scale)
                    }
                }
                .padding(.vertical, 16 * Metrics.scale)
                .id(Self.topID)
            }
            #if !os(tvOS)
            // A new order reads from its start, not from where the old one was.
            .onChange(of: order?.wrappedValue) { proxy.scrollTo(Self.topID, anchor: .top) }
            #endif
        }
        .scrollIndicators(.hidden)
        .background(Mono.background.ignoresSafeArea())
        .monoNavigationTitle(title)
        .inlineTitleOnPad()
        .settingsTitleEdge()
        .modifier(LibraryPageControls(query: $query, order: self.tracks.isEmpty ? nil : order,
                                      prompt: "Titre ou artiste"))
        #if !os(tvOS)
        .task(id: key) { await update() }
        #endif
    }

    /// Lire, Aléatoire (and the order menu on tvOS), then `trailing`. On a
    /// narrow phone the secondary buttons lose their titles; at accessibility
    /// sizes the buttons stack.
    @ViewBuilder
    private func actionRow(_ tracks: [Track]) -> some View {
        #if os(tvOS)
        HStack(spacing: 10 * Metrics.scale) {
            Button { player.play(tracks) } label: { Label("Lire", systemImage: "play.fill") }
                .buttonStyle(MonoPrimaryButtonStyle())
            Button { player.playShuffled(tracks) } label: { Label("Aléatoire", systemImage: "shuffle") }
                .monoSecondaryButtonStyle()
                .disabled(tracks.count < 2)
            FlowButton(tracks: tracks)
            // The order menu sits in the toolbar elsewhere.
            if let order {
                LibrarySortMenu(selection: order, options: [(.recent, "Ajout récent"), (.title, "Titre"), (.artist, "Artiste")])
            }
            Spacer()
            trailing?(false)
        }
        #else
        // Chosen from the environment rather than a ViewThatFits: that one
        // builds `trailing` once per candidate, and the download button reads
        // every liked track against the jobs at each progress tick.
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10 * Metrics.scale) {
                actionButtons(tracks, iconOnly: false)
                trailing?(false)
            }
        } else {
            // The pills as tall as « Lire », with or without their titles.
            HStack(spacing: 10 * Metrics.scale) {
                actionButtons(tracks, iconOnly: compact)
                Spacer()
                trailing?(compact)
            }
            .monoActionRow()
        }
        #endif
    }

    #if !os(tvOS)
    @ViewBuilder
    private func actionButtons(_ tracks: [Track], iconOnly: Bool) -> some View {
        Button { player.play(tracks) } label: { Label("Lire", systemImage: "play.fill").lineLimit(1) }
            .buttonStyle(MonoPrimaryButtonStyle())
        Button { player.playShuffled(tracks) } label: {
            Label("Aléatoire", systemImage: "shuffle").labelStyle(CompactLabelStyle(iconOnly: iconOnly))
        }
        .monoSecondaryButtonStyle()
        .disabled(tracks.count < 2)
        .monoIconLabel("Aléatoire")
        FlowButton(tracks: tracks, iconOnly: iconOnly)
    }
    #endif

    /// `shown` for the current query, order and tracks; typing waits for a pause.
    private func update() async {
        let key = self.key
        if let shown {
            if shown.key == key { return }
            if shown.key.query != key.query {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
            }
        }
        let found = await Task.detached(priority: .userInitiated) { Self.filtered(key) }.value
        guard !Task.isCancelled else { return }
        shown = (key, found)
    }

    /// The tracks matching the search, in the order chosen.
    nonisolated private static func filtered(_ key: ShownKey) -> [Track] {
        let found = LibrarySearch.filter(key.tracks, query: key.query) { [$0.title, $0.artistLine, $0.releaseTitle ?? ""] }
        guard let order = key.order else { return found }
        return LibrarySearch.sorted(found, by: order, title: \.title, artist: \.primaryArtist)
    }
}

private struct LikedTracksView: View {
    @State private var store = LibraryStore.shared
    @AppStorage("library.liked.order") private var order: LibrarySearch.Order = .recent

    var body: some View {
        let tracks = store.library.likedTracks.map(\.item)
        TrackListPage(title: "Titres aimés", tracks: tracks, empty: {
            MonoMessage(symbol: "heart", title: "Aucun titre aimé",
                        message: Self.emptyMessage)
        }, trailing: { AnyView(TracksDownloadButton(tracks: tracks, iconOnly: $0)) }, order: $order)
    }

    #if os(tvOS)
    private static let emptyMessage = "Sélectionnez le cœur dans À l'écoute, ou appuyez longuement sur un titre, puis J'aime."
    #elseif os(macOS)
    private static let emptyMessage = "Cliquez sur le cœur dans le lecteur, ou faites un clic droit sur un titre."
    #else
    private static let emptyMessage = "Touchez le cœur sur l'écran de lecture, ou touchez longuement un titre."
    #endif
}

private struct HistoryView: View {
    @State private var store = LibraryStore.shared
    @State private var confirmClear = false

    var body: some View {
        TrackListPage(title: "Historique", tracks: store.library.history.map(\.track), empty: {
            MonoMessage(symbol: "clock", title: "Rien écouté pour l'instant")
        }, trailing: { _ in AnyView(
            Button("Effacer") { confirmClear = true }
                .monoSecondaryButtonStyle()
        ) })
        .confirmationDialog("Effacer l'historique ?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Effacer", role: .destructive) { store.update { $0.clearHistory() } }
        }
    }
}

#if !os(iOS)
/// Mac: covers on the page's margin; centred, they sat inset in wider cells.
#if os(macOS)
private let coverAlignment: Alignment = .topLeading
#else
private let coverAlignment: Alignment = .top
#endif
#endif

/// The saved albums, as covers (the « Albums » chip).
private struct SavedReleasesGrid: View {
    @State private var store = LibraryStore.shared
    @AppStorage("library.albums.order") private var order: LibrarySearch.Order = .recent
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var width: CGFloat = 0
    #endif

    var body: some View {
        let all = store.library.savedReleases.map(\.item)
        let releases = LibrarySearch.sorted(all, by: order, title: \.title, artist: { $0.artists.first?.name ?? "" })
        VStack(alignment: .leading, spacing: 14 * Metrics.scale) {
            SectionHeader(title: "Albums") {
                if !all.isEmpty {
                    LibrarySortMenu(selection: $order, options: [(.recent, "Ajout récent"), (.title, "Titre"), (.artist, "Artiste")])
                }
            }
            .padding(.horizontal, Metrics.pagePadding)
            if all.isEmpty {
                MonoMessage(symbol: "square.stack", title: "Aucun album",
                            message: Self.emptyMessage)
                    .padding(.top, 20)
            } else {
                #if os(iOS)
                // The Playlists grid's columns, each cover as wide as its
                // column: fixed-width covers sat inset in wider cells.
                let count = LibraryGridColumns.count(width: width, compact: sizeClass == .compact)
                let card = LibraryGridColumns.cardWidth(width: width, count: count)
                Group {
                    if width > 0 {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: LibraryGridColumns.spacing, alignment: .top), count: count),
                                  alignment: .leading, spacing: 20 * Metrics.scale) {
                            ForEach(releases) { release in
                                NavigationLink(value: release) { PosterCard(release: release, width: card) }
                                    .buttonStyle(MonoCardButtonStyle())
                            }
                        }
                    } else {
                        // Nothing until measured: one column of small cards
                        // first, then the real columns, jumped.
                        Color.clear.frame(height: 1)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .padding(.horizontal, Metrics.pagePadding)
                #else
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Metrics.cardWidth), spacing: 16 * Metrics.scale, alignment: coverAlignment)],
                          alignment: .leading, spacing: 20 * Metrics.scale) {
                    ForEach(releases) { release in
                        NavigationLink(value: release) { ReleaseCard(release: release) }
                            .buttonStyle(MonoCardButtonStyle())
                    }
                }
                .padding(.horizontal, Metrics.pagePadding)
                #endif
            }
        }
    }

    #if os(tvOS)
    private static let emptyMessage = "Sélectionnez le cœur sur la page d'un album pour l'ajouter ici."
    #elseif os(macOS)
    private static let emptyMessage = "Cliquez sur le cœur sur la page d'un album pour l'ajouter ici."
    #else
    private static let emptyMessage = "Touchez le cœur sur la page d'un album pour l'ajouter ici."
    #endif
}

/// The followed artists, as round photos (the « Artistes » chip).
private struct FollowedArtistsGrid: View {
    @State private var store = LibraryStore.shared
    @AppStorage("library.artists.order") private var order: LibrarySearch.Order = .recent
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var width: CGFloat = 0
    #endif

    var body: some View {
        let all = store.library.followedArtists
        let artists = LibrarySearch.sorted(all, by: order, title: \.item.name, artist: \.item.name)
        VStack(alignment: .leading, spacing: 14 * Metrics.scale) {
            SectionHeader(title: "Artistes") {
                if !all.isEmpty {
                    LibrarySortMenu(selection: $order, options: [(.recent, "Ajout récent"), (.title, "Nom")])
                }
            }
            .padding(.horizontal, Metrics.pagePadding)
            if all.isEmpty {
                MonoMessage(symbol: "music.mic", title: "Aucun artiste suivi",
                            message: Self.emptyMessage)
                    .padding(.top, 20)
            } else {
                #if os(iOS)
                // The Playlists grid's columns, each photo as wide as its column.
                let count = LibraryGridColumns.count(width: width, compact: sizeClass == .compact)
                let card = LibraryGridColumns.cardWidth(width: width, count: count)
                Group {
                    if width > 0 {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: LibraryGridColumns.spacing, alignment: .top), count: count),
                                  alignment: .leading, spacing: 20 * Metrics.scale) {
                            ForEach(artists, id: \.item.id) { saved in
                                NavigationLink(value: ArtistLink(id: saved.item.id)) {
                                    PosterCard(artworkURL: saved.item.avatarURL, title: saved.item.name, subtitle: PosterCard.artistSubtitle, width: card, circle: true)
                                }
                                .buttonStyle(MonoCardButtonStyle())
                            }
                        }
                    } else {
                        // Nothing until measured: one column of small cards
                        // first, then the real columns, jumped.
                        Color.clear.frame(height: 1)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .padding(.horizontal, Metrics.pagePadding)
                #else
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Metrics.artistCardWidth), spacing: 16 * Metrics.scale, alignment: coverAlignment)],
                          alignment: .leading, spacing: 20 * Metrics.scale) {
                    ForEach(artists, id: \.item.id) { saved in
                        NavigationLink(value: ArtistLink(id: saved.item.id)) {
                            ArtistCard(name: saved.item.name, avatarURL: saved.item.avatarURL, id: saved.item.id)
                        }
                        .buttonStyle(MonoCardButtonStyle())
                    }
                }
                .padding(.horizontal, Metrics.pagePadding)
                #endif
            }
        }
    }

    #if os(tvOS)
    private static let emptyMessage = "Sélectionnez Suivre sur la page d'un artiste."
    #elseif os(macOS)
    private static let emptyMessage = "Cliquez sur Suivre sur la page d'un artiste."
    #else
    private static let emptyMessage = "Touchez Suivre sur la page d'un artiste."
    #endif
}


/// Presents `AddToPlaylistSheet` when tracks wait for a playlist.
private struct PlaylistPicker: ViewModifier {
    @State private var store = LibraryStore.shared
    let active: Bool

    func body(content: Content) -> some View {
        let shown = Binding(get: { active && store.pendingPlaylistTracks != nil },
                            set: { if !$0 {
                                store.pendingPlaylistTracks = nil
                                store.pendingPlaylistName = nil
                            } })
        #if os(tvOS)
        content.fullScreenCover(isPresented: shown) { sheet.remotePlayPause() }
        #else
        content.sheet(isPresented: shown) { sheet }
        #endif
    }

    private var sheet: some View {
        AddToPlaylistSheet(tracks: store.pendingPlaylistTracks ?? [], suggestedName: store.pendingPlaylistName ?? "")
    }
}

extension View {
    func playlistPicker(active: Bool = true) -> some View {
        modifier(PlaylistPicker(active: active))
    }
}
