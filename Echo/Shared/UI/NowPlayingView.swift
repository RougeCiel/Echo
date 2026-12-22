import EchoKit
import SwiftUI

extension PlayerController {
    var canSeek: Bool { phase == .playing || phase == .paused }
}

private extension PlayerController {
    var isFailed: Bool { if case .failed = phase { return true } else { return false } }
    /// "YouTube · AAC 128 kbit/s" (fallback).
    var youtubeLabel: String { youtubeDetail.map { "\(YouTubeSource.sourceName) · \($0.codec)" } ?? YouTubeSource.sourceName }
}

private extension TorrentStreamSession.Status {
    /// No peer: a track that plays like this plays from what is already on
    /// disk (the cache, a finished prefetch), so its swarm counters would
    /// only suggest a stalled stream. The speed is not checked: with no peer
    /// left it keeps its last, stale value.
    var isIdle: Bool { peers == 0 }
}

// MARK: - Mini player

/// The floating player bar (.now-playing-bar): a glass slab over the page,
/// cover + title / artists on the left, transport in the middle, progress
/// along it. iPhone: cover, title, play / pause and next, the progress as a
/// hairline. Tapping it opens the full player (iOS / macOS).
struct NowPlayingBar: View {
    @Environment(PlayerController.self) private var player
    var onExpand: () -> Void = {}
    #if os(iOS)
    /// The full player grows out of this bar (before iOS 26.1).
    var expansion: PlayerExpansion?
    /// The copy on the top edge of the full player's card while it grows out
    /// of the bar or shrinks back into it: no glass, no cover (it flies).
    var isCopy = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }
    #else
    private let compact = false
    #endif
    @State private var scrubbing: TimeInterval?
    #if os(macOS)
    @State private var library = LibraryStore.shared
    /// What À l'écoute shows beside the cover (the full player's own setting).
    @AppStorage("player.panel") private var panel: NowPlayingView.Panel = .cover
    /// The bar's width: the volume goes when the window is too narrow for it.
    @State private var barWidth: CGFloat = 0
    #endif

    var body: some View {
        if let track = player.current {
            #if os(iOS)
            if isCopy {
                Group {
                    if compact { compactBar(track) } else { wideBar(track) }
                }
            } else {
                bar(track)
            }
            #else
            bar(track)
            #endif
        }
    }

    private func bar(_ track: Track) -> some View {
        Group {
            if compact { compactBar(track) } else { wideBar(track) }
        }
        #if os(macOS)
        // Dimmed over the glass: covers and titles scrolling under the bar
        // showed through and mixed with its own.
        .background(Mono.background.opacity(0.72), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        #endif
        .glassPanel(cornerRadius: compact ? 22 : 16, interactive: true)
        #if os(iOS)
        .expansionMiniSurface(expansion, cornerRadius: compact ? 22 : 16)
        // The wide bar takes the swipe on its sides only: over the whole bar
        // it won over the progress bar's drag, which then could not seek.
        .expansionSwipeUp(compact ? expansion : nil)
        #endif
        .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // iPhone
    private func compactBar(_ track: Track) -> some View {
        HStack(spacing: 12) {
            Button(action: onExpand) {
                HStack(spacing: 12) {
                    ArtworkView(url: track.artworkURL, cornerRadius: 6).frame(width: 42, height: 42)
                        .barArtwork(self)
                    titles(track).barContent(self)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Ouvre le lecteur")
            playPause(size: 20).barContent(self)
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.system(size: 18)) }
                .buttonStyle(MonoIconButtonStyle(diameter: 38))
                .disabled(!player.hasNext)
                .accessibilityLabel("Titre suivant")
                .barContent(self)
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            GeometryReader { geo in
                Capsule().fill(Mono.highlight.opacity(0.9))
                    .frame(width: geo.size.width * fraction, height: 2)
            }
            .frame(height: 2)
            .padding(.horizontal, 18)
            .padding(.bottom, 3)
            .barContent(self)
        }
    }

    // Mac, iPad
    private func wideBar(_ track: Track) -> some View {
        HStack(spacing: 16) {
            Button(action: onExpand) {
                HStack(spacing: 12) {
                    ArtworkView(url: track.artworkURL, cornerRadius: 6).frame(width: 52, height: 52)
                        .barArtwork(self)
                    titles(track).barContent(self)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHint("Ouvre le lecteur")
            .barSwipeUp(self)

            VStack(spacing: 2) {
                HStack(spacing: 10) {
                    Button { player.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 15)) }
                        .buttonStyle(MonoIconButtonStyle(diameter: 34))
                        .accessibilityLabel("Titre précédent")
                    playPause(size: 16)
                    Button { player.next() } label: { Image(systemName: "forward.fill").font(.system(size: 15)) }
                        .buttonStyle(MonoIconButtonStyle(diameter: 34))
                        .disabled(!player.hasNext)
                        .accessibilityLabel("Titre suivant")
                }
                HStack(spacing: 8) {
                    Text(Format.position(scrubbing ?? player.elapsed))
                    ScrubBar(elapsed: player.elapsed, duration: player.duration, enabled: player.canSeek,
                             scrubbing: $scrubbing) { player.seek(to: $0) }
                    Text(Format.duration(player.duration))
                }
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(Self.quietText)
            }
            #if os(macOS)
            // The Mac's right group is wider (like, queue, volume): the
            // middle gives way first in the smallest window.
            .frame(minWidth: 200, maxWidth: 460)
            #else
            .frame(minWidth: 260, maxWidth: 460)
            #endif
            .barContent(self)

            HStack(spacing: 8) {
                #if !os(macOS)
                // Not on the Mac: it came and went with each track and moved
                // the controls. À l'écoute shows the source.
                streamBadge
                #else
                // As in Music: like, the queue and the volume on the right.
                likeButton(track)
                Button {
                    panel = .queue
                    onExpand()
                } label: { Image(systemName: "list.bullet").font(.system(size: 13, weight: .semibold)) }
                    .buttonStyle(MonoIconButtonStyle(diameter: 32))
                    .help("File d'attente")
                    .accessibilityLabel("File d'attente")
                // Not in a narrow window (smallest size, wide sidebar): the
                // bar would overflow its glass.
                if barWidth >= 560 {
                    VolumeSlider()
                        .frame(width: barWidth >= 1050 ? 140 : 84)
                }
                #endif
                Button(action: onExpand) { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 13, weight: .semibold)) }
                    .buttonStyle(MonoIconButtonStyle(diameter: 32))
                    #if os(macOS)
                    .help("Ouvrir À l'écoute")
                    #else
                    .help("Lecteur plein écran")
                    #endif
                    .accessibilityLabel("Ouvrir le lecteur")
            }
            .barContent(self)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .barSwipeUp(self)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        #if os(macOS)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
        #endif
    }

    /// The artists and the times. Brighter on the Mac, where covers pass
    /// behind the bar.
    #if os(macOS)
    private static let quietText = Mono.foreground.opacity(0.75)
    #else
    private static let quietText = Mono.mutedForeground
    #endif

    private func titles(_ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(track.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Mono.foreground)
                .lineLimit(1)
            Text(player.canSeek ? track.artistLine : player.phase.label)
                .font(.caption)
                .foregroundStyle(player.isFailed ? Mono.warning : Self.quietText)
                .lineLimit(1)
                .contentTransition(.opacity)
        }
    }

    #if os(macOS)
    private func likeButton(_ track: Track) -> some View {
        let liked = library.isLiked(track)
        return Button { library.toggleLike(track) } label: {
            Image(systemName: liked ? "heart.fill" : "heart").font(.system(size: 13, weight: .semibold))
        }
        .buttonStyle(MonoIconButtonStyle(diameter: 32))
        .help(liked ? "Retirer des titres aimés" : "Ajouter aux titres aimés")
        .accessibilityLabel(liked ? "Retirer des titres aimés" : "Ajouter aux titres aimés")
    }
    #endif

    private func playPause(size: CGFloat) -> some View {
        Button { player.togglePlayPause() } label: {
            ZStack {
                if player.phase.isLoading {
                    ProgressView().controlSize(.small).tint(Mono.primaryForeground)
                } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: size, weight: .semibold))
                }
            }
        }
        .buttonStyle(MonoPlayDiscButtonStyle(diameter: size * 2.2))
        .disabled(!player.canSeek)
        .accessibilityLabel(player.isPlaying ? "Pause" : "Lecture")
    }

    @ViewBuilder
    private var streamBadge: some View {
        if player.isOffline {
            Image(systemName: "arrow.down.circle.fill")
                .font(.caption)
                .foregroundStyle(Mono.mutedForeground)
                .accessibilityLabel("Téléchargé")
        } else if player.isYouTube {
            Image(systemName: "play.rectangle.fill")
                .font(.caption)
                .foregroundStyle(Mono.mutedForeground)
                .help(player.youtubeLabel)
                .accessibilityLabel(player.youtubeLabel)
        } else if player.sourceName != nil, !player.isTorrent {
            Image(systemName: "globe")
                .font(.caption)
                .foregroundStyle(Mono.mutedForeground)
                .help(player.sourceName ?? "")
                .accessibilityLabel(player.sourceName ?? "")
        } else if let source = player.sourceName {
            let s = player.streamStatus
            if s.isIdle {
                // Playing from what is already on disk: no peer count to show.
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.caption)
                    .foregroundStyle(Mono.mutedForeground)
                    .help(source)
                    .accessibilityLabel(source)
            } else {
                Label("\(s.peers)", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Mono.mutedForeground)
                    .help("\(s.peers) pairs · \(Format.speed(s.downloadSpeed))")
            }
        }
    }

    private var fraction: CGFloat {
        guard player.duration > 0 else { return 0 }
        return CGFloat(min(max(player.elapsed / player.duration, 0), 1))
    }
}

