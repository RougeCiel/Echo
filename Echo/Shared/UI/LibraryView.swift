import EchoKit
import SwiftUI

/// The pages of the Bibliothèque tab.
enum LibraryRoute: Hashable {
    case liked, history, releases, artists, downloads, recap
    case playlist(UUID)
    case folder(UUID)
}

/// The Bibliothèque tab: the collection (liked tracks, albums, artists,
/// history, downloads), then the playlists.
struct LibraryView: View {
    @State private var store = LibraryStore.shared
    @State private var downloads = DownloadManager.shared
    @State private var path = NavigationPath()
    @State private var naming: PlaylistNaming?
    @State private var importer = LibraryImporter.shared
    @State private var choosingFile = false
    @State private var query = ""
    @State private var scope: LibraryScope = .all

    private var library: UserLibrary { store.library }
    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if isSearching {
                    LibrarySearchResults(results: LibrarySearch.search(query, in: library), scope: $scope)
                } else {
                    collection
                }
            }
            #if !os(tvOS)
            .scrollContentBackground(.hidden)
            #endif
            .background(Mono.background.ignoresSafeArea())
            .navigationTitle("Bibliothèque")
            .searchable(text: $query, prompt: "Dans la bibliothèque")
            #if os(tvOS)
            .searchScopes($scope) {
                ForEach(LibraryScope.allCases) { Text($0.rawValue).tag($0) }
            }
            #else
            .searchScopes($scope, activation: .onSearchPresentation) {
                ForEach(LibraryScope.allCases) { Text($0.rawValue).tag($0) }
            }
            #endif
            .navigationDestination(for: LibraryRoute.self) { route in
                switch route {
                case .liked: LikedTracksView()
                case .history: HistoryView()
                case .releases: SavedReleasesView()
                case .artists: FollowedArtistsView()
                case .downloads: DownloadsView()
                case .recap: RecapView()
                case .playlist(let id): PlaylistView(id: id)
                case .folder(let id): FolderView(id: id)
                }
            }
            .navigationDestination(for: Release.self) { ReleaseView(releaseId: $0.id, preview: $0) }
            .navigationDestination(for: ArtistLink.self) { ArtistView(artistId: $0.id) }
            .navigationDestination(for: Genre.self) { GenreView(genre: $0) }
            .navigationDestination(for: CatalogPlaylist.self) { CatalogPlaylistView(playlist: $0) }
            // A playlist made here opens, ready to fill.
            .playlistNaming($naming) { path.append(LibraryRoute.playlist($0)) }
            #if !os(tvOS)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { choosingFile = true } label: {
                            Label("Importer depuis Monochrome web", systemImage: "square.and.arrow.down")
                        }
                        .disabled(importer.isRunning)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Plus")
                }
            }
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.json]) { result in
                if case .success(let url) = result { importer.start(url) }
            }
            .sheet(isPresented: Binding(get: { importer.phase != .idle }, set: { if !$0 { importer.reset() } })) {
                ImportSheet()
            }
            #endif
        }
    }

    /// The library when not searching.
    @ViewBuilder
    private var collection: some View {
        Section {
            link(.liked, "Titres aimés", symbol: "heart.fill", count: library.likedTracks.count)
            link(.releases, "Albums", symbol: "square.stack", count: library.savedReleases.count)
            link(.artists, "Artistes", symbol: "music.mic", count: library.followedArtists.count)
            link(.history, "Historique", symbol: "clock.arrow.circlepath", count: nil)
            link(.downloads, "Téléchargements", symbol: "arrow.down.circle", count: downloads.library.releases.count,
                 detail: downloads.jobs.isEmpty ? nil : "\(downloads.jobs.count) en cours")
        link(.recap, "Récap d'écoute", symbol: "chart.bar.xaxis", count: nil)
        }
        Section {
            actionRow("Nouvelle playlist", symbol: "plus") { naming = .new(tracks: []) }
            actionRow("J'ai envie de…", symbol: "wand.and.stars") { MixWish.shared.open() }
            actionRow("Nouveau dossier", symbol: "folder.badge.plus") { naming = .newFolder }
            ForEach(library.pinned, id: \.self) { id in
                if let folder = library.folder(id: id) {
                    folderLink(folder, pinned: true)
                } else if let playlist = library.playlist(id: id) {
                    playlistLink(playlist, pinned: true)
                }
            }
            ForEach(library.folders.filter { !library.isPinned($0.id) }) { folderLink($0, pinned: false) }
            ForEach(library.loosePlaylists.filter { !library.isPinned($0.id) }) { playlistLink($0, pinned: false) }
        } header: {
            LibraryHeader("Playlists")
        }
        if !library.history.isEmpty {
            Section {
                ForEach(library.recentTracks(limit: 5)) { track in
                    TrackButton(track: track, queue: library.recentTracks(limit: 50))
                        .monoRow()
                }
            } header: {
                LibraryHeader("Écoutés récemment")
            }
        }
    }

    private func actionRow(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12 * Metrics.scale) {
                Image(systemName: symbol).frame(width: 24 * Metrics.scale)
                Text(title)
            }
            .foregroundStyle(Mono.foreground)
        }
        .monoRow()
    }

    private func playlistLink(_ playlist: Playlist, pinned: Bool) -> some View {
        NavigationLink(value: LibraryRoute.playlist(playlist.id)) {
            PlaylistRow(playlist: playlist, pinned: pinned)
        }
        .contextMenu { PlaylistActions(playlist: playlist, naming: $naming) }
        .monoRow()
    }

    private func folderLink(_ folder: PlaylistFolder, pinned: Bool) -> some View {
        NavigationLink(value: LibraryRoute.folder(folder.id)) {
            FolderRow(folder: folder, count: library.playlists(in: folder.id).count, pinned: pinned)
        }
        .contextMenu { FolderActions(folder: folder, naming: $naming) }
        .monoRow()
    }

    private func link(_ route: LibraryRoute, _ title: String, symbol: String, count: Int?, detail: String? = nil) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 12 * Metrics.scale) {
                Image(systemName: symbol)
                    .frame(width: 24 * Metrics.scale)
                    .foregroundStyle(Mono.foreground)
                Text(title).foregroundStyle(Mono.foreground)
                Spacer()
                if let detail {
                    Text(detail).font(MonoFont.secondary).foregroundStyle(Mono.mutedForeground)
                } else if let count, count > 0 {
                    Text("\(count)").font(MonoFont.secondary).monospacedDigit().foregroundStyle(Mono.mutedForeground)
                }
            }
        }
        .monoRow()
    }

}

