import EchoKit
import SwiftUI

/// A catalog playlist's page: its tracks, to play or shuffle, and to keep
/// in the library (a copy, updated only when asked).
struct CatalogPlaylistView: View {
    @Environment(PlayerController.self) private var player
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }
    /// A phone on its side: too low for a cover above the text.
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var headerShape: TrackPageHeaderShape { TrackPageHeaderShape(compactWidth: compact, compactHeight: verticalSizeClass == .compact) }
    #else
    private let compact = false
    private let headerShape = TrackPageHeaderShape.beside
    #endif
    let playlist: CatalogPlaylist
    @State private var tracks: [Track]?
    @State private var error: String?
    @State private var store = LibraryStore.shared
    @State private var confirmRemove = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20 * Metrics.scale) {
                header
                if let tracks {
                    TrackList(tracks: tracks, numbered: false)
                        .padding(.horizontal, Metrics.pagePadding - 12 * Metrics.scale)
                } else if let error {
                    MonoMessage(symbol: "wifi.exclamationmark", title: "Playlist indisponible", message: error,
                                retry: { Task { await load() } })
                } else {
                    ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(.top, 60)
                }
            }
            .padding(.vertical, 16 * Metrics.scale)
            .scrollingBackdrop(url: playlist.pictureURL)
        }
        .detailPageBackground(url: playlist.pictureURL)
        .modifier(ScrollRevealedTitle(title: playlist.title, after: headerShape.titleScroll(cover: Metrics.headerArtwork * 0.7)))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await load() }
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

    /// The cover, then the name and the buttons, as on the library's playlists.
    private var header: some View {
        headerShape.layout {
            ArtworkView(url: playlist.pictureURL)
                .frame(width: coverSide, height: coverSide)
                .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                .frame(maxWidth: headerShape == .stacked ? .infinity : nil)
            VStack(alignment: .leading, spacing: 14 * Metrics.scale) {
                Text("PLAYLIST DEEZER").font(MonoFont.eyebrow).tracking(1).foregroundStyle(Mono.foreground.opacity(0.85))
                Text(playlist.title)
                    .font(Format.heroFont(for: playlist.title))
                    .foregroundStyle(Mono.foreground)
                    .lineLimit(2)
                    .minimumScaleFactor(0.5)
                if let curator = playlist.curator {
                    Text("Par \(curator)").font(MonoFont.body).foregroundStyle(Mono.foreground.opacity(0.85))
                }
                if let count = playlist.trackCount ?? tracks?.count {
                    Text(Format.titles(count)).font(MonoFont.secondary).foregroundStyle(Mono.foreground.opacity(0.7))
                }
                if let tracks { actions(tracks) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Metrics.pagePadding)
    }

    private var coverSide: CGFloat { headerShape.coverSide(Metrics.headerArtwork * 0.7) }

    private func actions(_ tracks: [Track]) -> some View {
        // A narrow phone has no room for every title, with the heart.
        FittedActionRow(titled: !compact, spacing: 10) {
            Button { player.play(tracks) } label: { Label("Lire", systemImage: "play.fill").lineLimit(1) }
                .buttonStyle(MonoPrimaryButtonStyle())
                .initialFocus()
        } others: { iconOnly in
            Button { player.playShuffled(tracks) } label: {
                Label("Aléatoire", systemImage: "shuffle").labelStyle(CompactLabelStyle(iconOnly: iconOnly))
            }
            .monoSecondaryButtonStyle()
            .monoIconLabel("Aléatoire")
            saveButton(tracks)
            Menu {
                FlowMenuItem(tracks: tracks)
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
                MonoMoreLabel()
            }
            .monoMoreMenuStyle()
            .monoIconLabel("Plus")
            .learnsTempos(of: tracks)
        }
        .disabled(tracks.isEmpty)
    }

    private func load() async {
        guard tracks == nil else { return }
        error = nil
        do { tracks = try await Catalog.shared.playlistTracks(id: playlist.id) }
        catch { self.error = error.localizedDescription }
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
                .labelStyle(CompactLabelStyle(iconOnly: true))
        }
        .monoSecondaryButtonStyle()
        .monoIconLabel(saved ? "Retirer de la bibliothèque" : "Ajouter à la bibliothèque")
    }
}

