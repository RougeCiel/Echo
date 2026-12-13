import EchoKit
import SwiftUI

extension PlayerController {
    var canSeek: Bool { phase == .playing || phase == .paused }
}

private extension PlayerController {
    var isFailed: Bool { if case .failed = phase { return true } else { return false } }
    /// The track that follows when this one ends, by the repeat mode.
    var upNext: Track? {
        index.flatMap { QueueOrder.next(after: $0, count: queue.count, repeat: repeatMode) }.map { queue[$0] }
    }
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
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }
    #else
    private let compact = false
    #endif
    @State private var scrubbing: TimeInterval?

    var body: some View {
        if let track = player.current {
            Group {
                if compact { compactBar(track) } else { wideBar(track) }
            }
            .glassPanel(cornerRadius: compact ? 22 : 16, interactive: true)
            .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // iPhone
    private func compactBar(_ track: Track) -> some View {
        HStack(spacing: 12) {
            Button(action: onExpand) {
                HStack(spacing: 12) {
                    ArtworkView(url: track.artworkURL, cornerRadius: 6).frame(width: 42, height: 42)
                    titles(track)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Ouvre le lecteur")
            playPause(size: 20)
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.system(size: 18)) }
                .buttonStyle(MonoIconButtonStyle(diameter: 38))
                .disabled(!player.hasNext)
                .accessibilityLabel("Titre suivant")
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
        }
    }

    // Mac, iPad
    private func wideBar(_ track: Track) -> some View {
        HStack(spacing: 16) {
            Button(action: onExpand) {
                HStack(spacing: 12) {
                    ArtworkView(url: track.artworkURL, cornerRadius: 6).frame(width: 52, height: 52)
                    titles(track)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHint("Ouvre le lecteur")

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
                .foregroundStyle(Mono.mutedForeground)
            }
            .frame(minWidth: 260, maxWidth: 460)

            HStack(spacing: 8) {
                streamBadge
                Button(action: onExpand) { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 13, weight: .semibold)) }
                    .buttonStyle(MonoIconButtonStyle(diameter: 32))
                    .help("Lecteur plein écran")
                    .accessibilityLabel("Ouvrir le lecteur")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func titles(_ track: Track) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(track.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Mono.foreground)
                .lineLimit(1)
            Text(player.canSeek ? track.artistLine : player.phase.label)
                .font(.caption)
                .foregroundStyle(player.isFailed ? Mono.warning : Mono.mutedForeground)
                .lineLimit(1)
                .contentTransition(.opacity)
        }
    }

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
        } else if player.sourceName != nil, !player.isTorrent {
            Image(systemName: "globe")
                .font(.caption)
                .foregroundStyle(Mono.mutedForeground)
                .help(player.sourceName ?? "")
                .accessibilityLabel(player.sourceName ?? "")
        } else if player.sourceName != nil {
            let s = player.streamStatus
            Label("\(s.peers)", systemImage: "antenna.radiowaves.left.and.right")
                .font(.caption.monospacedDigit())
                .foregroundStyle(Mono.mutedForeground)
                .help("\(s.seeds) seeds · \(s.peers) pairs · \(Format.speed(s.downloadSpeed))")
        }
    }

    private var fraction: CGFloat {
        guard player.duration > 0 else { return 0 }
        return CGFloat(min(max(player.elapsed / player.duration, 0), 1))
    }
}

// MARK: - Full player

/// The full-screen player (#fullscreen-cover-overlay): the cover blurred over
/// the whole screen, the artwork card, title and artists left-aligned, the
/// progress, transport with the white play disc, then the torrent health and
/// the queue (where the web shows lyrics).
struct NowPlayingView: View {
    @Environment(PlayerController.self) private var player
    @State private var library = LibraryStore.shared
    /// Set when presented modally (iOS): shows the dismiss button.
    var onDismiss: (() -> Void)?
    /// Opens an artist or album page (the player gives way to the browser).
    var onOpen: ((DeepLink) -> Void)?
    @State private var scrubbing: TimeInterval?
    @AppStorage("player.showsLyrics") private var showsLyrics = false