private extension View {
    /// The bar's cover gives way to the full player's flying cover (iOS).
    @ViewBuilder
    func barArtwork(_ bar: NowPlayingBar) -> some View {
        #if os(iOS)
        opacity(bar.isCopy ? 0 : 1).expansionMiniArtwork(bar.expansion, cornerRadius: 6)
        #else
        self
        #endif
    }

    /// A swipe up here opens the full player (iOS, the wide bar's sides).
    @ViewBuilder
    func barSwipeUp(_ bar: NowPlayingBar) -> some View {
        #if os(iOS)
        expansionSwipeUp(bar.expansion)
        #else
        self
        #endif
    }

    /// The bar's titles and buttons fade under the full player (iOS).
    @ViewBuilder
    func barContent(_ bar: NowPlayingBar) -> some View {
        #if os(iOS)
        expansionMiniContent(bar.expansion)
        #else
        self
        #endif
    }

    /// A cover of the full player, which the mini player's cover flies to (iOS).
    @ViewBuilder
    func expansionArtwork(cornerRadius: CGFloat, scale: CGFloat, shadow: ArtworkShadow) -> some View {
        #if os(iOS)
        modifier(PlayerArtworkSlot(cornerRadius: cornerRadius, scale: scale, shadow: shadow))
        #else
        self
        #endif
    }

    /// Pulling down here closes the full player (iOS).
    @ViewBuilder
    func expansionDismissDrag() -> some View {
        #if os(iOS)
        modifier(PlayerDismissDrag())
        #else
        self
        #endif
    }
}

private extension View {
    /// Disabled, except on tvOS: there a focused button that turns disabled
    /// throws the focus elsewhere (play during each load), so it stays
    /// focusable, dimmed, and its action checks for itself.
    @ViewBuilder
    func playerDisabled(_ disabled: Bool, dimmed opacity: Double) -> some View {
        #if os(tvOS)
        self.opacity(disabled ? opacity : 1)
        #else
        self.disabled(disabled)
        #endif
    }
}

/// A cover's shadow in the player. Named, so that the flying cover (iOS)
/// lands with the very one drawn under the cover it stands in for.
struct ArtworkShadow: Equatable {
    var opacity: Double
    var radius: CGFloat
    var y: CGFloat

    static let none = ArtworkShadow(opacity: 0, radius: 0, y: 0)
    /// The large cover.
    static let cover = ArtworkShadow(opacity: 0.4, radius: 40, y: 24)
    /// The lyrics' and queue's thumbnail.
    static let thumbnail = ArtworkShadow(opacity: 0.3, radius: 8, y: 4)

