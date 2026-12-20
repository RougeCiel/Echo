import EchoKit
import SwiftUI

/// A catalog playlist's page: its tracks, to play or shuffle, and to keep
/// in the library (a copy, updated only when asked).
struct CatalogPlaylistView: View {
    @Environment(PlayerController.self) private var player
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }
    #else
    private let compact = false
    #endif
    let playlist: CatalogPlaylist
    @State private var tracks: [Track]?
    @State private var error: String?
    @State private var store = LibraryStore.shared
    @State private var confirmRemove = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20 * Metrics.scale) {
                HStack(alignment: .bottom, spacing: 16 * Metrics.scale) {
                    ArtworkView(url: playlist.pictureURL)
                        .frame(width: 140 * Metrics.scale, height: 140 * Metrics.scale)
                    VStack(alignment: .leading, spacing: 6 * Metrics.scale) {
                        Text("Playlist").font(MonoFont.eyebrow).textCase(.uppercase).foregroundStyle(Mono.mutedForeground)
                        Text(playlist.title).font(MonoFont.pageTitle).foregroundStyle(Mono.foreground).lineLimit(3)
                        if let curator = playlist.curator {
                            Text(curator).font(MonoFont.secondary).foregroundStyle(Mono.mutedForeground)
                        }
                        if let count = playlist.trackCount ?? tracks?.count {
                            Text(Format.titles(count)).font(MonoFont.secondary).foregroundStyle(Mono.mutedForeground)
                        }
                    }
                }
                .padding(.horizontal, Metrics.pagePadding)
                if let tracks {
                    HStack(spacing: 10) {
                        Button { player.play(tracks) } label: { Label("Lire", systemImage: "play.fill") }
                            .buttonStyle(MonoPrimaryButtonStyle())
                            .initialFocus()
                        // A narrow phone has no room for every title, with the heart.
                        Button { player.playShuffled(tracks) } label: {
                            Label("Aléatoire", systemImage: "shuffle").labelStyle(CompactLabelStyle(iconOnly: compact))
                        }
                        .monoSecondaryButtonStyle()
                        .accessibilityLabel("Aléatoire")
                        saveButton(tracks)
                        Menu {
                            QueueMenuItems(tracks: tracks)
                            Button { store.addToPlaylist(tracks, name: playlist.title) } label: {
                                Label("Ajouter à une playlist", systemImage: "text.badge.plus")
                            }
                            #if !os(tvOS)
                            if let url = DeepLink.playlist(playlist.id).webURL {
                                ShareLink(item: url, subject: Text(playlist.title), preview: .titled(playlist.title, artwork: playlist.pictureURL)) {
                                    Label("Partager", systemImage: "square.and.arrow.up")
                                }
                            }
                            #endif
                        } label: {
                            Image(systemName: "ellipsis").frame(minWidth: 20 * Metrics.scale, minHeight: 22 * Metrics.scale)
                        }
                        .monoSecondaryButtonStyle()
                        .accessibilityLabel("Plus")
                    }
                    .disabled(tracks.isEmpty)
                    .padding(.horizontal, Metrics.pagePadding)
                    TrackList(tracks: tracks, numbered: false)
                        .padding(.horizontal, Metrics.pagePadding - 12 * Metrics.scale)
                } else if let error {
                    MonoMessage(symbol: "wifi.exclamationmark", title: "Playlist indisponible", message: error)
                } else {
                    ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(.top, 60)
                }
            }
            .padding(.vertical, 16 * Metrics.scale)
        }
        .scrollIndicators(.hidden)
        .background { PageBackdrop(url: playlist.pictureURL) }
        .modifier(ScrollRevealedTitle(title: playlist.title, after: 150))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            guard tracks == nil else { return }
            do { tracks = try await Catalog.shared.playlistTracks(id: playlist.id) }
            catch { self.error = error.localizedDescription }
        }
        .confirmationDialog("Retirer « \(playlist.title) » de la bibliothèque ?", isPresented: $confirmRemove,
                            titleVisibility: .visible) {
            Button("Retirer", role: .destructive) {
                guard let saved = store.library.playlist(catalogId: playlist.id) else { return }
                store.update { $0.deletePlaylist(saved.id) }
                ToastCenter.shared.show("Playlist retirée de la bibliothèque", symbol: "heart.slash")
            }
        } message: {
            Text("Votre copie et vos modifications seront supprimées.")
        }
    }

    /// The heart: saves a copy in the library's playlists, or, asked first,
    /// removes it (with the listener's changes).
    private func saveButton(_ tracks: [Track]) -> some View {
        let saved = store.library.playlist(catalogId: playlist.id) != nil
        return Button {
            if saved {
                confirmRemove = true
            } else {
                store.update { $0.save(playlist, tracks: tracks) }
                ToastCenter.shared.show("Playlist ajoutée à la bibliothèque", symbol: "heart.fill")
            }
        } label: {
            Label(saved ? "Retirer de la bibliothèque" : "Ajouter à la bibliothèque", systemImage: saved ? "heart.fill" : "heart")
                .labelStyle(.iconOnly)
        }
        .monoSecondaryButtonStyle()
        .accessibilityLabel(saved ? "Retirer de la bibliothèque" : "Ajouter à la bibliothèque")
    }
}

