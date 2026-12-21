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
/// Artistes), four tiles (Titres aimés, Téléchargements, Historique, Récap),
/// the playlists as large covers, then what was played last, the albums and
/// the artists. A chip shows one kind alone.
struct LibraryView: View {
    @State private var store = LibraryStore.shared
    @State private var ownPath = NavigationPath()
    /// Apple TV: the root view owns the stack, so BACK from the tab bar
    /// closes the page on top instead of leaving the app.
    private let outerPath: Binding<NavigationPath>?
    @State private var naming: PlaylistNaming?
    @State private var importer = LibraryImporter.shared
    @State private var query = ""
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
                    List {
                        #if os(tvOS)
                        LibrarySearchResults(results: LibrarySearch.search(query, in: library), scope: $scope)
                        #else
                        if let results {
                            LibrarySearchResults(results: results, scope: $scope)
                        }
                        #endif
                    }
                    #if !os(tvOS)
                    .scrollContentBackground(.hidden)
                    #endif
                } else {
                    collection
                }
            }
            .background(Mono.background.ignoresSafeArea())
            // Apple TV: the tab names the page; the bar's title would float,
            // faded, over the chips and tiles.
            .monoNavigationTitle("Bibliothèque")
            // tvOS: a search field and its keyboard above the library would
            // come first, and take the focus; « Rechercher » in the chips
            // opens the search on a page of its own (LibrarySearchPage).
            #if !os(tvOS)
            .searchable(text: $query, prompt: "Dans la bibliothèque")
            .searchScopes($scope, activation: .onSearchPresentation) {
                ForEach(LibraryScope.allCases) { Text($0.rawValue).tag($0) }
            }
            .task(id: "\(libraryRevision)|\(query)") { await search() }
            .onChange(of: store.library) { if isSearching { libraryRevision += 1 } }
            #endif
            .navigationDestination(for: LibraryRoute.self) { LibraryDestination(route: $0) }
            .navigationDestination(for: Release.self) { ReleaseView(releaseId: $0.id, preview: $0) }
            .navigationDestination(for: ArtistLink.self) { ArtistView(artistId: $0.id) }
            .navigationDestination(for: DiscographyLink.self) { DiscographyView(artist: $0.artist, filter: $0.filter) }
            .navigationDestination(for: Genre.self) { GenreView(genre: $0) }
            .navigationDestination(for: CatalogPlaylist.self) { CatalogPlaylistView(playlist: $0) }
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
                    .accessibilityLabel("Ajouter")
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
        .padding(.top, 4 * Metrics.scale)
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
    @State private var query = ""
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
    /// on Apple TV, a page blank under the keyboard otherwise.
    private var shownEmpty: Bool {
        #if !os(tvOS)
        return results.isEmpty
        #else
        switch scope {
        case .all: return results.isEmpty
        case .tracks: return results.tracks.isEmpty
        case .albums: return results.releases.isEmpty
        case .artists: return results.artists.isEmpty
        case .playlists: return results.playlists.isEmpty
        }
        #endif
    }

    var body: some View {
        let all = scope == .all
        if shownEmpty {
            MonoMessage(symbol: "magnifyingglass", title: "Aucun résultat",
                        message: "Rien de tel dans vos titres aimés, playlists, albums, artistes ou votre historique.")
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
                    TrackButton(track: track, queue: results.tracks).monoRow()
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
                    Button("Afficher les \(Format.number(results.tracks.count)) titres") { withAnimation { scope = .tracks } }
                        .foregroundStyle(Mono.mutedForeground)
                        .monoRow()
                    #endif
                }
            } header: { LibraryHeader("Titres").libraryHeaderInsets() }
        }
        if (all || scope == .albums) && !results.releases.isEmpty {
            Section {
                ForEach(results.releases) { release in
                    NavigationLink(value: release) {
                        ResultRow(title: release.title, detail: release.artistLine, artwork: release.artworkURL)
                            .libraryRowLabel()
                    }
                    .libraryListRow()
                    .monoRow()
                }
            } header: { LibraryHeader("Albums").libraryHeaderInsets() }
        }
        if (all || scope == .artists) && !results.artists.isEmpty {
            Section {
                ForEach(results.artists) { artist in
                    NavigationLink(value: ArtistLink(id: artist.id)) {
                        ResultRow(title: artist.name, detail: nil, artwork: artist.avatarURL, round: true)
                            .libraryRowLabel()
                    }
                    .libraryListRow()
                    .monoRow()
                }
            } header: { LibraryHeader("Artistes").libraryHeaderInsets() }
        }
        if (all || scope == .playlists) && !results.playlists.isEmpty {
            Section {
                ForEach(results.playlists) { playlist in
                    NavigationLink(value: LibraryRoute.playlist(playlist.id)) { PlaylistRow(playlist: playlist).libraryRowLabel() }
                        .libraryListRow()
                        .monoRow()
                }
            } header: { LibraryHeader("Playlists").libraryHeaderInsets() }
        }
    }
}

