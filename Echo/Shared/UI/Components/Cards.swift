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

    var body: some View {
        PosterCard(artworkURL: avatarURL, title: name, subtitle: PosterCard.artistSubtitle, width: Metrics.artistCardWidth, circle: true)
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

/// Shelves show their scroll bar on the Mac: a mouse wheel does not scroll
/// sideways, and the bar is the visible way to the cards past the edge.
#if os(macOS)
let shelfIndicators = true
#else
let shelfIndicators = false
#endif

extension View {
    /// The pages hide their own scroll bars (`.scrollIndicators(.hidden)` on
    /// the page), and that reaches the shelves inside: `showsIndicators: true`
    /// alone does not bring the bar back. On the Mac the shelf asks for it
    /// again, for its own axis (shown as the system setting says: with a
    /// mouse, or always).
    func shelfScrollIndicators() -> some View {
        #if os(macOS)
        scrollIndicators(.automatic, axes: .horizontal)
        #else
        self
        #endif
    }
}

/// A titled horizontal row of cards (the web's card grids, as a shelf).
struct Shelf<Item: Identifiable, Card: View>: View {
    let title: String
    let items: [Item]
    /// Opened by « Tout afficher » in the header.
    var seeAll: AnyView? = nil
    /// « Tout afficher » as an action instead (the page shows more in place).
    var onSeeAll: (() -> Void)? = nil
    @ViewBuilder var card: (Item) -> Card

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 14 * Metrics.scale) {
                SectionHeader(title: title) {
                    if let seeAll {
                        NavigationLink { seeAll } label: { seeAllLabel }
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
