import EchoKit
import SwiftUI

/// The artist page (#page-artist): banner (or the blurred avatar) behind the
/// header, round avatar with a dark ring, huge name, bio, Play / Shuffle,
/// popular tracks, then the discography shelves.
struct ArtistView: View {
    @Environment(PlayerController.self) private var player
    @State private var library = LibraryStore.shared
    let artistId: String
    @State private var artist: Artist?
    @State private var error: String?
    @State private var showsAllTracks = false
    @State private var bioExpanded = false
    @State private var related: [ArtistSummary] = []
    @State private var sets: [DJSet] = []
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }
    #else
    private let compact = false
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if let a = artist {
                    header(a)
                        .padding(.horizontal, Metrics.pagePadding)
                    popular(a)
                    releasesShelf("Albums", a.albums, artist: a, filter: .albums)
                    releasesShelf("Singles et EP", a.singles, artist: a, filter: .singles)
                    releasesShelf("Compilations", a.compilations, artist: a, filter: .compilations)
                    Shelf(title: "Sets et lives · hearthis.at", items: sets) { set in
                        SetCard(set: set, shelf: sets)
                    }
                    Shelf(title: "Artistes similaires", items: related) { artist in
                        NavigationLink(value: ArtistLink(id: artist.id)) { ArtistCard(name: artist.name, avatarURL: artist.avatarURL) }
                            .buttonStyle(MonoCardButtonStyle())
                    }
                } else if let error {
                    MonoMessage(symbol: "exclamationmark.triangle", title: "Artiste indisponible", message: error)
                } else {
                    ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(.top, 120)
                }
            }
            .padding(.top, 16 * Metrics.scale)
            .padding(.bottom, 32 * Metrics.scale)
        }
        .scrollIndicators(.hidden)
        .background { PageBackdrop(url: artist?.bannerURL ?? artist?.avatarURL) }
        .modifier(ScrollRevealedTitle(title: artist?.name ?? "", after: 400))
        #if !os(tvOS)
        .toolbar {
            if let url = DeepLink.artist(artistId).webURL {
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: url, subject: Text(artist?.name ?? "")) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Partager")
                }
            }
        }
        #endif
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            guard artist == nil else { return }
            do { artist = try await Catalog.shared.artist(id: artistId) }
            catch { self.error = error.localizedDescription }
            async let similar = try? await Catalog.shared.relatedArtists(of: artistId)
            if let name = artist?.name { sets = await HearthisSource.shared.sets(of: name) }
            related = await similar ?? []
        }
    }

    // MARK: Header

    @ViewBuilder
    private func header(_ a: Artist) -> some View {
        let avatar = ArtworkView(url: a.avatarURL, circle: true, placeholderSymbol: "person.fill")
            .frame(width: Metrics.headerArtwork * (compact ? 0.75 : 1), height: Metrics.headerArtwork * (compact ? 0.75 : 1))
            .overlay(Circle().stroke(Mono.background, lineWidth: 4 * Metrics.scale))
            .shadow(color: .black.opacity(0.6), radius: 32, y: 12)
        if compact {
            VStack(alignment: .leading, spacing: 20) {
                avatar.frame(maxWidth: .infinity)
                info(a)
            }
        } else {
            HStack(alignment: .bottom, spacing: 32 * Metrics.scale) {
                avatar
                info(a)
                Spacer(minLength: 0)
            }
        }
    }

    private func info(_ a: Artist) -> some View {
        VStack(alignment: .leading, spacing: 10 * Metrics.scale) {
            Text("ARTISTE")
                .font(MonoFont.eyebrow)
                .tracking(1)
                .foregroundStyle(Mono.foreground.opacity(0.85))
            Text(a.name)
                .font(Format.heroFont(for: a.name))
                .tracking(-0.5)
                .foregroundStyle(Mono.foreground)
                .lineLimit(2)
                .minimumScaleFactor(0.5)
                .shadow(color: .black.opacity(0.5), radius: 12, y: 2)
            let count = a.albums.count + a.singles.count + a.compilations.count
            if count > 0 {
                Text(count > 1 ? "\(count) sorties" : "1 sortie")
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
            }
            if let bio = Self.cleanBio(a.bio) {
                bioView(bio)
            }
            HStack(spacing: 10 * Metrics.scale) {
                Button { player.play(a.topTracks) } label: { Label("Lire", systemImage: "play.fill").lineLimit(1).fixedSize() }
                    .buttonStyle(MonoPrimaryButtonStyle())
                    .disabled(a.topTracks.isEmpty)
                Button { player.playShuffled(a.topTracks) } label: {
                    Label("Aléatoire", systemImage: "shuffle").labelStyle(CompactLabelStyle(iconOnly: compact))
                }
                    .monoSecondaryButtonStyle()
                    .accessibilityLabel("Aléatoire")
                    .disabled(a.topTracks.count < 2)
                Button { player.startRadio(artist: ArtistRef(id: a.id, name: a.name)) } label: {
                    Label("Radio", systemImage: "dot.radiowaves.left.and.right").labelStyle(CompactLabelStyle(iconOnly: compact))
                }
                .monoSecondaryButtonStyle()
                .accessibilityLabel("Radio")
                .disabled(player.isStartingRadio)
                let following = library.library.isFollowing(a.id)
                Button {
                    library.update { $0.toggleFollow(FollowedArtist(id: a.id, name: a.name, avatarURL: a.avatarURL)) }
                } label: {
                    Label(following ? "Suivi" : "Suivre", systemImage: following ? "checkmark" : "plus").lineLimit(1).fixedSize()
                }
                .monoSecondaryButtonStyle()
            }
            .padding(.top, 8 * Metrics.scale)
        }
    }

    @ViewBuilder
    private func bioView(_ bio: String) -> some View {
        let text = Text(bio)
            .font(MonoFont.secondary)
            .foregroundStyle(Mono.mutedForeground)
            .lineLimit(bioExpanded ? nil : 3)
            .frame(maxWidth: 640 * Metrics.scale, alignment: .leading)
        #if os(tvOS)
        // A focusable block: select to expand.
        Button { bioExpanded.toggle() } label: { text }
            .buttonStyle(.plain)
        #else
        VStack(alignment: .leading, spacing: 4) {
            text
            Button(bioExpanded ? "Moins" : "Plus") { withAnimation { bioExpanded.toggle() } }
                .buttonStyle(.plain)
                .font(MonoFont.secondary.weight(.semibold))
                .foregroundStyle(Mono.foreground)
        }
        #endif
    }

    /// The catalog's bios carry inline markup ("[wimpLink artistId=…]Name[/wimpLink]", <br/>).
    static func cleanBio(_ raw: String?) -> String? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        s = s.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\[/?[A-Za-z]+[^\]]*\]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    // MARK: Sections

    @ViewBuilder
    private func popular(_ a: Artist) -> some View {
        if !a.topTracks.isEmpty {
            VStack(alignment: .leading, spacing: 10 * Metrics.scale) {
                SectionHeader(title: "Populaires") {
                    if a.topTracks.count > 5 {
                        Button(showsAllTracks ? "Afficher moins" : "Afficher plus") {
                            withAnimation(.easeInOut(duration: 0.25)) { showsAllTracks.toggle() }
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
                // Playing from here queues every popular track, shown or not.
                PopularTrackList(tracks: a.topTracks, visible: showsAllTracks ? a.topTracks.count : 5)
            }
            .padding(.horizontal, Metrics.pagePadding - 12 * Metrics.scale)
        }
    }

    private func releasesShelf(_ title: String, _ releases: [Release], artist: Artist, filter: Discography.Filter) -> some View {
        // A shelf longer than a screen gets the full, sortable page.
        let seeAll = releases.count > 6 ? AnyView(DiscographyView(artist: artist, filter: filter)) : nil
        return Shelf(title: title, items: releases, seeAll: seeAll) { r in
            NavigationLink(value: r) { ReleaseCard(release: r, showsArtist: false) }
                .buttonStyle(MonoCardButtonStyle())
        }
    }
}

/// Top tracks with covers, the first `visible` of them shown.
private struct PopularTrackList: View {
    @Environment(PlayerController.self) private var player
    let tracks: [Track]
    let visible: Int

    var body: some View {
        LazyVStack(spacing: 2 * Metrics.scale) {
            ForEach(Array(tracks.prefix(visible).enumerated()), id: \.offset) { i, track in
                Button { player.play(tracks, startAt: i) } label: { TrackRow(track: track, leading: .artwork) }
                    .buttonStyle(MonoRowButtonStyle())
            }
        }
    }
}