    /// As drawn under a `scaleEffect(scale)`.
    func scaled(by scale: CGFloat) -> ArtworkShadow {
        ArtworkShadow(opacity: opacity, radius: radius * scale, y: y * scale)
    }
}

#if !os(tvOS)
private extension View {
    /// Shuffle and repeat: grey when off; on, bright on a soft disc, as in
    /// Music, so the state reads at a glance (the colour alone barely did).
    func toggleLook(on: Bool) -> some View {
        foregroundStyle(on ? Mono.foreground : Mono.mutedForeground.opacity(0.7))
            .frame(width: 34 * Metrics.scale, height: 34 * Metrics.scale)
            .background { Circle().fill(Color.white.opacity(on ? 0.22 : 0)) }
            .animation(.easeOut(duration: 0.15), value: on)
    }
}
#endif

private extension View {
    func artworkShadow(_ shadow: ArtworkShadow) -> some View {
        self.shadow(color: .black.opacity(shadow.opacity), radius: shadow.radius, y: shadow.y)
    }
}

// MARK: - Full player

/// The full-screen player, over the cover blurred. On an iPhone, as in
/// Music: the cover (or the lyrics, or the queue, in its place), title and
/// artist with like and "…", the progress, the transport, the volume, then
/// lyrics · AirPlay · queue. On a large screen the lyrics or the queue stand
/// beside the cover.
struct NowPlayingView: View {
    /// What fills the cover's place (iPhone) or the side pane (large screens,
    /// where the cover stays and `.cover` shows the queue).
    enum Panel: String { case cover, lyrics, queue }

    @Environment(PlayerController.self) private var player
    @State private var library = LibraryStore.shared
    /// Set when presented modally (iOS): shows the dismiss button.
    var onDismiss: (() -> Void)?
    /// Opens an artist or album page (the player gives way to the browser).
    var onOpen: ((DeepLink) -> Void)?
    /// The blurred cover behind. Off in the iPhone's expanding player, which
    /// draws it on its card to fade it apart from the controls.
    var showsBackground = true
    @State private var scrubbing: TimeInterval?
    @AppStorage("player.panel") private var panel: Panel = .cover
    /// « Enregistrer la file comme playlist ».
    @State private var naming: PlaylistNaming?
    #if os(iOS)
    /// Compact on an iPhone on its side.
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    #if !os(tvOS)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif
    #if os(tvOS)
    /// Where the focus lands when it comes down from the tab bar.
    @FocusState private var playFocused: Bool
    /// The progress bar has the focus: left / right seek, so the panel
    /// beside it is kept out of the focus's reach meanwhile.
    @State private var scrubFocused = false
    #endif

    /// An iPhone on its side: too short for the column, wide enough for two.
    private var isLandscapePhone: Bool {
        #if os(iOS)
        verticalSizeClass == .compact
        #else
        false
        #endif
    }