    var body: some View {
        ZStack {
            if let track = player.current {
                GeometryReader { geo in
                    let wide = geo.size.width > 760
                    if wide {
                        HStack(alignment: .center, spacing: 64 * Metrics.scale) {
                            mediaColumn(track, width: min(geo.size.height * 0.5, 440 * Metrics.scale), lyricsInPlace: false)
                            Group {
                                if showsLyrics {
                                    LyricsPanel(track: track)
                                        .padding(.horizontal, 24 * Metrics.scale)
                                        .glassPanel(cornerRadius: 20 * Metrics.scale)
                                } else {
                                    queuePane(scrolls: true)
                                }
                            }
                            .frame(maxWidth: 620 * Metrics.scale, maxHeight: geo.size.height * 0.8)
                        }
                        .padding(.horizontal, 56 * Metrics.scale)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            VStack(spacing: 28) {
                                mediaColumn(track, width: min(geo.size.width - 48, 420), lyricsInPlace: true)
                                queuePane(scrolls: false)
                            }
                            .padding(.horizontal, 24)
                            .padding(.top, onDismiss == nil ? 24 : 64)
                            .padding(.bottom, 40)
                            .frame(maxWidth: .infinity)
                        }
                        .scrollIndicators(.hidden)
                    }
                }
            } else {
                MonoMessage(symbol: "music.note", title: "Rien en lecture",
                            message: "Lance un album depuis la recherche.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // In the background, so the oversized blurred cover never sizes the page.
        .background { background }
        .overlay(alignment: .topLeading) {
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Mono.foreground)
                        .frame(width: 44, height: 44)
                        .glassSurface(Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 16)
                .padding(.top, 8)
                .accessibilityLabel("Fermer le lecteur")
            }
        }
        .preferredColorScheme(.dark)
    }

