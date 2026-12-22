import EchoKit
import SwiftUI

/// Navigation value for an artist page.
struct ArtistLink: Hashable { let id: String }

/// A release's card: square cover, title (600), "artists · year" or
/// "year · type" muted.
struct ReleaseCard: View {
    let release: Release
    /// Show the artists instead of the year and type (search results).
    var showsArtist = true
    var width = Metrics.cardWidth

    var body: some View {
        PosterCard(release: release, width: width, showsArtist: showsArtist)
            #if os(macOS)
            .contextMenu { ReleaseCardMenu(release: release) }
            #endif
    }
}

#if os(macOS)
/// A right-click on an album's card (Mac): what its page's buttons do.
private struct ReleaseCardMenu: View {
    @Environment(PlayerController.self) private var player
    @State private var library = LibraryStore.shared
    let release: Release

    var body: some View {
        Button { play(shuffled: false) } label: { Label("Lire", systemImage: "play.fill") }
        Button { play(shuffled: true) } label: { Label("Aléatoire", systemImage: "shuffle") }
        Divider()
        let saved = library.library.isSaved(release: release.id)
        Button { library.update { $0.toggleSave(release) } } label: {
            Label(saved ? "Retirer de la bibliothèque" : "Ajouter à la bibliothèque",
                  systemImage: saved ? "heart.slash" : "heart")
        }
    }

    /// The album page's own play, its tracks loaded first; a menu has no
    /// page to show the failure on, so a toast says it (as the album page's
    /// « Album indisponible »).
    private func play(shuffled: Bool) {
        Task {
            let tracks: [Track]
            do {
                tracks = try await Catalog.shared.release(id: release.id).tracks
            } catch {
                ToastCenter.shared.show("Album indisponible", symbol: "exclamationmark.triangle")
                return
            }
            guard !tracks.isEmpty else {
                ToastCenter.shared.show("Aucun titre à lire", symbol: "exclamationmark.triangle")
                return
            }
            if shuffled { player.playShuffled(tracks) } else { player.play(tracks) }
        }
    }
}
#endif

/// An artist's card: round avatar, centred name ("Artiste" under it on Apple TV).
struct ArtistCard: View {
    let name: String
    let avatarURL: URL?
    /// The artist's id, when known: a right-click on the Mac follows them.
    var id: String? = nil
    var width = Metrics.artistCardWidth

    var body: some View {
        PosterCard(artworkURL: avatarURL, title: name, subtitle: PosterCard.artistSubtitle, width: width, circle: true)
            #if os(macOS)
            .contextMenu {
                if let id { ArtistCardMenu(artist: FollowedArtist(id: id, name: name, avatarURL: avatarURL)) }
            }
            #endif
    }
}

#if os(macOS)
/// A right-click on an artist's card (Mac): their radio, follow or not.
private struct ArtistCardMenu: View {
    @Environment(PlayerController.self) private var player
    @State private var library = LibraryStore.shared
    let artist: FollowedArtist

    var body: some View {
        Button { player.startRadio(artist: ArtistRef(id: artist.id, name: artist.name)) } label: {
            Label("Radio", systemImage: "dot.radiowaves.left.and.right")
        }
        let following = library.library.isFollowing(artist.id)
        Button { library.update { $0.toggleFollow(artist) } } label: {
            Label(following ? "Ne plus suivre" : "Suivre", systemImage: following ? "person.badge.minus" : "person.badge.plus")
        }
    }
}
#endif

/// Shelves have a visible way to the cards past the edge on the Mac, where a
/// mouse wheel does not scroll sideways: arrows under the pointer, or the
/// scroll bar before macOS 15 (`shelfScrollIndicators`).
#if os(macOS)
let shelfIndicators = true
#else
let shelfIndicators = false
#endif

extension View {
    /// On the Mac, arrows at the shelf's ends while the pointer is over it:
    /// with a mouse, or bars always shown, a thick grey bar ran under every
    /// shelf. macOS 14 cannot tell where a shelf is scrolled to and keeps the
    /// bar. The pages hide their own (`.scrollIndicators(.hidden)`), and that
    /// reaches the shelves inside: `showsIndicators: true` alone does not
    /// bring it back, so the shelf asks for it again, for its own axis.
    @ViewBuilder
    func shelfScrollIndicators() -> some View {
        #if os(macOS)
        if #available(macOS 15.0, *) {
            modifier(ShelfPager())
        } else {
            scrollIndicators(.automatic, axes: .horizontal)
        }
        #else
        self
        #endif
    }
}

#if os(macOS)
/// The arrows of a shelf: each turns most of a page, and shows only while
/// there is more on its side.
@available(macOS 15.0, *)
private struct ShelfPager: ViewModifier {
    /// Where the shelf is scrolled to.
    private struct Extent: Equatable {
        var offset: CGFloat = 0
        var last: CGFloat = 0
        var page: CGFloat = 0

        init() {}