    var body: some View {
        ZStack {
            if let track = player.current {
                GeometryReader { geo in
                    if isLandscapePhone {
                        landscape(track, size: geo.size)
                    } else if geo.size.width > 760, geo.size.width > geo.size.height {
                        wide(track, size: geo.size)
                    } else {
                        // An iPad upright too: beside the cover, the queue
                        // would only get a sliver of the width.
                        narrow(track)
                            .frame(maxWidth: Self.columnMaxWidth)
                            .frame(maxWidth: .infinity)
                    }
                }
            } else {
                MonoMessage(symbol: "music.note", title: "Rien en lecture",
                            message: "Lancez un titre, un album ou un mix.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // In the background, so the oversized blurred cover never sizes the page.
        .background { if showsBackground { NowPlayingBackground() } }
        .preferredColorScheme(.dark)
        .playlistNaming($naming)
    }

    // MARK: Layouts

    /// The column's width at most: an iPad upright, a tall window.
    private static let columnMaxWidth: CGFloat = 620

    /// Between the close button and the lyrics' or queue's thumbnail, which
    /// touched. The Mac has no close button (see `narrow`).
    #if os(iOS)
    private static let headerGap: CGFloat = 10
    #else
    private static let headerGap: CGFloat = 0
    #endif

    /// iPhone, iPad upright: one column that fits the screen, the cover
    /// shrinking to leave room for the controls; the lyrics or the queue
    /// take the cover's place.
    private func narrow(_ track: Track) -> some View {
        VStack(spacing: 0) {
            topBar
            Group {
                switch panel {
                case .cover:
                    cover(track)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.vertical, 8)
                        .expansionDismissDrag()
                case .lyrics:
                    VStack(spacing: 14) {
                        compactHeader(track).padding(.top, Self.headerGap)
                        LyricsPanel(track: track)
                            .padding(.horizontal, 20)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .glassPanel(cornerRadius: 18)
                    }
                case .queue:
                    VStack(spacing: 14) {
                        compactHeader(track).padding(.top, Self.headerGap)
                        QueuePanel()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .transition(.opacity)
            if panel == .cover {
                titleRow(track).padding(.top, 14)
            }
            progress.padding(.top, 16)
            transport.padding(.top, 14)
            #if os(iOS)
            VolumeRow().padding(.top, 12)
            #elseif os(macOS)
            VolumeSlider().padding(.top, 12)
            #endif
            bottomBar().padding(.top, 10)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 6)
        #if os(macOS)
        // Nothing above the column: it began right under the toolbar.
        .padding(.top, 12)
        #endif
    }

    /// iPhone on its side: the cover (or the lyrics, or the queue, in its
    /// place) on the left at the screen's height, the titles and the controls
    /// on the right.
    private func landscape(_ track: Track, size: CGSize) -> some View {
        let padding = EdgeInsets(top: 8, leading: 24, bottom: 8, trailing: 24)
        let spacing: CGFloat = 32
        // The controls keep the width the transport row needs (shuffle,
        // previous, play, next, repeat): the cover takes what is left, up to
        // the height.
        let controlsWidth: CGFloat = 320
        let side = max(0, min(size.height - padding.top - padding.bottom,
                              size.width - padding.leading - padding.trailing - spacing - controlsWidth,
                              size.width * 0.5))
        return HStack(spacing: spacing) {
            Group {
                switch panel {
                case .cover:
                    cover(track)
                        .frame(width: side, height: side)
                        .expansionDismissDrag()
                case .lyrics:
                    LyricsPanel(track: track)
                        .padding(.horizontal, 20)
                        .frame(width: side, height: side)
                        .glassPanel(cornerRadius: 18)
                case .queue:
                    QueuePanel()
                        .frame(width: side, height: side)
                }
            }
            .transition(.opacity)
            .accessibilityElement(children: .contain)
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                Group {
                    if panel == .cover {
                        titleRow(track)
                    } else {
                        // The cover's way back, and where it flies to.
                        compactHeader(track)
                    }
                }
                progress.padding(.top, 14)
                transport.padding(.top, 6)
                #if os(iOS)
                VolumeRow().padding(.top, 8)
                #endif
                bottomBar().padding(.top, 6)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Its rows have fixed heights and its text one line each: the
            // text is kept to what the screen's height holds, or the bottom
            // row (lyrics, AirPlay, queue) would leave the screen.
            .dynamicTypeSize(...(size.height < 340 ? DynamicTypeSize.large
                                 : size.height < 380 ? .accessibility1 : .accessibility2))
            // VoiceOver: close, the titles and the controls first, as in
            // portrait, then the lyrics or the queue on the left.
            .accessibilityElement(children: .contain)
            .accessibilitySortPriority(1)
        }
        .padding(padding)
    }

    /// iPad, Mac, Apple TV: the cover and its controls, the lyrics or the
    /// queue beside.
    private func wide(_ track: Track, size: CGSize) -> some View {
        #if os(tvOS)
        // A TV: a column wide enough for the transport row (about 630 pt)
        // and a title on two lines; the cover takes the height the rest
        // leaves, centred.
        let column: CGFloat = 640
        let spacing: CGFloat = 24
        return HStack(alignment: .center, spacing: 64 * Metrics.scale) {
            VStack(alignment: .leading, spacing: spacing) {
                cover(track)
                    .frame(maxWidth: column * Self.wideCoverScale)
                    .frame(maxWidth: .infinity)
                titleRow(track)
                progress
                transport
                bottomBar(wide: true)
            }
            .frame(width: column)
            widePanel(track)
                .frame(maxWidth: 620 * Metrics.scale, maxHeight: size.height * 0.8)
                // Right from the buttons under the bar reaches the queue.
                .focusSection()
                // Else right from the progress bar would seek and leave for the panel.
                .disabled(scrubFocused)
        }
        .padding(.horizontal, 56 * Metrics.scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) { topBar.padding(.horizontal, 16) }
        .defaultFocus($playFocused, true, priority: .userInitiated)
        #else
        let margin = 56 * Metrics.scale
        let gap = 64 * Metrics.scale
        // Half the width at most, never narrower than the transport row.
        let column = min(440 * Metrics.scale, max(320, (size.width - 2 * margin - gap) / 2))
        let panelWidth = max(0, min(620 * Metrics.scale, size.width - 2 * margin - gap - column))
        // The close button above, not over the cover; the cover takes the
        // height the controls leave (up to the column's width), so they all
        // stay on screen in a short window; the panel spans the column's
        // height, so both share their top and bottom edges, as in Music.
        return VStack(spacing: 0) {
            topBar.padding(.horizontal, 16)
            HStack(alignment: .top, spacing: gap) {
                VStack(alignment: .leading, spacing: 18 * Metrics.scale) {
                    cover(track)
                        .frame(maxWidth: column, maxHeight: column)
                        .expansionDismissDrag()
                    titleRow(track)
                    progress
                    transport
                    #if os(iOS)
                    VolumeRow()
                    #elseif os(macOS)
                    VolumeSlider()
                    #endif
                    bottomBar(wide: true)
                }
                .frame(width: column)
                // The panel's room: it is laid over it, at the column's height.
                Color.clear.frame(width: panelWidth, height: 0)
            }
            .overlay(alignment: .topTrailing) {
                widePanel(track)
                    .frame(width: panelWidth)
                    .frame(maxHeight: .infinity)
            }
            .padding(.horizontal, margin)
            .padding(.vertical, 16 * Metrics.scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        #endif
    }

    /// Beside the cover: the lyrics, else the queue.
    @ViewBuilder
    private func widePanel(_ track: Track) -> some View {
        if panel == .lyrics {
            LyricsPanel(track: track)
                .padding(.horizontal, 24 * Metrics.scale)
                .glassPanel(cornerRadius: 20 * Metrics.scale)
        } else {
            QueuePanel()
                .padding(16 * Metrics.scale)
                .glassPanel(cornerRadius: 20 * Metrics.scale)
        }
    }

    /// The cover's share of the column width beside the queue. Smaller on
    /// tvOS, so the controls fit under it on a TV (at most: it also shrinks
    /// to the height left).
    #if os(tvOS)
    private static let wideCoverScale: CGFloat = 0.6
    #else
    private static let wideCoverScale: CGFloat = 1
    #endif

    // MARK: Pieces

    /// Close on the left; the sleep timer, when one runs, on the right.
    @ViewBuilder
    private var topBar: some View {
        if onDismiss != nil || player.sleepTimerActive {
            HStack {
                if let onDismiss {
                    Button(action: onDismiss) {
                        Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Mono.foreground)
                            .frame(width: 44, height: 44)
                            .glassSurface(Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fermer le lecteur")
                }
                Spacer()
                if player.sleepTimerActive {
                    Menu { sleepItems } label: {
                        Label {
                            if let deadline = player.sleepDeadline {
                                Text(deadline, style: .timer)
                            } else {
                                Text("Fin du titre")
                            }
                        } icon: { Image(systemName: "moon.fill") }
                        .font(MonoFont.caption)
                        .monospacedDigit()
                        #if !os(tvOS)
                        .foregroundStyle(Mono.foreground)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .glassSurface(Capsule())
                        #endif
                    }
                    .menuStyle(.button)
                    #if os(tvOS)
                    // A glass pill that turns white when focused (`.plain` barely shows it).
                    .buttonStyle(MonoPillButtonStyle(selected: false))
                    #else
                    .buttonStyle(.plain)
                    #endif
                    .accessibilityLabel("Minuteur de sommeil")
                }
            }
            .frame(height: 48 * Metrics.scale)
            .expansionDismissDrag()
        }
    }

    private func cover(_ track: Track) -> some View {
        let scale: CGFloat = player.isPlaying || player.phase.isLoading ? 1 : 0.9
        return ArtworkView(url: track.artworkURL, cornerRadius: 18 * Metrics.scale)
            .aspectRatio(1, contentMode: .fit)
            .artworkShadow(.cover)
            .scaleEffect(scale)
            .animation(.spring(response: 0.45, dampingFraction: 0.8), value: player.isPlaying)
            .expansionArtwork(cornerRadius: 18 * Metrics.scale, scale: scale, shadow: .cover)
            .accessibilityHidden(true)
    }

    /// Lyrics and queue: the cover shrinks to a thumbnail above them; touch
    /// it to bring the cover back.
    private func compactHeader(_ track: Track) -> some View {
        HStack(spacing: 12) {
            Button { show(.cover) } label: {
                ArtworkView(url: track.artworkURL, cornerRadius: 8)
                    .frame(width: 56, height: 56)
                    .artworkShadow(.thumbnail)
                    .expansionArtwork(cornerRadius: 8, scale: 1, shadow: .thumbnail)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Afficher la pochette")
            titles(track, compact: true)
            Spacer(minLength: 8)
            likeButton
            moreMenu(track)
        }
        .expansionDismissDrag()
    }

    private func titleRow(_ track: Track) -> some View {
        HStack(alignment: .center, spacing: 10) {
            titles(track, compact: false)
            Spacer(minLength: 8)
            likeButton
            moreMenu(track)
        }
    }

    private func titles(_ track: Track, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3 * Metrics.scale) {
            HStack(spacing: 8) {
                Text(track.title)
                    .font(compact ? MonoFont.body.weight(.semibold) : MonoFont.sectionTitle)
                    .tracking(compact ? 0 : -0.4)
                    .foregroundStyle(Mono.foreground)
                    // A phone on its side: its rows fill the height exactly.
                    .lineLimit(compact || isLandscapePhone ? 1 : Self.titleLines)
                if track.explicit { ExplicitBadge() }
            }
            artistLink(track, compact: compact)
        }
    }

    /// The title's lines beside like and "…". Two on a phone, an iPad and a
    /// TV, where one cut many titles after a few words.
    #if os(macOS)
    private static let titleLines = 1
    #else
    private static let titleLines = 2
    #endif

    /// Catalog ids only: direct sources (Bandcamp, Audiomack, SoundCloud, hearthis) have
    /// no artist or album page.
    private static func catalogId(_ id: String?) -> String? {
        guard let id, !id.isEmpty, !id.contains(":") else { return nil }
        return id
    }

    /// The artists, opening the artist's page; a menu when there are several.
    @ViewBuilder
    private func artistLink(_ track: Track, compact: Bool) -> some View {
        let linkable = track.artists.filter { Self.catalogId($0.id) != nil }
        let label = Text(track.artistLine)
            .font(compact ? MonoFont.secondary : MonoFont.body)
            .lineLimit(1)
            .monoLinkForeground(Color.white.opacity(0.72))
        if let onOpen, Self.catalogId(track.id) != nil, !linkable.isEmpty {
            if linkable.count == 1 {
                Button { onOpen(.artist(linkable[0].id)) } label: { label }
                    .buttonStyle(MonoTextLinkButtonStyle())
                    .accessibilityHint("Ouvre la page de l'artiste")
            } else {
                Menu {
                    ForEach(linkable) { artist in
                        Button(artist.name) { onOpen(.artist(artist.id)) }
                    }
                } label: { label }
                .menuStyle(.button)
                .buttonStyle(MonoTextLinkButtonStyle())
                .accessibilityHint("Choisir un artiste à ouvrir")
            }
        } else {
            label
        }
    }

    private var likeButton: some View {
        let liked = player.current.map(library.isLiked) ?? false
        return Button {
            if let track = player.current { library.toggleLike(track) }
        } label: {
            Image(systemName: liked ? "heart.fill" : "heart")
                .font(.system(size: 17 * Metrics.scale, weight: .semibold))
                #if !os(tvOS)
                .foregroundStyle(liked ? Mono.foreground : Color.white.opacity(0.75))
                #endif
                .contentTransition(.symbolEffect(.replace))
                #if !os(tvOS)
                .frame(width: 36 * Metrics.scale, height: 36 * Metrics.scale)
                .glassSurface(Circle())
                .contentShape(Circle())
                .touchMargin(horizontal: 4, vertical: 4)
                #endif
        }
        #if os(tvOS)
        // A white disc when focused, like the transport (`.plain` barely shows it).
        .buttonStyle(MonoIconButtonStyle(diameter: 36 * Metrics.scale))
        #else
        .buttonStyle(.plain)
        #endif
        #if os(iOS)
        .sensoryFeedback(.impact(weight: .light), trigger: liked)
        #endif
        .disabled(player.current == nil)
        .monoIconLabel(liked ? "Retirer des titres aimés" : "Ajouter aux titres aimés")
    }

    /// Everything else about the track: playlist, radio, sleep timer, its
    /// pages, sharing, where it plays from.
    private func moreMenu(_ track: Track) -> some View {
        Menu {
            #if os(tvOS)
            // First: a text cannot take the focus, and the menu only scrolls
            // to what does. At the end, it stayed cut.
            PlayerSourceSection()
            #endif
            Button { library.addToPlaylist([track]) } label: {
                Label("Ajouter à une playlist", systemImage: "text.badge.plus")
            }
            Button {
                naming = .new(tracks: player.queue, name: PlaylistNaming.queueName(radioName: player.radioName))
            } label: {
                Label("Enregistrer la file comme playlist", systemImage: "music.note.list")
            }
            .disabled(player.queue.isEmpty)
            if !track.isFromSite {
                Button { player.startRadio(from: track) } label: {
                    Label("Lancer la radio", systemImage: "dot.radiowaves.left.and.right")
                }
                .disabled(track.artists.isEmpty || player.isStartingRadio)
            }
            Menu { sleepItems } label: {
                Label("Minuteur", systemImage: player.sleepTimerActive ? "moon.fill" : "moon")
            }
            if let onOpen, Self.catalogId(track.id) != nil {
                if let releaseId = Self.catalogId(track.releaseId) {
                    Button { onOpen(.album(releaseId)) } label: {
                        Label("Voir l'album", systemImage: "square.stack")
                    }
                }
                ForEach(track.artists.filter { Self.catalogId($0.id) != nil }) { artist in
                    Button { onOpen(.artist(artist.id)) } label: {
                        Label("Voir \(artist.name)", systemImage: "music.mic")
                    }
                }
            }
            ShareTrackItem(track: track)
            #if !os(tvOS)
            PlayerSourceSection()
            #endif
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17 * Metrics.scale, weight: .semibold))
                #if !os(tvOS)
                .foregroundStyle(Color.white.opacity(0.75))
                .frame(width: 36 * Metrics.scale, height: 36 * Metrics.scale)
                .glassSurface(Circle())
                .contentShape(Circle())
                .touchMargin(horizontal: 4, vertical: 4)
                #endif
        }
        .menuStyle(.button)
        // Opened upwards, it was read from the bottom: 90 min first, 5 last.
        .menuOrder(.fixed)
        #if os(tvOS)
        .buttonStyle(MonoIconButtonStyle(diameter: 36 * Metrics.scale))
        #else
        .buttonStyle(.plain)
        #endif
        .monoIconLabel("Plus")
    }

    @ViewBuilder
    private var sleepItems: some View {
        ForEach(PlayerController.sleepChoices, id: \.self) { minutes in
            Button("\(minutes) min") { player.setSleepTimer(minutes: minutes) }
        }
        Button("Fin du titre") { player.sleepAfterCurrentTrack() }
        if player.sleepTimerActive {
            Divider()
            Button("Désactiver le minuteur", role: .destructive) { player.setSleepTimer(minutes: nil) }
        }
    }

    // MARK: Progress

    #if os(iOS)
    /// The thin bar taken from around it too: 44 pt high under a thumb.
    private static let scrubTouchSlop: CGFloat = 13
    #elseif os(macOS)
    private static let scrubTouchSlop: CGFloat = 0
    #endif

    private var progress: some View {
        VStack(spacing: 6) {
            #if os(tvOS)
            // Across the column, alone in its section: left / right seek.
            PlayerScrubBar(scrubbing: $scrubbing, onFocusChange: { scrubFocused = $0 })
                .focusSection()
            #else
            PlayerScrubBar(scrubbing: $scrubbing, touchSlop: Self.scrubTouchSlop)
            #endif
            Group {
                #if !os(tvOS)
                // Not on a phone on its side: its rows fill the height
                // exactly (`landscape()`), a second line would push the
                // bottom row off screen.
                if dynamicTypeSize.isAccessibilitySize && !isLandscapePhone {
                    // The times alone fill the row at these sizes: the badge
                    // goes under them instead of over them.
                    VStack(spacing: 4) {
                        PlayerTimes(scrubbing: scrubbing)
                        PlayerSourceBadge()
                    }
                } else {
                    timesAndBadge
                }
                #else
                timesAndBadge
                #endif
            }
            .font(MonoFont.caption)
            .monospacedDigit()
            .foregroundStyle(Self.quietText)
        }
    }

    /// The times and the source, over the blurred cover: brighter than the
    /// pages' muted grey, which a pale cover swallowed. A TV keeps the grey.
    #if os(tvOS)
    fileprivate static let quietText = Mono.mutedForeground
    #else
    fileprivate static let quietText = Color.white.opacity(0.7)
    #endif

    private var timesAndBadge: some View {
        ZStack {
            PlayerTimes(scrubbing: scrubbing)
            PlayerSourceBadge()
                .frame(maxWidth: 200 * Metrics.scale)
        }
    }

    // MARK: Transport

    private var transport: some View {
        // Flexible gaps: on a narrow screen (an iPhone with Display Zoom,
        // 375 pt) fixed ones made the row wider than the column.
        HStack(spacing: 0) {
            shuffleButton
            Spacer(minLength: 4 * Metrics.scale)
            transportButtons
            Spacer(minLength: 4 * Metrics.scale)
            repeatButton
        }
        .frame(maxWidth: 346 * Metrics.scale)
        .frame(maxWidth: .infinity)
        #if os(tvOS)
        // A row of its own for vertical moves (see `bottomBar`).
        .focusSection()
        #endif
    }

    private var shuffleButton: some View {
        Button { player.toggleShuffle() } label: {
            Image(systemName: "shuffle").font(.system(size: 16 * Metrics.scale, weight: .semibold))
                #if !os(tvOS)
                .toggleLook(on: player.isShuffled)
                #endif
        }
        #if os(tvOS)
        // The label's own colour would stay light on the white focus disc.
        .buttonStyle(PlayerToggleButtonStyle(selected: player.isShuffled, diameter: 40 * Metrics.scale))
        #else
        .buttonStyle(MonoIconButtonStyle(diameter: 40 * Metrics.scale))
        #endif
        .monoIconLabel("Aléatoire")
        .accessibilityValue(player.isShuffled ? "Activé" : "Désactivé")
    }

    private var repeatButton: some View {
        Button { player.cycleRepeat() } label: {
            Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                .font(.system(size: 16 * Metrics.scale, weight: .semibold))
                #if !os(tvOS)
                .toggleLook(on: player.repeatMode != .off)
                #endif
        }
        #if os(tvOS)
        .buttonStyle(PlayerToggleButtonStyle(selected: player.repeatMode != .off, diameter: 40 * Metrics.scale))
        #else
        .buttonStyle(MonoIconButtonStyle(diameter: 40 * Metrics.scale))
        #endif
        .monoIconLabel("Répéter")
        .accessibilityValue(player.repeatMode == .off ? "Désactivé" : player.repeatMode == .all ? "Toute la file" : "Ce titre")
    }

    private var transportButtons: some View {
        HStack(spacing: 28 * Metrics.scale) {
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 22 * Metrics.scale)) }
                .buttonStyle(MonoIconButtonStyle(diameter: 52 * Metrics.scale))
                .accessibilityLabel("Titre précédent")
            Button {
                guard player.canSeek else { return }
                player.togglePlayPause()
            } label: {
                ZStack {
                    if player.phase.isLoading {
                        ProgressView().tint(Mono.primaryForeground)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 26 * Metrics.scale, weight: .semibold))
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
            }
            .buttonStyle(MonoPlayDiscButtonStyle(diameter: 66 * Metrics.scale))
            .playerDisabled(!player.canSeek, dimmed: 0.6)
            #if os(tvOS)
            .focused($playFocused)
            #endif
            .accessibilityLabel(player.isPlaying ? "Pause" : "Lecture")
            Button {
                guard player.hasNext else { return }
                player.next()
            } label: { Image(systemName: "forward.fill").font(.system(size: 22 * Metrics.scale)) }
                .buttonStyle(MonoIconButtonStyle(diameter: 52 * Metrics.scale))
                .playerDisabled(!player.hasNext, dimmed: 0.35)
                .accessibilityLabel("Titre suivant")
        }
    }

    // MARK: Bottom bar

    /// Lyrics · AirPlay · queue. `wide`: the queue stands beside the cover
    /// unless the lyrics do (iPad, Mac), and its button says so.
    private func bottomBar(wide: Bool = false) -> some View {
        let queueShown = wide ? panel != .lyrics : panel == .queue
        return HStack {
            PlayerToolButton(symbol: panel == .lyrics ? "quote.bubble.fill" : "quote.bubble",
                             label: panel == .lyrics ? "Masquer les paroles" : "Paroles",
                             active: panel == .lyrics) { show(panel == .lyrics ? .cover : .lyrics) }
            Spacer()
            #if os(iOS)
            AirPlayButton(diameter: 40)
                .frame(width: 40, height: 40)
            Spacer()
            #endif
            PlayerToolButton(symbol: "list.bullet", label: "File d'attente", active: queueShown) {
                show(wide ? .queue : panel == .queue ? .cover : .queue)
            }
        }
        .padding(.horizontal, 16)
        #if os(tvOS)
        // Its buttons sit at the ends: as a section, down from Play (in the
        // middle, nothing right under it) lands on the nearest one.
        .focusSection()
        #endif
    }

    private func show(_ new: Panel) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) { panel = new }
    }
}

// MARK: - What moves while a track plays

// Views of their own, not parts of the player: the position moves twice a
// second and a torrent's figures every second. Redrawn as often, the player's
// open menu lost one tap in two.

private struct PlayerScrubBar: View {
    @Environment(PlayerController.self) private var player
    @Binding var scrubbing: TimeInterval?
    #if os(tvOS)
    let onFocusChange: (Bool) -> Void
    #else
    let touchSlop: CGFloat
    #endif