/// What the library search looks in.
enum LibraryScope: String, CaseIterable, Identifiable {
    case all = "Tout", tracks = "Titres", albums = "Albums", artists = "Artistes", playlists = "Playlists"
    var id: Self { self }
}

/// The library's matches for the search, by kind.
private struct LibrarySearchResults: View {
    let results: LibrarySearch.Results
    @Binding var scope: LibraryScope

    var body: some View {
        let all = scope == .all
        if results.isEmpty {
            MonoMessage(symbol: "magnifyingglass", title: "Aucun résultat",
                        message: "Rien de tel dans tes titres aimés, playlists, albums, artistes ou ton historique.")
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
                    Button("Afficher les \(results.tracks.count) titres") { withAnimation { scope = .tracks } }
                        .foregroundStyle(Mono.mutedForeground)
                        .monoRow()
                }
            } header: { LibraryHeader("Titres") }
        }
        if (all || scope == .albums) && !results.releases.isEmpty {
            Section {
                ForEach(results.releases) { release in
                    NavigationLink(value: release) {
                        ResultRow(title: release.title, detail: release.artistLine, artwork: release.artworkURL)
                    }
                    .monoRow()
                }
            } header: { LibraryHeader("Albums") }
        }
        if (all || scope == .artists) && !results.artists.isEmpty {
            Section {
                ForEach(results.artists) { artist in
                    NavigationLink(value: ArtistLink(id: artist.id)) {
                        ResultRow(title: artist.name, detail: nil, artwork: artist.avatarURL, round: true)
                    }
                    .monoRow()
                }
            } header: { LibraryHeader("Artistes") }
        }
        if (all || scope == .playlists) && !results.playlists.isEmpty {
            Section {
                ForEach(results.playlists) { playlist in
                    NavigationLink(value: LibraryRoute.playlist(playlist.id)) { PlaylistRow(playlist: playlist) }
                        .monoRow()
                }
            } header: { LibraryHeader("Playlists") }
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
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Mono.foreground).lineLimit(1)
                if let detail {
                    Text(detail).font(MonoFont.secondary).foregroundStyle(Mono.mutedForeground).lineLimit(1)
                }
            }
        }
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
        content
            .searchable(text: $query, prompt: prompt)
            #if !os(tvOS)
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