/// A DJ set as a card (hearthis.at, YouTube): tapping plays it, then the shelf's next sets.
struct SetCard: View {
    @Environment(PlayerController.self) private var player
    let track: Track
    let shelf: [Track]
    /// The channel or artist, then the genre or the views.
    let detail: String
    let shortDetail: String
    /// The set's page on its site, and the menu item that opens it (not on Apple TV).
    let page: (url: URL, label: String)?

    init(set: DJSet, shelf: [DJSet]) {
        track = set.track
        self.shelf = shelf.map(\.track)
        detail = [set.artist, set.genre].compactMap { $0 }.joined(separator: " · ")
        shortDetail = set.artist
        page = set.pageURL.map { ($0, "Ouvrir sur hearthis.at") }
    }

    init(set: YouTubeSet, shelf: [YouTubeSet]) {
        track = set.track
        self.shelf = shelf.map(\.track)
        detail = [set.channel, set.views.map(Self.views)].compactMap { $0 }.joined(separator: " · ")
        shortDetail = set.channel
        page = (set.pageURL, "Ouvrir sur YouTube")
    }

    var body: some View {
        Button {
            let i = shelf.firstIndex { $0.id == track.id } ?? 0
            player.play(shelf, startAt: i)
        } label: {
            VStack(alignment: .leading, spacing: 4 * Metrics.scale) {
                ArtworkView(url: track.artworkURL, cornerRadius: HomeMetrics.posterRadius)
                    .frame(width: Metrics.cardWidth, height: Metrics.cardWidth)
                    .modifier(FocusRing())
                    .overlay(alignment: .bottomTrailing) {
                        Text(Self.length(track.duration))
                            .font(MonoFont.caption)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.black.opacity(0.7), in: Capsule())
                            .padding(6 * Metrics.scale)
                    }
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                    .padding(.bottom, 8 * Metrics.scale)
                CardTexts(name: track.title, detail: detail, shortDetail: shortDetail, reservesLines: true)
            }
            .frame(width: Metrics.cardWidth, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(MonoCardButtonStyle())
        .contextMenu {
            TrackMenu(track: track)
            #if !os(tvOS)
            if let page {
                Link(destination: page.url) { Label(page.label, systemImage: "safari") }
            }
            #endif
        }
    }

    /// "1,2 M vues", "870 k vues".
    static func views(_ count: Int) -> String {
        let number = count.formatted(.number.notation(.compactName).locale(Locale(identifier: "fr_FR")))
        return "\(number) \(count > 1 ? "vues" : "vue")"
    }

    /// "1 h 15" or "48 min".
    static func length(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        return minutes >= 60 ? String(format: "%d h %02d", minutes / 60, minutes % 60) : "\(minutes) min"
    }
}

/// A SoundCloud track from a search: plays the shelf from it, from SoundCloud.
struct SoundCloudCard: View {
    @Environment(PlayerController.self) private var player
    let item: SoundCloudTrack
    let shelf: [SoundCloudTrack]

    private var track: Track { item.track }

    var body: some View {
        Button {
            player.play(shelf.map(\.track), startAt: shelf.firstIndex { $0.track.id == track.id } ?? 0)
        } label: {
            VStack(alignment: .leading, spacing: 4 * Metrics.scale) {
                ArtworkView(url: item.artworkURL, cornerRadius: HomeMetrics.posterRadius)
                    .frame(width: Metrics.cardWidth, height: Metrics.cardWidth)
                    .modifier(FocusRing())
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                    .padding(.bottom, 8 * Metrics.scale)
                CardTexts(name: track.title, detail: track.artistLine, reservesLines: true)
            }
            .frame(width: Metrics.cardWidth, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(MonoCardButtonStyle())
        .contextMenu {
            TrackMenu(track: track)
            #if !os(tvOS)
            if let pageURL = item.pageURL {
                Link(destination: pageURL) { Label("Ouvrir sur SoundCloud", systemImage: "safari") }
            }
            #endif
        }
    }
}