    var body: some View {
        #if os(tvOS)
        ScrubBar(elapsed: player.elapsed, duration: player.duration, enabled: player.canSeek,
                 scrubbing: $scrubbing, onFocusChange: onFocusChange) { player.seek(to: $0) }
        #else
        ScrubBar(elapsed: player.elapsed, duration: player.duration, enabled: player.canSeek,
                 touchSlop: touchSlop, scrubbing: $scrubbing) { player.seek(to: $0) }
        #endif
    }
}

private struct PlayerTimes: View {
    @Environment(PlayerController.self) private var player
    let scrubbing: TimeInterval?

    var body: some View {
        HStack {
            Text(Format.position(scrubbing ?? player.elapsed))
            Spacer()
            Text(Format.duration(player.duration))
        }
    }
}

/// Between the times, as Music shows "Lossless": loading, else where the
/// track plays from.
private struct PlayerSourceBadge: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        Group {
            if player.phase.isLoading || player.isFailed {
                Text(player.phase.label)
                    .foregroundStyle(player.isFailed ? Mono.warning : NowPlayingView.quietText)
            } else if player.isOffline {
                Label("Sur l'appareil", systemImage: "arrow.down.circle.fill")
            } else if player.isYouTube {
                Label(player.youtubeLabel, systemImage: "play.rectangle.fill")
            } else if player.isTorrent, let source = player.sourceName, playsFromReceived {
                Label(source, systemImage: "antenna.radiowaves.left.and.right")
            } else if player.isTorrent {
                let s = player.streamStatus
                Label("\(s.peers) pairs · \(Format.speed(s.downloadSpeed))", systemImage: "antenna.radiowaves.left.and.right")
            } else if let source = player.sourceName {
                Label(source, systemImage: "globe")
            }
        }
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
        // Smaller before it is cut: large text sizes lost the bitrate.
        .minimumScaleFactor(0.75)
        .truncationMode(.middle)
        .accessibilityLabel(sourceDetail ?? player.phase.label)
    }

    /// No peer and nothing coming in while the track plays (or is paused):
    /// it plays from what was already received. Connecting looks the same
    /// at first, and nothing has been received then.
    private var playsFromReceived: Bool {
        player.streamStatus.isIdle && (player.phase == .playing || player.phase == .paused)
    }

    /// The source, in full: the torrent's name and health, the site, or the YouTube video.
    private var sourceDetail: String? {
        if player.isOffline { return "Téléchargé, lu depuis l'appareil" }
        if player.isYouTube {
            var line = YouTubeSource.sourceName
            if let video = player.youtubeDetail { line += " · \(video.codec) · \(video.title)" }
            // Its file could not be built: streamed, without equalizer nor normalization.
            if player.youtubeStreamed { line += ", flux direct sans égaliseur" }
            // Its torrent downloads behind it (cached for next time, or switched to).
            if let progress = player.torrentBehindProgress { line += " · autre version en préparation, \(Int(progress * 100)) %" }
            return line
        }
        guard let source = player.sourceName else { return nil }
        if player.isSoundCloudStandIn, let progress = player.torrentBehindProgress {
            return "\(source) · autre version en préparation, \(Int(progress * 100)) %"
        }
        guard player.isTorrent else { return source }
        let s = player.streamStatus
        if playsFromReceived { return "\(source) · torrent, lu depuis les données déjà reçues" }
        return "\(source) · \(s.peers) pairs · \(Format.speed(s.downloadSpeed)) · \(Int(s.totalProgress * 100)) %"
    }
}