    private var background: some View {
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
                LinearGradient(colors: [Color.black.opacity(0.1), Color.black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
            }
            .clipped()
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }

    /// `lyricsInPlace`: on a narrow screen the lyrics take the cover's place.
    private func mediaColumn(_ track: Track, width: CGFloat, lyricsInPlace: Bool) -> some View {
        VStack(alignment: .leading, spacing: 18 * Metrics.scale) {
            if lyricsInPlace && showsLyrics {
                LyricsPanel(track: track)
                    .padding(.horizontal, 20)
                    .frame(width: width, height: width)
                    .glassPanel(cornerRadius: 18 * Metrics.scale)
                    .transition(.opacity)
            } else {
                let cover = lyricsInPlace ? width : width * Self.wideCoverScale
                ArtworkView(url: track.artworkURL, cornerRadius: 18 * Metrics.scale)
                    .frame(width: cover, height: cover)
                    .shadow(color: .black.opacity(0.4), radius: 40, y: 24)
                    .scaleEffect(player.isPlaying || player.phase.isLoading ? 1 : 0.94)
                    .animation(.spring(response: 0.45, dampingFraction: 0.8), value: player.isPlaying)
                    .transition(.opacity)
            }

            HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4 * Metrics.scale) {
                HStack(spacing: 8) {
                    Text(track.title)
                        .font(MonoFont.sectionTitle)
                        .tracking(-0.4)
                        .foregroundStyle(Mono.foreground)
                        .lineLimit(2)
                    if track.explicit { ExplicitBadge() }
                }
                artistLink(track)
                if let album = track.releaseTitle {
                    albumLink(track, title: album)
                }
            }
                Spacer(minLength: 0)
                lyricsButton
            }

            VStack(spacing: 4) {
                ScrubBar(elapsed: player.elapsed, duration: player.duration, enabled: player.canSeek,
                         scrubbing: $scrubbing) { player.seek(to: $0) }
                HStack {
                    Text(Format.position(scrubbing ?? player.elapsed))
                    Spacer()
                    if player.phase.isLoading || player.isFailed {
                        Text(player.phase.label)
                            .foregroundStyle(player.isFailed ? Mono.warning : Mono.mutedForeground)
                            .lineLimit(1)
                        Spacer()
                    }
                    Text(Format.duration(player.duration))
                }
                .font(MonoFont.caption)
                .monospacedDigit()
                .foregroundStyle(Mono.mutedForeground)
            }

            transport
                .frame(maxWidth: .infinity)

            sourceInfo
        }
        .frame(width: width)
    }

    /// Catalog ids only: direct sources (Bandcamp, Audiomack, hearthis) have
    /// no artist or album page.
    private static func catalogId(_ id: String?) -> String? {
        guard let id, !id.isEmpty, !id.contains(":") else { return nil }
        return id
    }

    /// The cover's share of the column width beside the queue. Smaller on
    /// tvOS, so the controls, actions and source fit under it on a TV.
    #if os(tvOS)
    private static let wideCoverScale: CGFloat = 0.5
    #else
    private static let wideCoverScale: CGFloat = 1
    #endif

    /// The artists, opening the artist's page; a menu when there are several.
    @ViewBuilder
    private func artistLink(_ track: Track) -> some View {
        let linkable = track.artists.filter { Self.catalogId($0.id) != nil }
        let label = Text(track.artistLine).font(MonoFont.body).lineLimit(1).monoLinkForeground(Color.white.opacity(0.72))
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

    /// The album title, opening the album's page.
    @ViewBuilder
    private func albumLink(_ track: Track, title: String) -> some View {
        let label = Text(title).font(MonoFont.secondary).lineLimit(1).monoLinkForeground(Color.white.opacity(0.5))
        if let onOpen, Self.catalogId(track.id) != nil, let releaseId = Self.catalogId(track.releaseId) {
            Button { onOpen(.album(releaseId)) } label: { label }
                .buttonStyle(MonoTextLinkButtonStyle())
                .accessibilityHint("Ouvre la page de l'album")
        } else {
            label
        }
    }

    private var transport: some View {
        VStack(spacing: 14 * Metrics.scale) {
            // Flexible gaps: on a narrow screen (an iPhone with Display Zoom,
            // 375 pt) the fixed ones made the row wider than the column, which
            // pushed the whole column (cover included) to the left.
            HStack(spacing: 0) {
                shuffleButton
                Spacer(minLength: 4 * Metrics.scale)
                transportButtons
                Spacer(minLength: 4 * Metrics.scale)
                repeatButton
            }
            .frame(maxWidth: 346 * Metrics.scale)
            HStack(spacing: 16 * Metrics.scale) {
                likeButton
                sleepMenu
                radioButton
                playlistButton
            }
        }
    }

    private var shuffleButton: some View {
        Button { player.toggleShuffle() } label: {
            Image(systemName: "shuffle").font(.system(size: 16 * Metrics.scale, weight: .semibold))
                .foregroundStyle(player.isShuffled ? Mono.foreground : Mono.mutedForeground.opacity(0.7))
        }
        .buttonStyle(MonoIconButtonStyle(diameter: 40 * Metrics.scale))
        .accessibilityLabel("Aléatoire")
        .accessibilityValue(player.isShuffled ? "Activé" : "Désactivé")
    }

    private var repeatButton: some View {
        Button { player.cycleRepeat() } label: {
            Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                .font(.system(size: 16 * Metrics.scale, weight: .semibold))
                .foregroundStyle(player.repeatMode == .off ? Mono.mutedForeground.opacity(0.7) : Mono.foreground)
        }
        .buttonStyle(MonoIconButtonStyle(diameter: 40 * Metrics.scale))
        .accessibilityLabel("Répéter")
        .accessibilityValue(player.repeatMode == .off ? "Désactivé" : player.repeatMode == .all ? "Toute la file" : "Ce titre")
    }

    private var lyricsButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.25)) { showsLyrics.toggle() }
        } label: {
            Image(systemName: showsLyrics ? "quote.bubble.fill" : "quote.bubble")
                .font(.system(size: 16 * Metrics.scale, weight: .semibold))
                .foregroundStyle(showsLyrics ? Mono.foreground : Mono.mutedForeground)
        }
        .buttonStyle(MonoIconButtonStyle(diameter: 40 * Metrics.scale))
        .accessibilityLabel(showsLyrics ? "Masquer les paroles" : "Paroles")
    }

    private var likeButton: some View {
        let liked = player.current.map(library.isLiked) ?? false
        return Button {
            if let track = player.current { library.toggleLike(track) }
        } label: {
            Image(systemName: liked ? "heart.fill" : "heart")
                .font(.system(size: 16 * Metrics.scale, weight: .semibold))
                .foregroundStyle(liked ? Mono.foreground : Mono.mutedForeground)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(MonoIconButtonStyle(diameter: 36 * Metrics.scale))
        .disabled(player.current == nil)
        .accessibilityLabel(liked ? "Retirer des titres aimés" : "Ajouter aux titres aimés")
    }

    private var playlistButton: some View {
        Button {
            if let track = player.current { library.addToPlaylist([track]) }
        } label: {
            Image(systemName: "text.badge.plus")
                .font(.system(size: 16 * Metrics.scale, weight: .semibold))
                .foregroundStyle(Mono.mutedForeground)
        }
        .buttonStyle(MonoIconButtonStyle(diameter: 36 * Metrics.scale))
        .disabled(player.current == nil)
        .accessibilityLabel("Ajouter à une playlist")
    }

    private var radioButton: some View {
        Button {
            if let track = player.current { player.startRadio(from: track) }
        } label: {
            Label(player.radioName != nil ? "Radio" : "Lancer la radio", systemImage: "dot.radiowaves.left.and.right")
                .font(MonoFont.caption)
                .foregroundStyle(player.radioName != nil ? Mono.foreground : Mono.mutedForeground)
        }
        .buttonStyle(.plain)
        .disabled(player.current == nil || player.isStartingRadio)
        .accessibilityLabel("Lancer la radio de ce titre")
    }

    private var sleepMenu: some View {
        Menu {
            ForEach(PlayerController.sleepChoices, id: \.self) { minutes in
                Button("\(minutes) min") { player.setSleepTimer(minutes: minutes) }
            }
            Button("Fin du titre") { player.sleepAfterCurrentTrack() }
            if player.sleepTimerActive {
                Divider()
                Button("Désactiver", role: .destructive) { player.setSleepTimer(minutes: nil) }
            }
        } label: {
            Label {
                if let deadline = player.sleepDeadline {
                    Text(deadline, style: .timer)
                } else {
                    Text(player.sleepAtTrackEnd ? "Fin du titre" : "Minuteur")
                }
            } icon: { Image(systemName: player.sleepTimerActive ? "moon.fill" : "moon") }
            .font(MonoFont.caption)
            .monospacedDigit()
            .monoLinkForeground(player.sleepTimerActive ? Mono.foreground : Mono.mutedForeground)
        }
        #if os(tvOS)
        // The default tvOS menu draws a white plate even unfocused.
        .buttonStyle(MonoTextLinkButtonStyle())
        #endif
        .accessibilityLabel("Minuteur de sommeil")
    }

    private var transportButtons: some View {
        HStack(spacing: 28 * Metrics.scale) {
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 22 * Metrics.scale)) }
                .buttonStyle(MonoIconButtonStyle(diameter: 52 * Metrics.scale))
                .accessibilityLabel("Titre précédent")
            Button { player.togglePlayPause() } label: {
                ZStack {
                    if player.phase.isLoading {
                        ProgressView().tint(Mono.primaryForeground)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 26 * Metrics.scale, weight: .semibold))
                    }
                }
            }
            .buttonStyle(MonoPlayDiscButtonStyle(diameter: 66 * Metrics.scale))
            .disabled(!player.canSeek)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Lecture")
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.system(size: 22 * Metrics.scale)) }
                .buttonStyle(MonoIconButtonStyle(diameter: 52 * Metrics.scale))
                .disabled(!player.hasNext)
                .accessibilityLabel("Titre suivant")
        }
    }

    @ViewBuilder
    private var sourceInfo: some View {
        if player.isOffline {
            HStack(spacing: 10 * Metrics.scale) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(Mono.foreground)
                Text("Téléchargé, lu depuis l'appareil").foregroundStyle(Mono.foreground)
                Spacer(minLength: 0)
            }
            .font(MonoFont.caption)
        } else if let source = player.sourceName {
            let s = player.streamStatus
            HStack(spacing: 10 * Metrics.scale) {
                Image(systemName: player.isTorrent ? "antenna.radiowaves.left.and.right" : "globe")
                    .foregroundStyle(Mono.foreground)
                VStack(alignment: .leading, spacing: 2) {
                    Text(source)
                        .foregroundStyle(Mono.foreground)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(player.isTorrent
                         ? "\(s.seeds) seeds · \(s.peers) pairs · \(Format.speed(s.downloadSpeed)) · \(Int(s.totalProgress * 100)) %"
                         : "Source directe, sans pairs")
                        .foregroundStyle(Mono.mutedForeground)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            .font(MonoFont.caption)
            .padding(.horizontal, 14 * Metrics.scale)
            .padding(.vertical, 10 * Metrics.scale)
            .glassPanel(cornerRadius: Mono.radiusLarge)
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private func queuePane(scrolls: Bool) -> some View {
        if player.queue.count > 1 {
            VStack(alignment: .leading, spacing: 12 * Metrics.scale) {
                if let next = player.upNext {
                    // #fullscreen-next-track
                    HStack(spacing: 6) {
                        Text("À suivre").foregroundStyle(Mono.mutedForeground)
                        Text("\(next.title) — \(next.artistLine)").foregroundStyle(Mono.foreground).lineLimit(1)
                    }
                    .font(MonoFont.secondary)
                }
                SectionHeader(player.radioName.map { "Radio · \($0)" } ?? "File d'attente")
                if scrolls {
                    ScrollViewReader { proxy in
                        ScrollView {
                            queueRows.padding(.vertical, 6 * Metrics.scale)
                        }
                        #if os(tvOS)
                        .scrollClipDisabled()
                        #endif
                        .onAppear { if let i = player.index { proxy.scrollTo(i, anchor: .center) } }
                    }
                } else {
                    queueRows
                }
            }
            .padding(16 * Metrics.scale)
            .glassPanel(cornerRadius: 20 * Metrics.scale)
        }
    }

    private var queueRows: some View {
        LazyVStack(spacing: 2 * Metrics.scale) {
            ForEach(Array(player.queue.enumerated()), id: \.offset) { i, t in
                Button { player.playAt(i) } label: { TrackRow(track: t, leading: .number(i + 1)) }
                    .buttonStyle(MonoRowButtonStyle())
                    .id(i)
            }
        }
    }
}


// MARK: - Tab bar accessory (iOS 26)

#if os(iOS)
/// The player in the tab bar's accessory, as in Apple Music: the system draws
/// the glass, above the tab bar, or beside it (`inline`) once the tab bar
/// has shrunk on scroll, where only the title and play / pause fit.
@available(iOS 26.0, *)
struct NowPlayingAccessory: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    var onExpand: () -> Void

    private var inline: Bool { placement == .inline }

    var body: some View {
        if let track = player.current {
            HStack(spacing: 10) {
                Button(action: onExpand) {
                    HStack(spacing: 10) {
                        ArtworkView(url: track.artworkURL, cornerRadius: inline ? 5 : 6)
                            .frame(width: inline ? 26 : 32, height: inline ? 26 : 32)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Mono.foreground)
                            if !inline {
                                Text(player.canSeek ? track.artistLine : player.phase.label)
                                    .font(.caption)
                                    .foregroundStyle(player.isFailed ? Mono.warning : Mono.mutedForeground)
                                    .contentTransition(.opacity)
                            }
                        }
                        .lineLimit(1)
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
                }
            }
            .foregroundStyle(Mono.foreground)
            .padding(.leading, inline ? 6 : 10)
            .padding(.trailing, 8)
        }
    }
}
#endif
