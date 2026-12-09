import MonochromeKit
import SwiftUI

/// A catalog playlist as a card: opens its page.
struct PlaylistCard: View {
    let playlist: CatalogPlaylist

    var body: some View {
        VStack(alignment: .leading, spacing: 4 * Metrics.scale) {
            ArtworkView(url: playlist.pictureURL)
                .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                .padding(.bottom, 8 * Metrics.scale)
            Text(playlist.title)
                .font(MonoFont.body.weight(.semibold))
                .foregroundStyle(Mono.foreground)
                .lineLimit(1)
            Text([playlist.curator, playlist.trackCount.map { "\($0) titres" }].compactMap { $0 }.joined(separator: " · "))
                .font(MonoFont.secondary)
                .foregroundStyle(Mono.mutedForeground)
                .lineLimit(1)
        }
        .frame(width: Metrics.cardWidth, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A genre as a card: its picture with its name over it.
struct GenreCard: View {
    let genre: Genre

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            ArtworkView(url: genre.pictureURL)
            LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                .clipShape(RoundedRectangle(cornerRadius: 8 * Metrics.scale))
            Text(genre.name)
                .font(MonoFont.body.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .padding(10 * Metrics.scale)
        }
        .frame(width: Metrics.cardWidth, height: Metrics.cardWidth)
        .accessibilityElement(children: .combine)
    }
}

/// A genre's charts: popular tracks, albums, artists and playlists.
struct GenreView: View {
    let genre: Genre
    @State private var feed: GenreFeed?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if let feed {
                    Shelf(title: "Albums populaires", items: feed.releases) { release in
                        NavigationLink(value: release) { ReleaseCard(release: release) }
                            .buttonStyle(MonoCardButtonStyle())
                    }
                    if !feed.tracks.isEmpty {
                        VStack(alignment: .leading, spacing: 10 * Metrics.scale) {
                            SectionHeader(title: "Titres populaires") { EmptyView() }
                                .padding(.horizontal, 12 * Metrics.scale)
                            TrackList(tracks: Array(feed.tracks.prefix(10)), numbered: false)
                        }
                        .padding(.horizontal, Metrics.pagePadding - 12 * Metrics.scale)
                    }
                    Shelf(title: "Playlists", items: feed.playlists) { playlist in
                        NavigationLink(value: playlist) { PlaylistCard(playlist: playlist) }
                            .buttonStyle(MonoCardButtonStyle())
                    }
                    Shelf(title: "Artistes", items: feed.artists) { artist in
                        NavigationLink(value: ArtistLink(id: artist.id)) { ArtistCard(name: artist.name, avatarURL: artist.avatarURL) }
                            .buttonStyle(MonoCardButtonStyle())
                    }
                } else if let error {
                    MonoMessage(symbol: "wifi.exclamationmark", title: "Genre indisponible", message: error)
                } else {
                    ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(.top, 120)
                }
            }
            .padding(.vertical, 16 * Metrics.scale)
        }
        .scrollIndicators(.hidden)
        .background(Mono.background.ignoresSafeArea())
        .navigationTitle(genre.name)
        .task {
            guard feed == nil else { return }
            do { feed = try await Catalog.shared.genreFeed(id: genre.id) }
            catch { self.error = error.localizedDescription }
        }
    }
}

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
        .navigationTitle(playlist.title)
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
                ArtworkView(url: set.artworkURL)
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
                ArtworkView(url: song.artworkURL)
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