/// A cover (or a round photo), a name and a detail line.
private struct ResultRow: View {
    let title: String
    let detail: String?
    let artwork: URL?
    var round = false

    var body: some View {
        HStack(spacing: 12 * Metrics.scale) {
            ArtworkView(url: artwork, cornerRadius: 6, circle: round, placeholderSymbol: round ? "person.fill" : "music.note")
                .frame(width: 48 * Metrics.scale, height: 48 * Metrics.scale)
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

    /// tvOS: a section header at the page's margins. Nothing elsewhere.
    @ViewBuilder
    func libraryHeaderInsets() -> some View {
        #if os(tvOS)
        listRowInsets(EdgeInsets(top: 0, leading: Metrics.pagePadding, bottom: 0, trailing: Metrics.pagePadding))
        #else
        self
        #endif
    }

    /// tvOS: a List row drawn as the app's rows (a white plate, dark text
    /// when focused), within the page's margins. Nothing elsewhere.
    @ViewBuilder
    func libraryListRow() -> some View {
        #if os(tvOS)
        buttonStyle(MonoRowButtonStyle()).libraryRowInsets()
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
}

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
            .searchable(text: $query, prompt: prompt)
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
                        .accessibilityLabel("Trier")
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

/// A track row in a List that plays `queue` from this track.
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
        #if os(tvOS)
        .buttonStyle(MonoRowButtonStyle())
        .trackMenu(track)
        #else
        .buttonStyle(.plain)
        #endif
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
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        FolderActions(folder: folder, naming: $naming, onDelete: { confirmDelete = true })
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Plus")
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
    #else
    private let compact = false
    #endif
    @State private var store = LibraryStore.shared
    @State private var naming: PlaylistNaming?
    @State private var confirmDelete = false
    @State private var confirmUpdate = false
    @State private var updating = false
    @State private var showsCatalog = false
    /// The Deezer page « Voir la playlist Deezer » opened, kept apart from
    /// the copy: removing the copy from that page must not close it.
    @State private var catalogPage: CatalogPlaylist?
    @State private var addingTracks = false
    let id: UUID

    var body: some View {
        content
            .navigationDestination(isPresented: $showsCatalog) {
                if let catalogPage { CatalogPlaylistView(playlist: catalogPage) }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let playlist = store.library.playlist(id: id) {
            List {
                Section {
                    header(playlist)
                        .listRowBackground(Color.clear)
                        #if os(tvOS)
                        // The page's margins, as the album pages'.
                        .listRowInsets(EdgeInsets(top: 0, leading: Metrics.pagePadding, bottom: 0, trailing: Metrics.pagePadding))
                        #endif
                }
                Section {
                    if playlist.tracks.isEmpty {
                        emptyState.listRowBackground(Color.clear)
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
                        .libraryRowInsets()
                        .monoRow()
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
                        }
                        .buttonStyle(.plain)
                        .libraryRowInsets(vertical: 4)
                        .monoRow()
                    }
                }
            }
            #if !os(tvOS)
            .scrollContentBackground(.hidden)
            #endif
            .background(Mono.background.ignoresSafeArea())
            // The bar's title once the header's is gone, as on catalog playlists
            // (none on tvOS: the header shows the name).
            .modifier(ScrollRevealedTitle(title: playlist.name, after: Metrics.headerArtwork * 0.7 + 90))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            // iPad: rows stop on a firm edge under the inline title, as in Réglages.
            .settingsTitleEdge()
            .toolbar {
                if !playlist.tracks.isEmpty { EditButton() }
            }
            #endif
            .playlistNaming($naming)
            #if os(tvOS)
            .fullScreenCover(isPresented: $addingTracks) { AddTracksSheet(playlist: playlist) }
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
                Label("Ajouter des titres", systemImage: "plus").lineLimit(1).fixedSize()
            }
            .buttonStyle(MonoPrimaryButtonStyle())
            .initialFocus()
            .padding(.top, 4 * Metrics.scale)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24 * Metrics.scale)
    }

    private func header(_ playlist: Playlist) -> some View {
        VStack(alignment: .leading, spacing: 14 * Metrics.scale) {
            PlaylistCover(playlist: playlist)
                .frame(width: Metrics.headerArtwork * 0.7, height: Metrics.headerArtwork * 0.7)
                .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                .frame(maxWidth: .infinity)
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
                Text([Format.titles(playlist.tracks.count), Format.totalLength(playlist.duration)].compactMap { $0 }.joined(separator: " • "))
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
                // « Mettre à jour depuis Deezer » at work: a few paced requests.
                if updating {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Mise à jour…")
                }
            }
            HStack(spacing: 10 * Metrics.scale) {
                Button { player.play(playlist.tracks) } label: { Label("Lire", systemImage: "play.fill").labelStyle(.titleAndIcon).lineLimit(1).fixedSize() }
                    .buttonStyle(MonoPrimaryButtonStyle())
                    .disabled(playlist.tracks.isEmpty)
                    // Empty, the page opens on « Ajouter des titres ».
                    .initialFocus(!playlist.tracks.isEmpty)
                Button { player.playShuffled(playlist.tracks) } label: {
                    Label("Aléatoire", systemImage: "shuffle").labelStyle(CompactLabelStyle(iconOnly: compact))
                }
                .monoSecondaryButtonStyle()
                .disabled(playlist.tracks.count < 2)
                .accessibilityLabel("Aléatoire")
                TracksDownloadButton(tracks: playlist.tracks, iconOnly: compact)
                Menu {
                    Button { addingTracks = true } label: { Label("Ajouter des titres", systemImage: "plus") }
                    QueueMenuItems(tracks: playlist.tracks)
                    #if !os(tvOS)
                    ShareLink(item: ShareText.playlist(named: playlist.name, tracks: playlist.tracks), subject: Text(playlist.name)) {
                        Label("Partager", systemImage: "square.and.arrow.up")
                    }
                    .disabled(playlist.tracks.isEmpty)
                    #endif
                    if fromCatalog {
                        Divider()
                        Button { confirmUpdate = true } label: {
                            Label("Mettre à jour depuis Deezer", systemImage: "arrow.clockwise")
                        }
                        .disabled(updating)
                        Button {
                            catalogPage = Self.catalogPlaylist(of: playlist)
                            showsCatalog = catalogPage != nil
                        } label: {
                            Label("Voir la playlist Deezer", systemImage: "music.note.list")
                        }
                    }
                    Divider()
                    let pinned = store.library.isPinned(playlist.id)
                    Button { store.update { $0.togglePin(playlist.id) } } label: {
                        Label(pinned ? "Désépingler" : "Épingler", systemImage: pinned ? "pin.slash" : "pin")
                    }
                    Button { naming = .rename(playlist) } label: { Label("Modifier", systemImage: "pencil") }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Supprimer", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis").frame(minWidth: 20 * Metrics.scale, minHeight: 22 * Metrics.scale)
                }
                .monoSecondaryButtonStyle()
                .accessibilityLabel("Plus")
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
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 8)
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
            .fullScreenCover(item: editing) { editor(for: $0) }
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

    var body: some View {
        NavigationStack {
            List {
                Button { naming = .new(tracks: tracks, name: suggestedName) } label: {
                    Label("Nouvelle playlist", systemImage: "plus").foregroundStyle(Mono.foreground)
                }
                .monoRow()
                ForEach(store.library.playlists) { playlist in
                    Button {
                        store.update { $0.add(tracks, to: playlist.id) }
                        ToastCenter.shared.show(tracks.count == 1 ? "Ajouté à « \(playlist.name) »"
                                                                  : "\(Format.number(tracks.count)) titres ajoutés à « \(playlist.name) »",
                                                symbol: "checkmark")
                        dismiss()
                    } label: {
                        PlaylistRow(playlist: playlist).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .monoRow()
                }
            }
            #if !os(tvOS)
            .scrollContentBackground(.hidden)
            #endif
            .background(Mono.background.ignoresSafeArea())
            .navigationTitle(tracks.count == 1 ? "Ajouter « \(tracks[0].title) »" : "Ajouter \(Format.titles(tracks.count))")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
            }
            // A playlist created here already holds the tracks.
            #if os(tvOS)
            .playlistNaming($naming, onCreate: { _ in dismiss() })
            #else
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
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 360, minHeight: 420)
        #endif
        .preferredColorScheme(.dark)
    }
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
    @State private var query = ""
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
        .modifier(LibraryPageControls(query: $query, order: self.tracks.isEmpty ? nil : order,
                                      prompt: "Titre, artiste ou album"))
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
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.monoPillsFillHeight, true)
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
        .accessibilityLabel("Aléatoire")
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
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Metrics.cardWidth), spacing: 16 * Metrics.scale, alignment: .top)],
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
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Metrics.artistCardWidth), spacing: 16 * Metrics.scale, alignment: .top)],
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
        content.sheet(isPresented: Binding(get: { active && store.pendingPlaylistTracks != nil },
                                           set: { if !$0 {
                                               store.pendingPlaylistTracks = nil
                                               store.pendingPlaylistName = nil
                                           } })) {
            AddToPlaylistSheet(tracks: store.pendingPlaylistTracks ?? [], suggestedName: store.pendingPlaylistName ?? "")
        }
    }
}

extension View {
    func playlistPicker(active: Bool = true) -> some View {
        modifier(PlaylistPicker(active: active))
    }
}
