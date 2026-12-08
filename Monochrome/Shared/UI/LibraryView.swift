import MonochromeKit
import SwiftUI

/// The pages of the Bibliothèque tab.
enum LibraryRoute: Hashable {
    case liked, history, releases, artists, downloads
    case playlist(UUID)
}

/// The Bibliothèque tab: the collection (liked tracks, albums, artists,
/// history, downloads), then the playlists.
struct LibraryView: View {
    @State private var store = LibraryStore.shared
    @State private var downloads = DownloadManager.shared
    @State private var path = NavigationPath()
    @State private var naming: PlaylistNaming?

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
                    Button { naming = .new(tracks: []) } label: {
                        Label("Nouvelle playlist", systemImage: "plus")
                            .foregroundStyle(Mono.foreground)
                    }
                    .monoRow()
                    ForEach(library.playlists) { playlist in
                        NavigationLink(value: LibraryRoute.playlist(playlist.id)) {
                            PlaylistRow(playlist: playlist)
                        }
                        .contextMenu { playlistMenu(playlist) }
                        .monoRow()
                    }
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
                }
            }
            .navigationDestination(for: Release.self) { ReleaseView(releaseId: $0.id, preview: $0) }
            .navigationDestination(for: ArtistLink.self) { ArtistView(artistId: $0.id) }
            .playlistNaming($naming)
        }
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

    @ViewBuilder
    private func playlistMenu(_ playlist: Playlist) -> some View {
        Button { naming = .rename(playlist) } label: { Label("Renommer", systemImage: "pencil") }
        Button(role: .destructive) { store.update { $0.deletePlaylist(playlist.id) } } label: {
            Label("Supprimer", systemImage: "trash")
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
                            TrackRow(track: track)
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                        .contextMenu {
                            Button(role: .destructive) {
                                store.update { $0.removeTracks(at: [i], from: id) }
                            } label: { Label("Retirer de la playlist", systemImage: "minus.circle") }
                        }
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
                Button { player.play(playlist.tracks) } label: { Label("Lire", systemImage: "play.fill") }
                    .buttonStyle(MonoPrimaryButtonStyle())
                    .disabled(playlist.tracks.isEmpty)
                Button { player.playShuffled(playlist.tracks) } label: { Label("Aléatoire", systemImage: "shuffle") }
                    .monoSecondaryButtonStyle()
                    .disabled(playlist.tracks.count < 2)
                Menu {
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

    var id: String {
        switch self {
        case .new: return "new"
        case .rename(let p): return p.id.uuidString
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
                case .new: name = ""
                case nil: break
                }
            }
    }

    private var isRename: Bool {
        if case .rename = naming { return true }
        return false
    }

    private var title: String { isRename ? "Renommer la playlist" : "Nouvelle playlist" }

    private func commit() {
        switch naming {
        case .new(let tracks):
            store.update { $0.createPlaylist(named: name, tracks: tracks) }
            onCreate?()
        case .rename(let p): store.update { $0.renamePlaylist(p.id, to: name) }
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
        TrackListPage(title: "Titres aimés", tracks: store.library.likedTracks.map(\.item)) {
            MonoMessage(symbol: "heart", title: "Aucun titre aimé",
                        message: "Touche le cœur sur l'écran de lecture, ou touche longuement un titre.")
        }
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
                LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum + 24 * Metrics.scale), spacing: 16 * Metrics.scale, alignment: .top)],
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
