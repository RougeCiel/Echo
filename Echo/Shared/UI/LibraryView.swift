import EchoKit
import SwiftUI

/// The pages of the Bibliothèque tab.
enum LibraryRoute: Hashable {
    case liked, history, releases, artists, downloads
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

    private var library: UserLibrary { store.library }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    link(.liked, "Titres aimés", symbol: "heart.fill", count: library.likedTracks.count)
                    link(.releases, "Albums", symbol: "square.stack", count: library.savedReleases.count)
                    link(.artists, "Artistes", symbol: "music.mic", count: library.followedArtists.count)
                    link(.history, "Historique", symbol: "clock.arrow.circlepath", count: nil)
                    link(.downloads, "Téléchargements", symbol: "arrow.down.circle", count: downloads.library.releases.count,
                         detail: downloads.jobs.isEmpty ? nil : "\(downloads.jobs.count) en cours")
                }
                Section {
                    actionRow("Nouvelle playlist", symbol: "plus") { naming = .new(tracks: []) }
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
            #if !os(tvOS)
            .scrollContentBackground(.hidden)
            #endif
            .background(Mono.background.ignoresSafeArea())
            .navigationTitle("Bibliothèque")
            .navigationDestination(for: LibraryRoute.self) { route in
                switch route {
                case .liked: LikedTracksView()
                case .history: HistoryView()
                case .releases: SavedReleasesView()
                case .artists: FollowedArtistsView()
                case .downloads: DownloadsView()
                case .playlist(let id): PlaylistView(id: id)
                case .folder(let id): FolderView(id: id)
                }
            }
            .navigationDestination(for: Release.self) { ReleaseView(releaseId: $0.id, preview: $0) }
            .navigationDestination(for: ArtistLink.self) { ArtistView(artistId: $0.id) }
            .navigationDestination(for: Genre.self) { GenreView(genre: $0) }
            .navigationDestination(for: CatalogPlaylist.self) { CatalogPlaylistView(playlist: $0) }
            .playlistNaming($naming)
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
                Text(Format.titles(playlist.tracks.count))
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

/// The first cover, or a 2×2 grid of four.
struct PlaylistCover: View {
    let playlist: Playlist

    var body: some View {
        let urls = playlist.artworkURLs
        Group {
            if urls.count >= 4 {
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
    let id: UUID

    var body: some View {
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
        } else {
            MonoMessage(symbol: "music.note.list", title: "Playlist supprimée")
        }
    }

    private func header(_ playlist: Playlist) -> some View {
        VStack(alignment: .leading, spacing: 14 * Metrics.scale) {
            PlaylistCover(playlist: playlist)
                .frame(width: Metrics.headerArtwork * 0.7, height: Metrics.headerArtwork * 0.7)
                .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                .frame(maxWidth: .infinity)
            Text("PLAYLIST").font(MonoFont.eyebrow).tracking(1).foregroundStyle(Mono.foreground.opacity(0.85))
            Text(playlist.name)
                .font(Format.heroFont(for: playlist.name))
                .foregroundStyle(Mono.foreground)
                .lineLimit(2)
                .minimumScaleFactor(0.5)
            Text([Format.titles(playlist.tracks.count), Format.totalLength(playlist.duration)].compactMap { $0 }.joined(separator: " • "))
                .font(MonoFont.secondary)
                .foregroundStyle(Mono.mutedForeground)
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
    case new(tracks: [Track])
    case rename(Playlist)
    case newFolder
    case renameFolder(PlaylistFolder)

    var id: String {
        switch self {
        case .new: return "new"
        case .rename(let p): return p.id.uuidString
        case .newFolder: return "new-folder"
        case .renameFolder(let f): return f.id.uuidString
        }
    }
}

private struct PlaylistNamingModifier: ViewModifier {
    @Binding var naming: PlaylistNaming?
    var onCreate: (() -> Void)?
    @State private var name = ""
    @State private var store = LibraryStore.shared

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
                TextField("Nom", text: $name)
                Button("Annuler", role: .cancel) { naming = nil }
                Button(isRename ? "Renommer" : "Créer") { commit() }
            }
            .onChange(of: naming?.id) {
                switch naming {
                case .rename(let p): name = p.name
                case .renameFolder(let f): name = f.name
                case .new, .newFolder: name = ""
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
        case .new(let tracks):
            store.update { $0.createPlaylist(named: name, tracks: tracks) }
            onCreate?()
        case .rename(let p): store.update { $0.renamePlaylist(p.id, to: name) }
        case .newFolder: store.update { $0.createFolder(named: name) }
        case .renameFolder(let f): store.update { $0.renameFolder(f.id, to: name) }
        case nil: break
        }
        naming = nil
    }
}

extension View {
    func playlistNaming(_ naming: Binding<PlaylistNaming?>, onCreate: (() -> Void)? = nil) -> some View {
        modifier(PlaylistNamingModifier(naming: naming, onCreate: onCreate))
    }
}

/// Picking the playlist to add tracks to (`LibraryStore.pendingPlaylistTracks`).
struct AddToPlaylistSheet: View {
    @State private var store = LibraryStore.shared
    @State private var naming: PlaylistNaming?
    @Environment(\.dismiss) private var dismiss
    let tracks: [Track]

    var body: some View {
        NavigationStack {
            List {
                Button { naming = .new(tracks: tracks) } label: {
                    Label("Nouvelle playlist", systemImage: "plus").foregroundStyle(Mono.foreground)
                }
                .monoRow()
                ForEach(store.library.playlists) { playlist in
                    Button {
                        store.update { $0.add(tracks, to: playlist.id) }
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
            .playlistNaming($naming, onCreate: { dismiss() })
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
    @Environment(PlayerController.self) private var player

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16 * Metrics.scale) {
                if tracks.isEmpty {
                    empty.padding(.top, 60)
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
    }
}

private struct LikedTracksView: View {
    @State private var store = LibraryStore.shared

    var body: some View {
        let tracks = store.library.likedTracks.map(\.item)
        TrackListPage(title: "Titres aimés", tracks: tracks, empty: {
            MonoMessage(symbol: "heart", title: "Aucun titre aimé",
                        message: "Touche le cœur sur l'écran de lecture, ou touche longuement un titre.")
        }, trailing: AnyView(TracksDownloadButton(tracks: tracks)))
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

    var body: some View {
        CardGridPage(title: "Albums", isEmpty: store.library.savedReleases.isEmpty) {
            MonoMessage(symbol: "square.stack", title: "Aucun album",
                        message: "Touche le cœur sur la page d'un album pour l'ajouter ici.")
        } cards: {
            ForEach(store.library.savedReleases, id: \.item.id) { saved in
                NavigationLink(value: saved.item) { ReleaseCard(release: saved.item) }
                    .buttonStyle(MonoCardButtonStyle())
            }
        }
    }
}

private struct FollowedArtistsView: View {
    @State private var store = LibraryStore.shared

    var body: some View {
        CardGridPage(title: "Artistes", isEmpty: store.library.followedArtists.isEmpty, minimum: Metrics.artistCardWidth) {
            MonoMessage(symbol: "music.mic", title: "Aucun artiste suivi",
                        message: "Touche Suivre sur la page d'un artiste.")
        } cards: {
            ForEach(store.library.followedArtists, id: \.item.id) { saved in
                NavigationLink(value: ArtistLink(id: saved.item.id)) {
                    ArtistCard(name: saved.item.name, avatarURL: saved.item.avatarURL)
                }
                .buttonStyle(MonoCardButtonStyle())
            }
        }
    }
}

private struct CardGridPage<Empty: View, Cards: View>: View {
    let title: String
    let isEmpty: Bool
    var minimum: CGFloat = Metrics.cardWidth
    @ViewBuilder var empty: Empty
    @ViewBuilder var cards: Cards

    var body: some View {
        ScrollView {
            if isEmpty {
                empty.padding(.top, 60)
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
                                           set: { if !$0 { store.pendingPlaylistTracks = nil } })) {
            AddToPlaylistSheet(tracks: store.pendingPlaylistTracks ?? [])
        }
    }
}

extension View {
    func playlistPicker(active: Bool = true) -> some View {
        modifier(PlaylistPicker(active: active))
    }
}
