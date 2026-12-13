import EchoKit
import SwiftUI

/// A catalog playlist's page: its tracks, to play or shuffle.
struct CatalogPlaylistView: View {
    @Environment(PlayerController.self) private var player
    let playlist: CatalogPlaylist
    @State private var tracks: [Track]?
    @State private var error: String?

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
                    }
                }
                .padding(.horizontal, Metrics.pagePadding)
                if let tracks {
                    HStack(spacing: 10) {
                        Button { player.play(tracks) } label: { Label("Lire", systemImage: "play.fill") }
                            .buttonStyle(MonoPrimaryButtonStyle())
                        Button { player.playShuffled(tracks) } label: { Label("Aléatoire", systemImage: "shuffle") }
                            .monoSecondaryButtonStyle()
                        Menu {
                            QueueMenuItems(tracks: tracks)
                            Button { LibraryStore.shared.addToPlaylist(tracks) } label: {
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
    @Environment(PlayerController.self) private var player
    let song: AudiomackSong
    let shelf: [AudiomackSong]

    var body: some View {
        Button {
            player.play(shelf.map(\.track), startAt: shelf.firstIndex(of: song) ?? 0)
        } label: {
            VStack(alignment: .leading, spacing: 4 * Metrics.scale) {
                ArtworkView(url: song.artworkURL, cornerRadius: HomeMetrics.posterRadius)
                    .modifier(FocusRing())
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                    .padding(.bottom, 8 * Metrics.scale)
                Text(song.title)
                    .font(MonoFont.body.weight(.semibold))
                    .foregroundStyle(Mono.foreground)
                    .lineLimit(1)
                Text(song.artist)
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
                    .lineLimit(1)
            }
            .frame(width: Metrics.cardWidth, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(MonoCardButtonStyle())
        .contextMenu {
            TrackMenu(track: song.track)
            #if !os(tvOS)
            if let url = song.pageURL {
                Link(destination: url) { Label("Ouvrir sur Audiomack", systemImage: "safari") }
            }
            #endif
        }
    }
}
