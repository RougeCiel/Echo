import EchoKit
import SwiftUI

/// What the leading column of a track row shows.
enum TrackLeading {
    /// The track number (album page, queue).
    case number(Int)
    /// The cover (search results, artist's popular tracks).
    case artwork
    /// A chart position, then the cover (the home page's and genres' tops).
    case ranked(Int)
}

/// Taking a track out of the list it is shown in (the queue, a playlist).
struct TrackRemoval {
    let title: String
    let action: () -> Void
}

/// .track-item: number or cover · title + artists · duration. The playing
/// track gets the highlight wash and a 3 pt bar on its leading edge; a track
/// without any torrent source is greyed out (.track-item.unavailable).
struct TrackRow: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.monoFocused) private var focused
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.editMode) private var editMode
    /// At accessibility sizes, or beside the delete and reorder controls, the
    /// title needs the room: the duration column cut it to a few letters.
    private var showsDuration: Bool { !typeSize.isAccessibilitySize && editMode?.wrappedValue.isEditing != true }
    #else
    private let showsDuration = true
    #endif
    let track: Track
    var leading: TrackLeading = .artwork
    /// An extra "remove" item at the end of the track's menu.
    var removal: TrackRemoval?

    private var isCurrent: Bool { player.current?.id == track.id }
    private var isUnavailable: Bool { player.unavailable.contains(track.id) }

    private var primary: Color { focused ? Mono.primaryForeground : (isUnavailable ? Mono.mutedForeground : Mono.foreground) }
    private var muted: Color { focused ? Mono.primaryForeground.opacity(0.7) : Mono.mutedForeground }

    var body: some View {
        HStack(spacing: 14 * Metrics.scale) {
            leadingColumn
            VStack(alignment: .leading, spacing: 2 * Metrics.scale) {
                HStack(spacing: 6 * Metrics.scale) {
                    Text(track.title)
                        .font(MonoFont.body)
                        .foregroundStyle(primary)
                        .lineLimit(1)
                    if track.explicit { ExplicitBadge(inverted: focused) }
                }
                Text(track.artistLine)
                    .font(MonoFont.secondary)
                    .foregroundStyle(muted)
                    .lineLimit(1)
            }
            // All the room left, and no spacer: it cost the title its own
            // width and one more gap.
            .frame(maxWidth: .infinity, alignment: .leading)
            if isUnavailable {
                Image(systemName: "antenna.radiowaves.left.and.right.slash")
                    .font(MonoFont.caption)
                    .foregroundStyle(muted)
                    .help("Aucune source")
                    .accessibilityLabel("Aucune source")
            }
            if showsDuration {
                Text(Format.duration(track.duration))
                    .font(MonoFont.secondary)
                    .monospacedDigit()
                    .foregroundStyle(muted)
            }
        }
        .padding(.vertical, 8 * Metrics.scale)
        .padding(.horizontal, 12 * Metrics.scale)
        .background {
            if isCurrent && !focused {
                RoundedRectangle(cornerRadius: Mono.radiusSmall, style: .continuous)
                    .fill(Mono.highlight.opacity(0.10))
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Mono.highlight).frame(width: 3 * Metrics.scale)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Mono.radiusSmall, style: .continuous))
            }
        }
        .opacity(isUnavailable && !focused ? 0.5 : 1)
        .grayscale(isUnavailable ? 1 : 0)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        #if !os(tvOS)
        .contextMenu { TrackMenuItems(track: track, removal: removal) }
        #endif
        .accessibilityAction(named: "Lancer la radio") { player.startRadio(from: track) }
    }

    @ViewBuilder
    private var leadingColumn: some View {
        switch leading {
        case .number(let n):
            ZStack {
                if isCurrent {
                    NowPlayingGlyph(color: focused ? Mono.primaryForeground : Mono.highlight)
                } else {
                    Text("\(n)")
                        .font(MonoFont.secondary)
                        .monospacedDigit()
                        .foregroundStyle(muted)
                }
            }
            .frame(width: Metrics.numberColumn)
        case .artwork:
            artwork
        case .ranked(let rank):
            HStack(spacing: 12 * Metrics.scale) {
                Text("\(rank)")
                    .font(.system(size: 17 * Metrics.scale, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(focused ? Mono.primaryForeground : (rank <= 3 ? Mono.foreground : Mono.mutedForeground))
                    .frame(width: 24 * Metrics.scale, alignment: .center)
                artwork
            }
        }
    }

    private var artwork: some View {
        ArtworkView(url: track.artworkURL, cornerRadius: Mono.radiusSmall)
            .frame(width: Metrics.rowArtwork, height: Metrics.rowArtwork)
            .overlay {
                if isCurrent {
                    RoundedRectangle(cornerRadius: Mono.radiusSmall, style: .continuous)
                        .fill(.black.opacity(0.55))
                    // Within the cover, which keeps its size at any text size.
                    NowPlayingGlyph(color: .white)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
            }
    }
}

/// A track's actions: play next, add to the queue, like, add to a playlist,
/// radio, share.
struct TrackMenu: View {
    @Environment(PlayerController.self) private var player
    @State private var library = LibraryStore.shared
    let track: Track

    var body: some View {
        let liked = library.isLiked(track)
        QueueMenuItems(tracks: [track])
        Divider()
        Button { library.toggleLike(track) } label: {
            Label(liked ? "Retirer des titres aimés" : "Ajouter aux titres aimés", systemImage: liked ? "heart.slash" : "heart")
        }
        Button { library.addToPlaylist([track]) } label: {
            Label("Ajouter à une playlist", systemImage: "text.badge.plus")
        }
        // A site's track (a hearthis set, a SoundCloud song…) has no catalog artist to start a radio from.
        if !track.isFromSite {
            Button { player.startRadio(from: track) } label: {
                Label("Lancer la radio", systemImage: "dot.radiowaves.left.and.right")
            }
            .disabled(track.artists.isEmpty)
        }
        ShareTrackItem(track: track)
    }
}

/// Speaker glyph standing in for the number of the track being played.
struct NowPlayingGlyph: View {
    @Environment(PlayerController.self) private var player
    var color: Color = Mono.highlight

    var body: some View {
        Group {
            if player.phase.isLoading {
                ProgressView().controlSize(.small).tint(color)
            } else {
                Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                    .font(MonoFont.caption)
                    .foregroundStyle(color)
            }
        }
        .accessibilityLabel("En cours de lecture")
    }
}

/// The "E" badge (--explicit-badge).
struct ExplicitBadge: View {
    var inverted = false

    var body: some View {
        Text(verbatim: "E")
            .font(.system(size: 9 * Metrics.scale, weight: .bold))
            .foregroundStyle(inverted ? Mono.foreground : Mono.primaryForeground)
            .frame(width: 14 * Metrics.scale, height: 14 * Metrics.scale)
            .background(RoundedRectangle(cornerRadius: 2 * Metrics.scale).fill(inverted ? Mono.primaryForeground : Mono.mutedForeground))
            .accessibilityLabel("Explicite")
    }
}

/// .track-list: an optional header row (# · Titre · clock) then the rows,
/// split by disc when a release has several. Tapping a row plays the list
/// from there.
struct TrackList: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.dynamicTypeSize) private var typeSize
    let tracks: [Track]
    /// Album pages number the rows; search and artist pages show covers.
    var numbered = true
    var showsHeader = true
    /// Charts: the position, then the cover.
    var ranked = false

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 2 * Metrics.scale) {
            if showsHeader && numbered && !ranked { header }
            let discs = Set(tracks.compactMap(\.discNumber))
            ForEach(Array(tracks.enumerated()), id: \.offset) { i, track in
                if discs.count > 1, let disc = track.discNumber, i == 0 || tracks[i - 1].discNumber != disc {
                    Label("Disque \(disc)", systemImage: "opticaldisc")
                        .font(MonoFont.eyebrow)
                        .foregroundStyle(Mono.mutedForeground)
                        .padding(.top, i == 0 ? 4 : 18 * Metrics.scale)
                        .padding(.bottom, 4)
                        .padding(.horizontal, 12 * Metrics.scale)
                }
                Button { player.play(tracks, startAt: i) } label: {
                    TrackRow(track: track, leading: ranked ? .ranked(i + 1) : (numbered ? .number(track.trackNumber ?? i + 1) : .artwork))
                }
                .buttonStyle(MonoRowButtonStyle())
                .trackMenu(track)
            }
        }
    }

    private var header: some View {
        VStack(spacing: 6 * Metrics.scale) {
            HStack(spacing: 14 * Metrics.scale) {
                Text(verbatim: "#").frame(width: Metrics.numberColumn)
                Text("Titre")
                Spacer()
                // The rows drop their durations at accessibility sizes.
                if !typeSize.isAccessibilitySize {
                    Image(systemName: "clock").accessibilityLabel("Durée")
                }
            }
            .font(MonoFont.secondary)
            .foregroundStyle(Mono.mutedForeground)
            .padding(.horizontal, 12 * Metrics.scale)
            Rectangle().fill(Mono.border).frame(height: 1)
                .padding(.horizontal, 12 * Metrics.scale)
        }
        .padding(.bottom, 6 * Metrics.scale)
        .accessibilityHidden(true)
    }
}

/// A track's menu: TrackMenu, then taking it out of its list.
struct TrackMenuItems: View {
    let track: Track
    var removal: TrackRemoval?

    var body: some View {
        TrackMenu(track: track)
        if let removal {
            Divider()
            Button(role: .destructive, action: removal.action) {
                Label(removal.title, systemImage: "minus.circle")
            }
        }
    }
}

extension View {
    /// The track's menu on the row's button. On Apple TV a long press opens
    /// the menu of the focused view only, and that is the button, not the
    /// TrackRow inside its label (which carries the menu elsewhere).
    @ViewBuilder
    func trackMenu(_ track: Track, removal: TrackRemoval? = nil) -> some View {
        #if os(tvOS)
        contextMenu { TrackMenuItems(track: track, removal: removal) }
        #else
        self
        #endif
    }
}