/// A hearthis.at set as a card: tapping plays it, then the shelf's next sets.
struct SetCard: View {
    @Environment(PlayerController.self) private var player
    let set: DJSet
    let shelf: [DJSet]

    var body: some View {
        Button {
            let i = shelf.firstIndex(of: set) ?? 0
            player.play(shelf.map(\.track), startAt: i)
        } label: {
            VStack(alignment: .leading, spacing: 4 * Metrics.scale) {
                ArtworkView(url: set.artworkURL, cornerRadius: HomeMetrics.posterRadius)
                    .modifier(FocusRing())
                    .overlay(alignment: .bottomTrailing) {
                        Text(Self.length(set.duration))
                            .font(MonoFont.caption)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.black.opacity(0.7), in: Capsule())
                            .padding(6 * Metrics.scale)
                    }
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                    .padding(.bottom, 8 * Metrics.scale)
                Text(set.title)
                    .font(MonoFont.body.weight(.semibold))
                    .foregroundStyle(Mono.foreground)
                    .lineLimit(1)
                Text([set.artist, set.genre].compactMap { $0 }.joined(separator: " · "))
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
                    .lineLimit(1)
            }
            .frame(width: Metrics.cardWidth, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(MonoCardButtonStyle())
        .contextMenu {
            TrackMenu(track: set.track)
            #if !os(tvOS)
            if let url = set.pageURL {
                Link(destination: url) { Label("Ouvrir sur hearthis.at", systemImage: "safari") }
            }
            #endif
        }
    }

    /// "1 h 15" or "48 min".
    static func length(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        return minutes >= 60 ? String(format: "%d h %02d", minutes / 60, minutes % 60) : "\(minutes) min"
    }
}


/// An Audiomack song from a search: plays the shelf from it, from Audiomack.
struct AudiomackCard: View {
    let song: AudiomackSong
    let shelf: [AudiomackSong]

    var body: some View {
        SiteSongCard(track: song.track, artworkURL: song.artworkURL, pageURL: song.pageURL, site: "Audiomack",
                     shelf: shelf.map(\.track))
    }
}

/// A SoundCloud track from a search: plays the shelf from it, from SoundCloud.
struct SoundCloudCard: View {
    let item: SoundCloudTrack
    let shelf: [SoundCloudTrack]

    var body: some View {
        SiteSongCard(track: item.track, artworkURL: item.artworkURL, pageURL: item.pageURL, site: "SoundCloud",
                     shelf: shelf.map(\.track))
    }
}

/// A song found on a site (Audiomack, SoundCloud): tapping plays the shelf from it.
private struct SiteSongCard: View {
    @Environment(PlayerController.self) private var player
    let track: Track
    let artworkURL: URL?
    let pageURL: URL?
    let site: String
    let shelf: [Track]

    var body: some View {
        Button {
            player.play(shelf, startAt: shelf.firstIndex { $0.id == track.id } ?? 0)
        } label: {
            VStack(alignment: .leading, spacing: 4 * Metrics.scale) {
                ArtworkView(url: artworkURL, cornerRadius: HomeMetrics.posterRadius)
                    .modifier(FocusRing())
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                    .padding(.bottom, 8 * Metrics.scale)
                Text(track.title)
                    .font(MonoFont.body.weight(.semibold))
                    .foregroundStyle(Mono.foreground)
                    .lineLimit(1)
                Text(track.artistLine)
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
                    .lineLimit(1)
            }
            .frame(width: Metrics.cardWidth, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(MonoCardButtonStyle())
        .contextMenu {
            TrackMenu(track: track)
            #if !os(tvOS)
            if let pageURL {
                Link(destination: pageURL) { Label("Ouvrir sur \(site)", systemImage: "safari") }
            }
            #endif
        }
    }
}
