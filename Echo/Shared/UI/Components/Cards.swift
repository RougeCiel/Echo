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

    var body: some View {
        PosterCard(release: release, width: Metrics.cardWidth, showsArtist: showsArtist)
    }
}

/// An artist's card: round avatar, centred name, "Artiste".
struct ArtistCard: View {
    let name: String
    let avatarURL: URL?

    var body: some View {
        PosterCard(artworkURL: avatarURL, title: name, subtitle: "Artiste", width: Metrics.artistCardWidth, circle: true)
    }
}

/// A titled horizontal row of cards (the web's card grids, as a shelf).
struct Shelf<Item: Identifiable, Card: View>: View {
    let title: String
    let items: [Item]
    /// Opened by « Tout afficher » in the header.
    var seeAll: AnyView? = nil
    @ViewBuilder var card: (Item) -> Card

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 14 * Metrics.scale) {
                SectionHeader(title: title) {
                    if let seeAll {
                        NavigationLink { seeAll } label: {
                            Text("Tout afficher")
                                .font(MonoFont.secondary.weight(.semibold))
                                .foregroundStyle(Mono.mutedForeground)
                        }
                        #if os(tvOS)
                        .buttonStyle(.bordered)
                        #else
                        .buttonStyle(.plain)
                        #endif
                    }
                }
                .padding(.horizontal, Metrics.pagePadding)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16 * Metrics.scale) {
                        ForEach(items) { card($0) }
                    }
                    .padding(.horizontal, Metrics.pagePadding)
                    // Room for the hover lift / focus scale and shadows.
                    .padding(.vertical, 14 * Metrics.scale)
                }
                #if os(tvOS)
                .scrollClipDisabled()
                #endif
            }
        }
    }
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