/// A playlist's actions: pin, file in a folder, rename, delete.
private struct PlaylistActions: View {
    @State private var store = LibraryStore.shared
    let playlist: Playlist
    @Binding var naming: PlaylistNaming?

    var body: some View {
        let library = store.library
        let pinned = library.isPinned(playlist.id)
        Button { store.update { $0.togglePin(playlist.id) } } label: {
            Label(pinned ? "Désépingler" : "Épingler", systemImage: pinned ? "pin.slash" : "pin")
        }
        if !library.folders.isEmpty {
            let current = library.folder(containing: playlist.id)?.id
            Menu {
                ForEach(library.folders.filter { $0.id != current }) { folder in
                    Button(folder.name) { store.update { $0.move(playlist: playlist.id, to: folder.id) } }
                }
                if current != nil {
                    Button { store.update { $0.move(playlist: playlist.id, to: nil) } } label: {
                        Label("Sortir du dossier", systemImage: "folder.badge.minus")
                    }
                }
            } label: {
                Label("Déplacer vers", systemImage: "folder")
            }
        }
        Button { naming = .rename(playlist) } label: { Label("Renommer", systemImage: "pencil") }
        Button(role: .destructive) { store.update { $0.deletePlaylist(playlist.id) } } label: {
            Label("Supprimer", systemImage: "trash")
        }
    }
}

/// A folder's actions: pin, rename, delete (its playlists stay).
private struct FolderActions: View {
    @State private var store = LibraryStore.shared
    let folder: PlaylistFolder
    @Binding var naming: PlaylistNaming?
    /// Asks first instead of deleting at once.
    var onDelete: (() -> Void)?

    var body: some View {
        let pinned = store.library.isPinned(folder.id)
        Button { store.update { $0.togglePin(folder.id) } } label: {
            Label(pinned ? "Désépingler" : "Épingler", systemImage: pinned ? "pin.slash" : "pin")
        }
        Button { naming = .renameFolder(folder) } label: { Label("Renommer", systemImage: "pencil") }
        Button(role: .destructive) {
            if let onDelete { onDelete() } else { store.update { $0.deleteFolder(folder.id) } }
        } label: {
            Label("Supprimer le dossier", systemImage: "trash")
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
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
    }
}

// MARK: - Playlists

private struct PlaylistRow: View {
    let playlist: Playlist
    var pinned = false

    var body: some View {
        HStack(spacing: 12 * Metrics.scale) {
            PlaylistCover(playlist: playlist)
                .frame(width: 48 * Metrics.scale, height: 48 * Metrics.scale)
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name).foregroundStyle(Mono.foreground).lineLimit(1)
                Text(playlist.source?.catalogId != nil ? "Deezer · \(Format.titles(playlist.tracks.count))"
                                                       : Format.titles(playlist.tracks.count))
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
            }
            if pinned { PinMark() }
        }
    }
}

private struct FolderRow: View {
    let folder: PlaylistFolder
    let count: Int
    var pinned = false

    var body: some View {
        HStack(spacing: 12 * Metrics.scale) {
            RoundedRectangle(cornerRadius: Mono.radiusSmall, style: .continuous)
                .fill(Mono.secondary)
                .overlay(Image(systemName: "folder.fill").foregroundStyle(Mono.mutedForeground))
                .frame(width: 48 * Metrics.scale, height: 48 * Metrics.scale)
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name).foregroundStyle(Mono.foreground).lineLimit(1)
                Text(count == 1 ? "1 playlist" : "\(count) playlists")
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
            }
            if pinned { PinMark() }
        }
    }
}

private struct PinMark: View {
    var body: some View {
        Spacer()
        Image(systemName: "pin.fill")
            .font(MonoFont.caption)
            .foregroundStyle(Mono.mutedForeground)
            .accessibilityLabel("Épinglé")
    }
}

