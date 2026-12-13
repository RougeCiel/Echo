import EchoKit
import SwiftUI

/// A genre's page: a banner in its colour with its picture, Play / Shuffle of
/// its chart, the chart numbered, then its popular albums, playlists and artists.
struct GenreView: View {
    @Environment(PlayerController.self) private var player
    let genre: Genre
    @State private var feed: GenreFeed?
    @State private var error: String?
    @State private var showsAll = false

    private var tracks: [Track] { feed?.tracks ?? [] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                banner
                    .padding(.horizontal, Metrics.pagePadding)
                if let feed {
                    chart
                    Shelf(title: "Albums populaires", items: feed.releases) { release in
                        NavigationLink(value: release) { PosterCard(release: release, width: HomeMetrics.largePoster) }
                            .buttonStyle(MonoTileButtonStyle())
                    }
                    Shelf(title: "Playlists", items: feed.playlists) { playlist in
                        NavigationLink(value: playlist) { PosterCard(playlist: playlist) }
                            .buttonStyle(MonoTileButtonStyle())
                    }
                    Shelf(title: "Artistes", items: feed.artists) { artist in
                        NavigationLink(value: ArtistLink(id: artist.id)) { PosterCard(artist: artist) }
                            .buttonStyle(MonoTileButtonStyle())
                    }
                } else if let error {
                    VStack(spacing: 14 * Metrics.scale) {
                        MonoMessage(symbol: "wifi.exclamationmark", title: "Genre indisponible", message: error)
                        Button("Réessayer") { Task { await load() } }
                            .monoSecondaryButtonStyle()
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(.top, 60)
                }
            }
            .padding(.top, 12 * Metrics.scale)
            .padding(.bottom, 32 * Metrics.scale)
        }
        .scrollIndicators(.hidden)
        .background { backdrop }
        .modifier(ScrollRevealedTitle(title: genre.name, after: 200))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { if feed == nil { await load() } }
    }

    private func load() async {
        error = nil
        do { feed = try await Catalog.shared.genreFeed(id: genre.id) }
        catch { self.error = error.localizedDescription }
    }

    // MARK: Pieces

    private var backdrop: some View {
        let color = GenrePalette.color(for: genre)
        return ZStack(alignment: .top) {
            Mono.background
            LinearGradient(stops: [.init(color: color.opacity(0.55), location: 0),
                                   .init(color: color.opacity(0.18), location: 0.5),
                                   .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 560 * Metrics.scale)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    /// The genre's picture filling a wide card, its colour coming in from the
    /// left under the name.
    private var banner: some View {
        let color = GenrePalette.color(for: genre)
        let shape = RoundedRectangle(cornerRadius: HomeMetrics.heroRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 18 * Metrics.scale) {
            ZStack(alignment: .bottomLeading) {
                Color.clear.overlay {
                    if let url = genre.pictureURL {
                        CachedImage(url: url, size: 1000) { Mono.secondary }
                    }
                }
                LinearGradient(stops: [.init(color: color, location: 0),
                                       .init(color: color.opacity(0.85), location: 0.3),
                                       .init(color: color.opacity(0), location: 0.75)],
                               startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 4 * Metrics.scale) {
                    Text("Genre")
                        .font(MonoFont.eyebrow)
                        .textCase(.uppercase)
                        .tracking(0.8)
                        .foregroundStyle(.white.opacity(0.8))
                    Text(genre.name)
                        .font(Format.heroFont(for: genre.name))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                    Text("Les titres, albums et artistes les plus écoutés")
                        .font(MonoFont.secondary)
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(2)
                }
                .frame(maxWidth: 460 * Metrics.scale, alignment: .leading)
                .padding(22 * Metrics.scale)
            }
            .frame(height: 230 * Metrics.scale)
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.08), lineWidth: 1) }
            .shadow(color: color.opacity(0.35), radius: 24, y: 12)

            HStack(spacing: 10 * Metrics.scale) {
                Button { player.play(tracks) } label: { Label("Lire le top", systemImage: "play.fill") }
                    .buttonStyle(MonoPrimaryButtonStyle())
                Button { player.playShuffled(tracks) } label: { Label("Aléatoire", systemImage: "shuffle") }
                    .monoSecondaryButtonStyle()
            }
            .disabled(tracks.isEmpty)
        }
    }

    @ViewBuilder
    private var chart: some View {
        if !tracks.isEmpty {
            VStack(alignment: .leading, spacing: 10 * Metrics.scale) {
                SectionHeader(title: "Top \(tracks.count)") {
                    if tracks.count > 10 {
                        Button(showsAll ? "Réduire" : "Tout afficher") {
                            withAnimation(.easeInOut(duration: 0.25)) { showsAll.toggle() }
                        }
                        .font(MonoFont.secondary.weight(.semibold))
                        .foregroundStyle(Mono.mutedForeground)
                        #if os(tvOS)
                        .monoSecondaryButtonStyle()
                        #else
                        .buttonStyle(.plain)
                        #endif
                    }
                }
                .padding(.horizontal, 12 * Metrics.scale)
                TrackList(tracks: showsAll ? tracks : Array(tracks.prefix(10)), numbered: false, ranked: true)
            }
            .padding(.horizontal, Metrics.pagePadding - 12 * Metrics.scale)
        }
    }
}

/// The search page with no query (Spotify's "Parcourir tout"): every genre
/// as a coloured tile.
struct BrowseView: View {
    @State private var model = HomeModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14 * Metrics.scale) {
            SectionHeader("Parcourir tout")
                .padding(.horizontal, Metrics.pagePadding)
            if model.genres.isEmpty {
                ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(.top, 60)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: HomeMetrics.browseTileMinimum), spacing: 12 * Metrics.scale)],
                          spacing: 12 * Metrics.scale) {
                    ForEach(model.genres) { genre in
                        NavigationLink(value: genre) { GenreTile(genre: genre) }
                            .buttonStyle(MonoTileButtonStyle(focusScale: 1.05))
                    }
                }
                .padding(.horizontal, Metrics.pagePadding)
            }
        }
        .task { await model.loadGenres() }
    }
}
