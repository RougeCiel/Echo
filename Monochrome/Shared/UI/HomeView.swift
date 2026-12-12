import MonochromeKit
import SwiftUI

/// The search page with no query: recent listens, new releases from followed
/// artists, the catalog's selection and charts.
struct HomeView: View {
    @Environment(PlayerController.self) private var player
    @State private var model = HomeModel.shared
    @State private var store = LibraryStore.shared
    @State private var showsAllTop = false

    /// The same song heard from two releases shows once.
    private var recent: [Track] {
        var seen = Set<String>()
        return store.library.recentTracks(limit: 30)
            .filter { seen.insert(TextNormalizer.songKey(title: $0.title, artist: $0.primaryArtist)).inserted }
            .prefix(20).map { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
            Shelf(title: "Écoutés récemment", items: recent) { track in
                TrackCard(track: track) {
                    if let i = recent.firstIndex(of: track) { player.play(recent, startAt: i) }
                }
            }
            Shelf(title: "Nouveautés de vos artistes", items: model.followedReleases) { release in
                NavigationLink(value: release) { ReleaseCard(release: release) }
                    .buttonStyle(MonoCardButtonStyle())
            }
            Shelf(title: "Artistes à découvrir", items: model.recommended) { artist in
                NavigationLink(value: ArtistLink(id: artist.id)) { ArtistCard(name: artist.name, avatarURL: artist.avatarURL) }
                    .buttonStyle(MonoCardButtonStyle())
            }
            if let feed = model.feed {
                Shelf(title: "Sélection de la rédaction", items: feed.selection) { release in
                    NavigationLink(value: release) { ReleaseCard(release: release) }
                        .buttonStyle(MonoCardButtonStyle())
                }
                topTracks(feed.topTracks)
                Shelf(title: "Albums populaires", items: feed.topReleases) { release in
                    NavigationLink(value: release) { ReleaseCard(release: release) }
                        .buttonStyle(MonoCardButtonStyle())
                }
                Shelf(title: "Artistes populaires", items: feed.topArtists) { artist in
                    NavigationLink(value: ArtistLink(id: artist.id)) { ArtistCard(name: artist.name, avatarURL: artist.avatarURL) }
                        .buttonStyle(MonoCardButtonStyle())
                }
                Shelf(title: "Playlists du moment", items: feed.playlists) { playlist in
                    NavigationLink(value: playlist) { PlaylistCard(playlist: playlist) }
                        .buttonStyle(MonoCardButtonStyle())
                }
                Shelf(title: "Sets du moment · hearthis.at", items: model.sets) { set in
                    SetCard(set: set, shelf: model.sets)
                }
                Shelf(title: "Explorer par genre", items: model.genres) { genre in
                    NavigationLink(value: genre) { GenreCard(genre: genre) }
                        .buttonStyle(MonoCardButtonStyle())
                }
            } else if let error = model.error {
                VStack(spacing: 14 * Metrics.scale) {
                    MonoMessage(symbol: "wifi.exclamationmark", title: "Accueil indisponible", message: error)
                    Button("Réessayer") { Task { await model.load(force: true) } }
                        .monoSecondaryButtonStyle()
                }
                .frame(maxWidth: .infinity)
                .padding(.top, recent.isEmpty ? 60 : 0)
            } else {
                ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(.top, 60)
            }
        }
        .task { await model.load() }
        .task(id: Recommender.seeds(store.library).map(\.id)) {
            await model.loadRecommendations(store.library)
        }
        .task(id: store.library.followedArtists.map(\.item.id)) {
            await model.loadFollowedReleases(store.library.followedArtists.map(\.item))
        }
    }