/// A folder: its playlists.
private struct FolderView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = LibraryStore.shared
    @State private var naming: PlaylistNaming?
    @State private var confirmDelete = false
    let id: UUID

    var body: some View {
        if let folder = store.library.folder(id: id) {
            let playlists = store.library.playlists(in: id)
            List {
                if playlists.isEmpty {
                    Text("Dossier vide. Touche longuement une playlist, puis Déplacer vers.")
                        .foregroundStyle(Mono.mutedForeground)
                        .monoRow()
                }
                ForEach(playlists) { playlist in
                    NavigationLink(value: LibraryRoute.playlist(playlist.id)) {
                        PlaylistRow(playlist: playlist)
                    }
                    .contextMenu { PlaylistActions(playlist: playlist, naming: $naming) }
                    .monoRow()
                }
            }
            #if !os(tvOS)
            .scrollContentBackground(.hidden)
            #endif
            .background(Mono.background.ignoresSafeArea())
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
}

/// A saved catalog playlist's own cover, else the first cover of its
/// tracks, or a 2×2 grid of four.
struct PlaylistCover: View {
    let playlist: Playlist

    var body: some View {
        let urls = playlist.artworkURLs
        Group {
            if let cover = playlist.coverURL {
                tile(cover)
            } else if urls.count >= 4 {
                Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow { tile(urls[0]); tile(urls[1]) }
                    GridRow { tile(urls[2]); tile(urls[3]) }
                }
            } else if let first = urls.first {
                tile(first)
            } else {
                Rectangle().fill(Mono.secondary)
                    .overlay(Image(systemName: "music.note.list").foregroundStyle(Mono.mutedForeground))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: Mono.radiusSmall, style: .continuous))
    }

    private func tile(_ url: URL) -> some View {
        ArtworkView(url: url, cornerRadius: 0)
    }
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
                Section { header(playlist).listRowBackground(Color.clear) }
                Section {
                    if playlist.tracks.isEmpty {
                        Text("Aucun titre. Touche longuement un titre, puis Ajouter à une playlist.")
                            .foregroundStyle(Mono.mutedForeground)
                            .monoRow()
                    }
                    ForEach(Array(playlist.tracks.enumerated()), id: \.offset) { i, track in
                        Button { player.play(playlist.tracks, startAt: i) } label: {
                            TrackRow(track: track, removal: TrackRemoval(title: "Retirer de la playlist") {
                                store.update { $0.removeTracks(at: [i], from: id) }
                            })
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                        .monoRow()
                    }
                    #if !os(tvOS)
                    .onDelete { offsets in store.update { $0.removeTracks(at: offsets, from: id) } }
                    .onMove { source, destination in store.update { $0.moveTracks(from: source, to: destination, in: id) } }
                    #endif
                }
            }
            #if !os(tvOS)
            .scrollContentBackground(.hidden)
            #endif
            .background(Mono.background.ignoresSafeArea())
            .navigationTitle(playlist.name)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !playlist.tracks.isEmpty { EditButton() }
            }
            #endif
            .playlistNaming($naming)
            .confirmationDialog("Supprimer « \(playlist.name) » ?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) {
                    dismiss()
                    store.update { $0.deletePlaylist(id) }
                }
            }
            .confirmationDialog("Mettre à jour « \(playlist.name) » ?", isPresented: $confirmUpdate, titleVisibility: .visible) {
                Button("Mettre à jour") { Task { await update(playlist) } }
            } message: {
                Text("Les titres seront remplacés par la version actuelle de Deezer. Vos ajouts et retraits seront perdus.")
            }
        } else {
            MonoMessage(symbol: "music.note.list", title: "Playlist supprimée")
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
                Button { player.playShuffled(playlist.tracks) } label: {
                    Label("Aléatoire", systemImage: "shuffle").labelStyle(CompactLabelStyle(iconOnly: compact))
                }
                .monoSecondaryButtonStyle()
                .disabled(playlist.tracks.count < 2)
                .accessibilityLabel("Aléatoire")
                TracksDownloadButton(tracks: playlist.tracks, iconOnly: compact)
                Menu {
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
                    Button { naming = .rename(playlist) } label: { Label("Renommer", systemImage: "pencil") }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Supprimer", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis").frame(minWidth: 20 * Metrics.scale, minHeight: 22 * Metrics.scale)
                }
                .monoSecondaryButtonStyle()
                .accessibilityLabel("Plus")
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 8)
    }
}