/// Where the track plays from, in the player's menu. Without the figures of a
/// torrent (the badge has them), which would redraw the menu under the finger.
private struct PlayerSourceSection: View {
    @Environment(PlayerController.self) private var player

    private var detail: String? {
        if player.isOffline { return "Téléchargé, lu depuis l'appareil" }
        if player.isYouTube {
            var line = YouTubeSource.sourceName
            if let video = player.youtubeDetail { line += " · \(video.codec)" }
            if player.youtubeStreamed { line += " · flux direct sans égaliseur" }
            // The title last and short: a third line pushed the other rows.
            if let title = player.youtubeDetail?.title {
                line += " · " + (title.count > 40 ? title.prefix(39).trimmingCharacters(in: .whitespaces) + "…" : title)
            }
            return line
        }
        guard let source = player.sourceName else {
            // Its place kept: the rows moved under the finger once it was found.
            return player.phase.isLoading ? "Recherche en cours…" : nil
        }
        return player.isTorrent ? "\(source) · torrent" : source
    }

    var body: some View {
        if let detail { Section("Source") { Text(Self.unbroken(detail)) } }
    }

    /// The menu broke the line inside « kbit/s »: word joiners keep it whole.
    private static func unbroken(_ source: String) -> String {
        source.replacingOccurrences(of: " kbit/s", with: "\u{A0}kbit\u{2060}/\u{2060}s")
    }
}