    @ViewBuilder
    private func topTracks(_ tracks: [Track]) -> some View {
        if !tracks.isEmpty {
            VStack(alignment: .leading, spacing: 10 * Metrics.scale) {
                SectionHeader(title: "Titres populaires") {
                    if tracks.count > 5 {
                        Button(showsAllTop ? "Réduire" : "Tout afficher") {
                            withAnimation(.easeInOut(duration: 0.2)) { showsAllTop.toggle() }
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
                TrackList(tracks: showsAllTop ? tracks : Array(tracks.prefix(5)), numbered: false)
            }
            .padding(.horizontal, Metrics.pagePadding - 12 * Metrics.scale)
        }
    }
}

/// A track as a card (cover, title, artist): tapping plays it.
struct TrackCard: View {
    let track: Track
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4 * Metrics.scale) {
                ArtworkView(url: track.artworkURL)
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                    .padding(.bottom, 8 * Metrics.scale)
                Text(track.title)
                    .font(MonoFont.body.weight(.semibold))
                    .foregroundStyle(Mono.foreground)
                    .lineLimit(1)
                Text(track.artists.map(\.name).joined(separator: ", "))
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
                    .lineLimit(1)
            }
            .frame(width: Metrics.cardWidth, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(MonoCardButtonStyle())
        .contextMenu { TrackMenu(track: track) }
    }
}

/// The home page's catalog data, kept across visits and refreshed after a while.
@MainActor
@Observable
final class HomeModel {
    static let shared = HomeModel()

    private(set) var feed: HomeFeed?
    private(set) var error: String?
    private(set) var followedReleases: [Release] = []
    private(set) var recommended: [ArtistSummary] = []
    private(set) var genres: [Genre] = []
    private(set) var sets: [DJSet] = []
    private var recommendedKey: [String] = []

    private var loadedAt: Date?
    private var followedKey: [String] = []
    private var followedAt: Date?
    private static let refreshAfter: TimeInterval = 30 * 60
    /// Releases newer than this count as new.
    private static let newWindow: TimeInterval = 90 * 24 * 3600
    /// Artists checked, most recently followed first (Deezer allows 50 requests per 5 s).
    private static let followedLimit = 24
    private nonisolated static let perArtist = 3

    func load(force: Bool = false) async {
        if !force, feed != nil, let loadedAt, Date().timeIntervalSince(loadedAt) < Self.refreshAfter { return }
        if force { error = nil }
        do {
            let f = try await Catalog.shared.home()
            feed = f
            if genres.isEmpty { genres = (try? await Catalog.shared.genres()) ?? [] }
            sets = await HearthisSource.shared.popular()
            error = nil
            loadedAt = Date()
        } catch {
            if feed == nil { self.error = error.localizedDescription }
        }
    }

    /// Artists similar to the ones the library is most about.
    func loadRecommendations(_ library: UserLibrary) async {
        let seeds = Recommender.seeds(library)
        let key = seeds.map(\.id)
        guard key != recommendedKey else { return }
        guard !seeds.isEmpty else { recommended = []; recommendedKey = key; return }
        let related = await withTaskGroup(of: [ArtistSummary].self) { group in
            for seed in seeds { group.addTask { (try? await Catalog.shared.relatedArtists(of: seed.id)) ?? [] } }
            var all: [[ArtistSummary]] = []
            for await list in group { all.append(list) }
            return all
        }
        if Task.isCancelled { return }
        recommended = Recommender.artists(related: related, known: Recommender.known(library))
        recommendedKey = key
    }

    func loadFollowedReleases(_ artists: [FollowedArtist]) async {
        let picked = Array(artists.prefix(Self.followedLimit))
        let key = picked.map(\.id)
        if key == followedKey, let followedAt, Date().timeIntervalSince(followedAt) < Self.refreshAfter { return }
        guard !picked.isEmpty else {
            followedReleases = []
            followedKey = key
            return
        }
        let cutoff = Date().addingTimeInterval(-Self.newWindow)
        var found: [Release] = []
        // A few at a time: stays well under Deezer's quota.
        for chunk in stride(from: 0, to: picked.count, by: 4).map({ Array(picked[$0..<min($0 + 4, picked.count)]) }) {
            await withTaskGroup(of: [Release].self) { group in
                for artist in chunk {
                    group.addTask {
                        let releases = (try? await Catalog.shared.latestReleases(of: ArtistRef(id: artist.id, name: artist.name))) ?? []
                        // Newest first: a prolific artist's run of singles stays short.
                        return Array(releases.filter { ($0.releaseDate ?? .distantPast) >= cutoff }.prefix(Self.perArtist))
                    }
                }
                for await releases in group { found += releases }
            }
            if Task.isCancelled { return }
        }
        var seen = Set<String>()
        followedReleases = found
            .filter { seen.insert($0.id).inserted }
            .sorted { ($0.releaseDate ?? .distantPast) > ($1.releaseDate ?? .distantPast) }
        followedKey = key
        followedAt = Date()
    }
}