/// Creating or renaming a playlist: an alert with a text field.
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
}

private struct PlaylistNamingModifier: ViewModifier {
    @Binding var naming: PlaylistNaming?
    var onCreate: ((UUID) -> Void)?
    @State private var name = ""
    @State private var store = LibraryStore.shared

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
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

    private var isRename: Bool {
        switch naming {
        case .rename, .renameFolder: return true
        default: return false
        }
    }

    private var title: String {
        switch naming {
        case .rename: return "Renommer la playlist"
        case .newFolder: return "Nouveau dossier"
        case .renameFolder: return "Renommer le dossier"
        default: return "Nouvelle playlist"
        }
    }

    private func commit() {
        switch naming {
        case .new(let tracks, _):
            var created: Playlist?
            store.update { created = $0.createPlaylist(named: name, tracks: tracks) }
            if let created {
                ToastCenter.shared.show("Playlist « \(created.name) » créée", symbol: "checkmark")
                onCreate?(created.id)
            }
        case .mix(let mix):
            if let created = MixStore.shared.save(mix, named: name) { onCreate?(created.id) }
        case .rename(let p): store.update { $0.renamePlaylist(p.id, to: name) }
        case .newFolder: store.update { $0.createFolder(named: name) }
        case .renameFolder(let f): store.update { $0.renameFolder(f.id, to: name) }
        case nil: break
        }
        naming = nil
    }
}

extension View {
    /// `onCreate`: the id of the playlist just made (`.new`, `.mix`).
    func playlistNaming(_ naming: Binding<PlaylistNaming?>, onCreate: ((UUID) -> Void)? = nil) -> some View {
        modifier(PlaylistNamingModifier(naming: naming, onCreate: onCreate))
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
                                                                  : "\(tracks.count) titres ajoutés à « \(playlist.name) »",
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
            .playlistNaming($naming, onCreate: { _ in dismiss() })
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
    var trailing: AnyView?
    /// The order chosen, when the page offers one.
    var order: Binding<LibrarySearch.Order>?
    @Environment(PlayerController.self) private var player
    @State private var query = ""

    /// The tracks matching the search, in the order chosen.
    private var shown: [Track] {
        let found = LibrarySearch.filter(tracks, query: query) { [$0.title, $0.artistLine, $0.releaseTitle ?? ""] }
        guard let order else { return found }
        return LibrarySearch.sorted(found, by: order.wrappedValue, title: \.title, artist: \.primaryArtist)
    }

    var body: some View {
        let tracks = shown
        ScrollView {
            VStack(alignment: .leading, spacing: 16 * Metrics.scale) {
                if self.tracks.isEmpty {
                    empty.padding(.top, 60)
                } else if tracks.isEmpty {
                    MonoMessage(symbol: "magnifyingglass", title: "Aucun résultat", message: "Rien ne correspond à « \(query) ».")
                        .padding(.top, 60)
                } else {
                    HStack(spacing: 10 * Metrics.scale) {
                        Button { player.play(tracks) } label: { Label("Lire", systemImage: "play.fill") }
                            .buttonStyle(MonoPrimaryButtonStyle())
                        Button { player.playShuffled(tracks) } label: { Label("Aléatoire", systemImage: "shuffle") }
                            .monoSecondaryButtonStyle()
                            .disabled(tracks.count < 2)
                        Spacer()
                        trailing
                    }
                    .padding(.horizontal, Metrics.pagePadding)
                    TrackList(tracks: tracks, numbered: false)
                        .padding(.horizontal, Metrics.pagePadding - 12 * Metrics.scale)
                }
            }
            .padding(.vertical, 16 * Metrics.scale)
        }
        .scrollIndicators(.hidden)
        .background(Mono.background.ignoresSafeArea())
        .navigationTitle(title)
        .modifier(LibraryPageControls(query: $query, order: self.tracks.isEmpty ? nil : order,
                                      prompt: "Titre, artiste ou album"))
    }
}

private struct LikedTracksView: View {
    @State private var store = LibraryStore.shared
    @AppStorage("library.liked.order") private var order: LibrarySearch.Order = .recent