/// The player's backdrop: the cover blurred and darkened, over the page
/// colour. Apart from the player so the iPhone's expanding card can fade it
/// in before the controls.
struct NowPlayingBackground: View {
    @Environment(PlayerController.self) private var player
    /// Under the status bar and the home indicator too; the expanding card
    /// (iOS) lays it out at the window's size itself instead.
    var ignoresSafeArea = true

    var body: some View {
        if ignoresSafeArea {
            backdrop.ignoresSafeArea()
        } else {
            backdrop
        }
    }

    /// Dark enough for the grey text and buttons over a pale cover (a TV,
    /// seen from afar, keeps the lighter one).
    #if os(tvOS)
    private static let shade = [Color.black.opacity(0.1), Color.black.opacity(0.45)]
    #else
    private static let shade = [Color.black.opacity(0.4), Color.black.opacity(0.6)]
    #endif

    private var backdrop: some View {
        Color(red: 11 / 255, green: 13 / 255, blue: 17 / 255)
            .overlay {
                if let url = player.current?.artworkURL {
                    CachedImage(url: url, size: 250, fade: 0.6) { Color.clear }
                        .blur(radius: 80, opaque: true)
                        .brightness(-0.3)
                        .saturation(1.3)
                        .opacity(0.75)
                }
            }
            .overlay {
                LinearGradient(colors: Self.shade, startPoint: .top, endPoint: .bottom)
            }
            .clipped()
            .accessibilityHidden(true)
    }
}


