import EchoKit
import SwiftUI

/// The artist page, as in Music: the artist's photo full width at the top,
/// the name and Play over its foot, then Shuffle / Radio / Follow, the bio,
/// popular tracks and the discography shelves. The photo fades into its own
/// blurred wash, and grows when the page is pulled down.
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
    /// The page's size: the photo's height follows it.
    @State private var pageSize: CGSize = .zero
    /// The faces in the photo, and whether they were looked for: it waits for
    /// them over its blurred wash, not to move once shown.
    @State private var faces: PhotoFaces.Span?
    /// The safe area's sides: `width` the leading one, `height` the trailing one.
    @State private var sides = CGSize.zero
    @State private var framed = false
    @Environment(\.displayScale) private var displayScale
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
                    VStack(alignment: .leading, spacing: 16 * Metrics.scale) {
                        hero(a)
                        info(a).padding(.horizontal, Metrics.pagePadding + Self.sideInset)
                    }
                    Group {
                        popular(a)
                        releasesShelf("Albums", a.albums, artist: a, filter: .albums)
                        releasesShelf("Singles et EP", a.singles, artist: a, filter: .singles)
                        releasesShelf("Compilations", a.compilations, artist: a, filter: .compilations)
                        Shelf(title: "Sets et lives · hearthis.at", items: sets) { set in
                            SetCard(set: set, shelf: sets)
                        }
                        Shelf(title: "Artistes similaires", items: related) { artist in
                            NavigationLink(value: ArtistLink(id: artist.id)) { ArtistCard(name: artist.name, avatarURL: artist.avatarURL, id: artist.id) }
                                .buttonStyle(MonoCardButtonStyle())
                        }
                    }
                    .padding(.horizontal, Self.sideInset)
                } else if let error {
                    MonoMessage(symbol: "wifi.exclamationmark", title: "Artiste indisponible", message: error,
                                retry: { Task { await load() } })
                        .padding(.top, 120)
                } else {
                    ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(.top, 220)
                }
            }
            .padding(.bottom, 32 * Metrics.scale)
        }
        .scrollIndicators(.hidden)
        // The photo runs up under the navigation bar (and, on a TV, to the
        // screen's sides: `sideInset` keeps the rest within the safe area).
        #if os(tvOS)
        // Measured inside the safe area ignored: the photo is the screen's
        // width, not the safe area's (a dark band and a cut Play disc on the
        // right otherwise).
        .onGeometryChange(for: CGSize.self) { $0.size } action: { pageSize = $0 }
        .ignoresSafeArea(edges: [.top, .horizontal])
        #else
        #if os(iOS)
        // Not on the Mac: its toolbar is a flat band, which cut across the
        // faces, and the scroll bar ran up beside the share button.
        .ignoresSafeArea(edges: .top)
        #endif
        #if os(iOS)
        // With the bar's height, under which the photo runs.
        .onGeometryChange(for: CGSize.self) {
            // And the player bar's: the photo shrank when it came up.
            CGSize(width: $0.size.width, height: $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom)
        } action: { pageSize = $0 }
        // A phone on its side: the photo runs to the screen's edges.
        .onGeometryChange(for: CGSize.self) {
            CGSize(width: $0.safeAreaInsets.leading, height: $0.safeAreaInsets.trailing)
        } action: { sides = $0 }
        #else
        .onGeometryChange(for: CGSize.self) { $0.size } action: { pageSize = $0 }
        #endif
        #endif
        .background { Mono.background.ignoresSafeArea() }
        .modifier(ScrollRevealedTitle(title: artist?.name ?? "", after: heroHeight - 90, overPhoto: true))
        #if !os(tvOS)
        .toolbar {
            if let artist, let url = DeepLink.artist(artistId).webURL {
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: url, subject: Text(artist.name), preview: .titled(artist.name, artwork: artist.avatarURL)) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .monoIconLabel("Partager")
                }
            }
        }
        #endif
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await load() }
    }

    private func load() async {
        guard artist == nil else { return }
        error = nil
        do { artist = try await Catalog.shared.artist(id: artistId) }
        catch { self.error = error.localizedDescription }
        async let similar = try? await Catalog.shared.relatedArtists(of: artistId)
        if let name = artist?.name { sets = await HearthisSource.shared.sets(of: name) }
        related = await similar ?? []
    }

    /// The TV's horizontal safe area, which the page ignores for the photo
    /// to run edge to edge; everything else keeps clear of it.
    #if os(tvOS)
    private static let sideInset: CGFloat = 80
    #else
    private static let sideInset: CGFloat = 0
    #endif

    // MARK: Header

    /// Square on a phone, as tall as the photo allows; a wide band elsewhere.
    private var heroHeight: CGFloat {
        let width = pageSize.width, height = pageSize.height
        guard width > 0, height > 0 else { return 400 * Metrics.scale }
        if compact { return min(width, height * 0.52) }
        #if os(iOS)
        // An iPad upright: 40 % of its width left half a face.
        return min(max(width * 0.4, 400), height * 0.62)
        #else
        return min(max(width * 0.4, 340 * Metrics.scale), height * 0.62)
        #endif
    }

    private func hero(_ a: Artist) -> some View {
        let height = heroHeight
        let width = max(pageSize.width, 1) + sides.width + sides.height
        return GeometryReader { geo in
            // Pulled down past the top: the photo grows into the gap.
            let top = geo.frame(in: .scrollView).minY
            let pull = max(0, top)
            let shown = height + pull
            // A little larger than the page: the frame some photos have
            // stays out of it.
            let side = max(width, shown) * 1.04
            let fitting = PhotoFaces.fits(faces, side: max(width, height) * 1.04, shown: height)
            let url = a.bannerURL ?? a.avatarURL
            // The photo blurred, behind it and below: the sharp photo fades
            // into it, and it into the page. Scrolls away with the photo.
            // Where the sharp one is, then its reflection: centred, it put a
            // face's colour under the chest.
            VStack(spacing: 0) {
                CachedImage(url: url, size: 250, fade: 0.5) { Color.clear }.frame(width: side, height: side)
                CachedImage(url: url, size: 250, fade: 0.5) { Color.clear }.frame(width: side, height: side)
                    .scaleEffect(y: -1)
            }
                .offset(y: -PhotoFaces.offset(faces, side: side, shown: shown, fitting: fitting))
                .frame(width: width, height: shown + 240 * Metrics.scale, alignment: .top)
                .clipped()
                .blur(radius: 60, opaque: true)
                .brightness(-0.35)
                .saturation(1.2)
                .mask {
                    LinearGradient(stops: [.init(color: .black, location: 0),
                                           .init(color: .black.opacity(0.75), location: 0.55),
                                           .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .offset(y: -pull)
                .accessibilityHidden(true)
            CachedImage(url: url,
                        size: ArtworkSizing.bucket(for: side * displayScale), fade: 0.4) {
                Rectangle().fill(Mono.secondary)
                    .overlay {
                        Image(systemName: "person.fill")
                            .font(.system(size: min(width, shown) * 0.3))
                            .foregroundStyle(Mono.mutedForeground.opacity(0.5))
                    }
            }
            // Square photos in a wide band: the part with the faces.
            .frame(width: side, height: side)
            .offset(y: -PhotoFaces.offset(faces, side: side, shown: shown, fitting: fitting))
            .frame(width: width, height: shown, alignment: .top)
            .opacity(framed ? 1 : 0)
            .clipped()
            .mask {
                // Eased out: its end showed as a line across the page.
                LinearGradient(stops: [.init(color: .black, location: 0),
                                       .init(color: .black, location: 0.5),
                                       .init(color: .black.opacity(0.84), location: 0.64),
                                       .init(color: .black.opacity(0.5), location: 0.78),
                                       .init(color: .black.opacity(0.16), location: 0.91),
                                       .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .offset(y: -pull)
            .accessibilityHidden(true)
            #if os(iOS)
            // iPad: the bar draws nothing over the photo; on a white one the
            // clock and the share button were lost. It stays at the top of
            // the screen until the title comes. iPhone: only pulled down,
            // the system's own shade is gone then.
            let shade = UIDevice.current.userInterfaceIdiom == .pad ? min(1, max(0, (height - 90 + top) / 60)) : min(1, pull / 60)
            if shade > 0 {
                // Eased out: a straight one showed where it ends.
                LinearGradient(stops: [.init(color: .black.opacity(0.55), location: 0),
                                       .init(color: .black.opacity(0.42), location: 0.3),
                                       .init(color: .black.opacity(0.2), location: 0.55),
                                       .init(color: .black.opacity(0.06), location: 0.8),
                                       .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(width: width, height: 190)
                    .opacity(shade)
                    .offset(y: -top)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            #endif
        }
        .frame(height: height)
        .padding(.leading, -sides.width)
        .padding(.trailing, -sides.height)
        .overlay(alignment: .bottomLeading) { heroTitle(a) }
        .task(id: a.bannerURL ?? a.avatarURL) {
            if let url = a.bannerURL ?? a.avatarURL { faces = await PhotoFaces.find(in: url) }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { framed = true }
        }
    }

    /// The name, large over the photo's foot, and the Play disc.
    private func heroTitle(_ a: Artist) -> some View {
        HStack(alignment: .bottom, spacing: 16 * Metrics.scale) {
            Text(a.name)
                .font(Format.heroFont(for: a.name))
                .tracking(-0.5)
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.5)
                .shadow(color: .black.opacity(0.5), radius: 14, y: 2)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button { player.play(a.topTracks) } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 22 * Metrics.scale, weight: .semibold))
                    .offset(x: 1.5)
            }
            .buttonStyle(MonoPlayDiscButtonStyle(diameter: 54 * Metrics.scale))
            .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
            .disabled(a.topTracks.isEmpty)
            .monoIconLabel("Lire")
        }
        .padding(.horizontal, Metrics.pagePadding + Self.sideInset)
        #if os(tvOS)
        // The whole width leads to Play: up from Aléatoire, Radio or Suivre
        // reaches it (the tab bar otherwise).
        .focusSection()
        #endif
    }

    private func info(_ a: Artist) -> some View {
        VStack(alignment: .leading, spacing: 12 * Metrics.scale) {
            ViewThatFits(in: .horizontal) {
                actions(a, iconOnly: false)
                actions(a, iconOnly: true)
            }
            let count = a.albums.count + a.singles.count + a.compilations.count
            if count > 0 {
                Text(count > 1 ? "\(Format.number(count)) sorties" : "1 sortie")
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
            }
            if let bio = Self.cleanBio(a.bio) {
                bioView(bio)
            }
        }
    }

    private func actions(_ a: Artist, iconOnly: Bool) -> some View {
        // The page opens on the first of them (tvOS), Radio when there is
        // nothing to shuffle.
        let canShuffle = a.topTracks.count >= 2
        return HStack(spacing: 10 * Metrics.scale) {
            Button { player.playShuffled(a.topTracks) } label: {
                Label("Aléatoire", systemImage: "shuffle").labelStyle(CompactLabelStyle(iconOnly: iconOnly))
            }
            .monoSecondaryButtonStyle()
            .monoIconLabel("Aléatoire")
            .disabled(!canShuffle)
            .initialFocus(canShuffle)
            Button { player.startRadio(artist: ArtistRef(id: a.id, name: a.name)) } label: {
                Label("Radio", systemImage: "dot.radiowaves.left.and.right").labelStyle(CompactLabelStyle(iconOnly: iconOnly))
            }
            .monoSecondaryButtonStyle()
            .monoIconLabel("Radio")
            .disabled(player.isStartingRadio)
            .initialFocus(!canShuffle)
            let following = library.library.isFollowing(a.id)
            Button {
                library.update { $0.toggleFollow(FollowedArtist(id: a.id, name: a.name, avatarURL: a.avatarURL)) }
            } label: {
                Label(following ? "Suivi" : "Suivre", systemImage: following ? "checkmark" : "plus").lineLimit(1).fixedSize()
            }
            .monoSecondaryButtonStyle()
        }
        .monoActionRow()
        .fixedSize(horizontal: true, vertical: false)
        #if os(tvOS)
        // Down from Play, across the page, lands on the actions.
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        #endif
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
                        Button(showsAllTracks ? "Réduire" : "Tout afficher") {
                            withAnimation(.easeInOut(duration: 0.25)) { showsAllTracks.toggle() }
                        }
                        .font(MonoFont.secondary.weight(.semibold))
                        .monoInlineActionStyle()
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
        ReleasesShelf(title: title, releases: releases,
                      seeAll: releases.count > 6 ? DiscographyLink(artist: artist, filter: filter) : nil)
    }
}

/// Navigation value for an artist's whole discography (`DiscographyView`):
/// a page pushed by a destination link drops out of the stack when the album
/// opened from it is pushed by value, and Back skipped it. Registered with
/// the stack's other catalog pages, not on the artist page: two artist pages
/// on one stack would declare it twice.
struct DiscographyLink: Hashable {
    let artist: Artist
    let filter: Discography.Filter
}

/// A `Shelf` of releases whose « Tout afficher » pushes the discography as a
/// value (`Shelf` pushes its page by destination).
private struct ReleasesShelf: View {
    let title: String
    let releases: [Release]
    let seeAll: DiscographyLink?

    var body: some View {
        if !releases.isEmpty {
            VStack(alignment: .leading, spacing: shelfTitleSpacing) {
                SectionHeader(title: title) {
                    if let seeAll {
                        // No colour of its own: on Apple TV the focused
                        // button turns it dark.
                        NavigationLink(value: seeAll) {
                            Text("Tout afficher")
                                .font(MonoFont.secondary.weight(.semibold))
                        }
                        .monoInlineActionStyle()
                    }
                }
                .padding(.horizontal, Metrics.pagePadding)
                #if os(tvOS)
                // As in `Shelf`: up from a card scrolled far right lands on
                // « Tout afficher », not on the shelf above.
                .focusSection()
                #endif
                ScrollView(.horizontal, showsIndicators: shelfIndicators) {
                    LazyHStack(alignment: .top, spacing: 16 * Metrics.scale) {
                        ForEach(releases) { r in
                            NavigationLink(value: r) { ReleaseCard(release: r, showsArtist: false) }
                                .buttonStyle(MonoCardButtonStyle())
                        }
                    }
                    .environment(\.posterReservesLines, true)
                    .padding(.horizontal, Metrics.pagePadding)
                    // Room for the hover lift / focus scale and shadows.
                    .padding(.vertical, 14 * Metrics.scale)
                }
                .shelfScrollIndicators()
                #if os(tvOS)
                .scrollClipDisabled()
                .focusSection()
                #endif
            }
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
                    .trackMenu(track)
            }
        }
    }
}