    var body: some View {
        let tracks = store.library.likedTracks.map(\.item)
        TrackListPage(title: "Titres aimés", tracks: tracks, empty: {
            MonoMessage(symbol: "heart", title: "Aucun titre aimé",
                        message: "Touche le cœur sur l'écran de lecture, ou touche longuement un titre.")
        }, trailing: AnyView(TracksDownloadButton(tracks: tracks)), order: $order)
    }
}

private struct HistoryView: View {
    @State private var store = LibraryStore.shared
    @State private var confirmClear = false

    var body: some View {
        TrackListPage(title: "Historique", tracks: store.library.history.map(\.track), empty: {
            MonoMessage(symbol: "clock", title: "Rien écouté pour l'instant")
        }, trailing: AnyView(
            Button("Effacer") { confirmClear = true }
                .monoSecondaryButtonStyle()
        ))
        .confirmationDialog("Effacer l'historique ?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Effacer", role: .destructive) { store.update { $0.clearHistory() } }
        }
    }
}

private struct SavedReleasesView: View {
    @State private var store = LibraryStore.shared
    @State private var query = ""
    @AppStorage("library.albums.order") private var order: LibrarySearch.Order = .recent

    var body: some View {
        let all = store.library.savedReleases.map(\.item)
        let found = LibrarySearch.filter(all, query: query) { [$0.title, $0.artistLine] }
        let releases = LibrarySearch.sorted(found, by: order, title: \.title, artist: { $0.artists.first?.name ?? "" })
        CardGridPage(title: "Albums", isEmpty: all.isEmpty, noMatch: releases.isEmpty ? query : nil) {
            MonoMessage(symbol: "square.stack", title: "Aucun album",
                        message: "Touche le cœur sur la page d'un album pour l'ajouter ici.")
        } cards: {
            ForEach(releases) { release in
                NavigationLink(value: release) { ReleaseCard(release: release) }
                    .buttonStyle(MonoCardButtonStyle())
            }
        }
        .modifier(LibraryPageControls(query: $query, order: all.isEmpty ? nil : $order, prompt: "Album ou artiste"))
    }
}

private struct FollowedArtistsView: View {
    @State private var store = LibraryStore.shared
    @State private var query = ""
    @AppStorage("library.artists.order") private var order: LibrarySearch.Order = .recent

    var body: some View {
        let all = store.library.followedArtists
        let found = LibrarySearch.filter(all, query: query) { [$0.item.name] }
        let artists = LibrarySearch.sorted(found, by: order, title: \.item.name, artist: \.item.name)
        CardGridPage(title: "Artistes", isEmpty: all.isEmpty, noMatch: artists.isEmpty ? query : nil, minimum: Metrics.artistCardWidth) {
            MonoMessage(symbol: "music.mic", title: "Aucun artiste suivi",
                        message: "Touche Suivre sur la page d'un artiste.")
        } cards: {
            ForEach(artists, id: \.item.id) { saved in
                NavigationLink(value: ArtistLink(id: saved.item.id)) {
                    ArtistCard(name: saved.item.name, avatarURL: saved.item.avatarURL)
                }
                .buttonStyle(MonoCardButtonStyle())
            }
        }
        .modifier(LibraryPageControls(query: $query, order: all.isEmpty ? nil : $order,
                                      orders: [.recent, .title], prompt: "Artiste", titleLabel: "Nom"))
    }
}

private struct CardGridPage<Empty: View, Cards: View>: View {
    let title: String
    let isEmpty: Bool
    /// The search, when nothing matches it.
    var noMatch: String?
    var minimum: CGFloat = Metrics.cardWidth
    @ViewBuilder var empty: Empty
    @ViewBuilder var cards: Cards

    var body: some View {
        ScrollView {
            if isEmpty {
                empty.padding(.top, 60)
            } else if let noMatch {
                MonoMessage(symbol: "magnifyingglass", title: "Aucun résultat", message: "Rien ne correspond à « \(noMatch) ».")
                    .padding(.top, 60)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 16 * Metrics.scale, alignment: .top)],
                          alignment: .leading, spacing: 20 * Metrics.scale) { cards }
                    .padding(.horizontal, Metrics.pagePadding)
                    .padding(.vertical, 16 * Metrics.scale)
            }
        }
        .scrollIndicators(.hidden)
        .background(Mono.background.ignoresSafeArea())
        .navigationTitle(title)
    }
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