// MARK: - Tab bar accessory (iOS 26)

#if os(iOS)
/// The player in the tab bar's accessory, as in Apple Music: the system draws
/// the glass, above the tab bar, or beside it (`inline`) once the tab bar
/// has shrunk on scroll, where only the title and play / pause fit.
@available(iOS 26.0, *)
struct NowPlayingAccessory: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    /// The full player grows out of this capsule.
    let expansion: PlayerExpansion
    var onExpand: () -> Void

    var body: some View {
        let inline = placement == .inline
        MiniAccessoryRow(inline: inline, expansion: expansion, onExpand: onExpand)
            // The copy on the growing card takes the same row.
            .onChange(of: inline, initial: true) { _, inline in expansion.miniIsInline = inline }
    }
}

/// The accessory's row: in the accessory, and copied (`isCopy`) on the top
/// edge of the full player's card while it grows out of the accessory or
/// shrinks back into it. The copy leaves its cover to the flying one.
struct MiniAccessoryRow: View {
    @Environment(PlayerController.self) private var player
    let inline: Bool
    /// None for the copy: it reports no frame and hides nothing.
    var expansion: PlayerExpansion?
    var isCopy = false
    var onExpand: () -> Void = {}

    var body: some View {
        if let track = player.current {
            HStack(spacing: 10) {
                Button(action: onExpand) {
                    HStack(spacing: 10) {
                        ArtworkView(url: track.artworkURL, cornerRadius: inline ? 5 : 6)
                            .frame(width: inline ? 26 : 32, height: inline ? 26 : 32)
                            .opacity(isCopy ? 0 : 1)
                            .expansionMiniArtwork(expansion, cornerRadius: inline ? 5 : 6)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Mono.foreground)
                            if !inline {
                                Text(player.canSeek ? track.artistLine : player.phase.label)
                                    .font(.caption)
                                    // Brighter than the pages' grey: covers pass behind.
                                    .foregroundStyle(player.isFailed ? Mono.warning : Mono.foreground.opacity(0.75))
                                    .contentTransition(.opacity)
                            }
                        }
                        .lineLimit(1)
                        .expansionMiniContent(expansion)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Ouvre le lecteur")

                Button { player.togglePlayPause() } label: {
                    ZStack {
                        if player.phase.isLoading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 19, weight: .semibold))
                                .contentTransition(.symbolEffect(.replace))
                        }
                    }
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!player.canSeek)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Lecture")
                .expansionMiniContent(expansion)

                if !inline {
                    Button { player.next() } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!player.hasNext)
                    .accessibilityLabel("Titre suivant")
                    .expansionMiniContent(expansion)
                }
            }
            .foregroundStyle(Mono.foreground)
            .padding(.leading, inline ? 6 : 10)
            .padding(.trailing, 8)
            // The whole capsule the system draws: where the full player grows from.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The system's glass is almost clear: what scrolls under it mixed
            // with the titles. Not on the copy, which rides the card's own backdrop.
            .background {
                if !isCopy { Capsule().fill(.black.opacity(0.3)).allowsHitTesting(false) }
            }
            .expansionMiniSurface(expansion)
            .expansionSwipeUp(expansion)
        }
    }
}
#endif
