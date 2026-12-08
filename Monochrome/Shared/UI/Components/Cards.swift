import MonochromeKit
import SwiftUI

/// Navigation value for an artist page.
struct ArtistLink: Hashable { let id: String }

/// .card for a release: square cover, title (600), "year · type" muted.
struct ReleaseCard: View {
    @Environment(\.monoFocused) private var focused
    let release: Release
    /// Show the artists instead of the year and type (search results).
    var showsArtist = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4 * Metrics.scale) {
            ArtworkView(url: release.artworkURL)
                .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                .padding(.bottom, 8 * Metrics.scale)
            HStack(spacing: 6) {
                Text(release.title)
                    .font(MonoFont.body.weight(.semibold))
                    .foregroundStyle(Mono.foreground)
                    .lineLimit(1)
            }
            Text(subtitle)
                .font(MonoFont.secondary)
                .foregroundStyle(Mono.mutedForeground)
                .lineLimit(1)
        }
        .frame(width: Metrics.cardWidth, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        let year = release.year.map(String.init)
        if showsArtist { return [release.artistLine, year].compactMap { $0 }.joined(separator: " · ") }
        return [year, release.kind.label].compactMap { $0 }.joined(separator: " · ")
    }
}

/// .card.artist: round avatar, centred name, "Artiste".
struct ArtistCard: View {
    let name: String
    let avatarURL: URL?

    var body: some View {
        VStack(spacing: 4 * Metrics.scale) {
            ArtworkView(url: avatarURL, circle: true, placeholderSymbol: "person.fill")
                .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                .padding(.bottom, 8 * Metrics.scale)
            Text(name)
                .font(MonoFont.body.weight(.semibold))
                .foregroundStyle(Mono.foreground)
                .lineLimit(1)
            Text("Artiste")
                .font(MonoFont.secondary)
                .foregroundStyle(Mono.mutedForeground)
        }
        .frame(width: Metrics.artistCardWidth)
        .accessibilityElement(children: .combine)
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