        init(_ geo: ScrollGeometry) {
            offset = geo.contentOffset.x + geo.contentInsets.leading
            // The visible part, insets included: the page also runs under the
            // sidebar, which `containerSize` leaves out.
            last = geo.contentSize.width + geo.contentInsets.leading + geo.contentInsets.trailing - geo.visibleRect.width
            page = geo.containerSize.width
        }

        // One point off is there: offsets are fractional at times.
        var hasBefore: Bool { offset > 1 }
        var hasAfter: Bool { offset < last - 1 }
    }

    /// The extent as the shelf scrolls, kept out of the view's state: only
    /// an arrow coming or going redraws anything.
    private final class Tracker { var extent = Extent() }

    @State private var position = ScrollPosition()
    @State private var tracker = Tracker()
    @State private var hasBefore = false
    @State private var hasAfter = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            // `.hidden` is a preference the Mac overrides when its bars are
            // always shown.
            .scrollIndicators(.never, axes: .horizontal)
            .scrollPosition($position)
            .onScrollGeometryChange(for: Extent.self) { Extent($0) } action: { _, extent in
                tracker.extent = extent
                if hasBefore != extent.hasBefore { hasBefore = extent.hasBefore }
                if hasAfter != extent.hasAfter { hasAfter = extent.hasAfter }
            }
            .overlay(alignment: .leading) { if hovering && hasBefore { arrow(forward: false) } }
            .overlay(alignment: .trailing) { if hovering && hasAfter { arrow(forward: true) } }
            .animation(.easeOut(duration: 0.15), value: hovering)
            .onHover { hovering = $0 }
    }

    private func arrow(forward: Bool) -> some View {
        Button { turn(forward: forward) } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left")
                .font(.system(size: 13, weight: .bold))
        }
        .buttonStyle(MonoIconButtonStyle(diameter: 32))
        .background(Circle().fill(Mono.background.opacity(0.8)))
        .overlay(Circle().stroke(Mono.border, lineWidth: 1).allowsHitTesting(false))
        .padding(.horizontal, 8)
        .transition(.opacity)
        // VoiceOver goes through the cards themselves.
        .accessibilityHidden(true)
    }

    private func turn(forward: Bool) {
        let extent = tracker.extent
        let target = extent.offset + extent.page * (forward ? 0.8 : -0.8)
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.4)) {
            if target <= 1 {
                position.scrollTo(edge: .leading)
            } else if target >= extent.last - 1 {
                position.scrollTo(edge: .trailing)
            } else {
                position.scrollTo(x: target)
            }
        }
    }
}
#endif

/// Between a shelf's title and its scroll view, whose own top margin is
/// already the gap (room for the hover lift and the shadows). Apple TV keeps
/// more, for the focused card's.
#if os(tvOS)
let shelfTitleSpacing: CGFloat = 14 * Metrics.scale
#else
let shelfTitleSpacing: CGFloat = 0
#endif

private struct PosterReservesLinesKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set on a shelf's LazyHStack: its `PosterCard`s keep room for a title of
    /// two lines. The row takes the height of its first cards, and a later
    /// title of two lines was cut, or made its cover smaller.
    var posterReservesLines: Bool {
        get { self[PosterReservesLinesKey.self] }
        set { self[PosterReservesLinesKey.self] = newValue }
    }
}

/// A titled horizontal row of cards (the web's card grids, as a shelf).
struct Shelf<Item: Identifiable, Card: View>: View {
    let title: String
    let items: [Item]
    /// Opened by « Tout afficher » in the header.
    var seeAll: LibraryRoute? = nil
    /// « Tout afficher » as an action instead (the page shows more in place).
    var onSeeAll: (() -> Void)? = nil
    @ViewBuilder var card: (Item) -> Card

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: shelfTitleSpacing) {
                SectionHeader(title: title) {
                    if let seeAll {
                        NavigationLink(value: seeAll) { seeAllLabel }
                            .monoInlineActionStyle()
                    } else if let onSeeAll {
                        Button(action: onSeeAll) { seeAllLabel }
                            .monoInlineActionStyle()
                    }
                }
                .padding(.horizontal, Metrics.pagePadding)
                #if os(tvOS)
                // The header's whole width leads to « Tout afficher »: up from
                // a card scrolled far right lands on it, not on the shelf above.
                .focusSection()
                #endif
                ScrollView(.horizontal, showsIndicators: shelfIndicators) {
                    LazyHStack(alignment: .top, spacing: 16 * Metrics.scale) {
                        ForEach(items) { card($0) }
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

/// No colour of its own: `monoInlineActionStyle` gives it (on Apple TV the
/// focused button turns it dark).
private var seeAllLabel: some View {
    Text("Tout afficher")
        .font(MonoFont.secondary.weight(.semibold))
}

extension Release.Kind {
    var label: String {
        switch self {
        case .album: return "Album"
        case .ep: return "EP"
        case .single: return "Single"
        case .compilation: return "Compilation"
        case .other: return "Sortie"
        }
    }
}
