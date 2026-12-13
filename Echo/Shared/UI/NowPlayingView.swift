import EchoKit
import SwiftUI

extension PlayerController {
    var canSeek: Bool { phase == .playing || phase == .paused }
}

private extension PlayerController {
    var isFailed: Bool { if case .failed = phase { return true } else { return false } }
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
    @State private var scrubbing: TimeInterval?
    @AppStorage("player.panel") private var panel: Panel = .cover
    /// « Enregistrer la file comme playlist ».
    @State private var naming: PlaylistNaming?

    var body: some View {
        ZStack {
            if let track = player.current {
                GeometryReader { geo in
                    if geo.size.width > 760 {
                        wide(track, size: geo.size)
                    } else {
                        narrow(track)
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
        .preferredColorScheme(.dark)
        .playlistNaming($naming)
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

    // MARK: Layouts

    /// iPhone: one column that fits the screen, the cover shrinking to leave
    /// room for the controls.
    private func narrow(_ track: Track) -> some View {
        VStack(spacing: 0) {
            topBar
            Group {
                switch panel {
                case .cover:
                    cover(track)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.vertical, 8)
                case .lyrics:
                    VStack(spacing: 14) {
                        compactHeader(track)
                        LyricsPanel(track: track)
                            .padding(.horizontal, 20)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .glassPanel(cornerRadius: 18)
                    }
                case .queue:
                    VStack(spacing: 14) {
                        compactHeader(track)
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
            transport.padding(.top, 8)
            #if os(iOS)
            VolumeRow().padding(.top, 12)
            #endif
            bottomBar.padding(.top, 10)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 6)
    }

    /// iPad, Mac, Apple TV: the cover and its controls, the lyrics or the
    /// queue beside.
    private func wide(_ track: Track, size: CGSize) -> some View {
        let column = min(size.height * 0.5, 440 * Metrics.scale)
        return HStack(alignment: .center, spacing: 64 * Metrics.scale) {
            VStack(alignment: .leading, spacing: 18 * Metrics.scale) {
                cover(track)
                    .frame(width: column * Self.wideCoverScale, height: column * Self.wideCoverScale)
                titleRow(track)
                progress
                transport
                #if os(iOS)
                VolumeRow()
                #endif
                bottomBar
            }
            .frame(width: column)
            Group {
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
            .frame(maxWidth: 620 * Metrics.scale, maxHeight: size.height * 0.8)
        }
        .padding(.horizontal, 56 * Metrics.scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) { topBar.padding(.horizontal, 16) }
    }

    /// The cover's share of the column width beside the queue. Smaller on
    /// tvOS, so the controls fit under it on a TV.
    #if os(tvOS)
    private static let wideCoverScale: CGFloat = 0.5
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
                        .foregroundStyle(Mono.foreground)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .glassSurface(Capsule())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .accessibilityLabel("Minuteur de sommeil")
                }
            }
            .frame(height: 48)
        }
    }

    private func cover(_ track: Track) -> some View {
        ArtworkView(url: track.artworkURL, cornerRadius: 18 * Metrics.scale)
            .aspectRatio(1, contentMode: .fit)
            .shadow(color: .black.opacity(0.4), radius: 40, y: 24)
            .scaleEffect(player.isPlaying || player.phase.isLoading ? 1 : 0.9)
            .animation(.spring(response: 0.45, dampingFraction: 0.8), value: player.isPlaying)
            .accessibilityHidden(true)
    }

    /// Lyrics and queue: the cover shrinks to a thumbnail above them; touch
    /// it to bring the cover back.
    private func compactHeader(_ track: Track) -> some View {
        HStack(spacing: 12) {
            Button { show(.cover) } label: {
                ArtworkView(url: track.artworkURL, cornerRadius: 8)
                    .frame(width: 56, height: 56)
                    .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Afficher la pochette")
            titles(track, compact: true)
            Spacer(minLength: 8)
            likeButton
            moreMenu(track)
        }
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
                    .lineLimit(1)
                if track.explicit { ExplicitBadge() }
            }
            artistLink(track, compact: compact)
        }
    }

    /// Catalog ids only: direct sources (Bandcamp, Audiomack, hearthis) have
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
                .foregroundStyle(liked ? Mono.foreground : Color.white.opacity(0.75))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 36 * Metrics.scale, height: 36 * Metrics.scale)
                .glassSurface(Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        #if os(iOS)
        .sensoryFeedback(.impact(weight: .light), trigger: liked)
        #endif
        .disabled(player.current == nil)
        .accessibilityLabel(liked ? "Retirer des titres aimés" : "Ajouter aux titres aimés")
    }

    /// Everything else about the track: playlist, radio, sleep timer, its
    /// pages, sharing, where it plays from.
    private func moreMenu(_ track: Track) -> some View {
        Menu {
            Button { library.addToPlaylist([track]) } label: {
                Label("Ajouter à une playlist", systemImage: "text.badge.plus")
            }
            Button {
                naming = .new(tracks: player.queue, name: PlaylistNaming.queueName(radioName: player.radioName))
            } label: {
                Label("Enregistrer la file comme playlist", systemImage: "music.note.list")
            }
            .disabled(player.queue.isEmpty)
            if DJSet.path(of: track) == nil, AudiomackSong.id(of: track) == nil {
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
            if let source = sourceDetail {
                Section("Source") { Text(source) }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17 * Metrics.scale, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.75))
                .frame(width: 36 * Metrics.scale, height: 36 * Metrics.scale)
                .glassSurface(Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("Plus")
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

    private var progress: some View {
        VStack(spacing: 6) {
            ScrubBar(elapsed: player.elapsed, duration: player.duration, enabled: player.canSeek,
                     scrubbing: $scrubbing) { player.seek(to: $0) }
            ZStack {
                HStack {
                    Text(Format.position(scrubbing ?? player.elapsed))
                    Spacer()
                    Text(Format.duration(player.duration))
                }
                statusBadge
                    .frame(maxWidth: 200 * Metrics.scale)
            }
            .font(MonoFont.caption)
            .monospacedDigit()
            .foregroundStyle(Mono.mutedForeground)
        }
    }

    /// Between the times, as Music shows "Lossless": loading, else where the
    /// track plays from.
    @ViewBuilder
    private var statusBadge: some View {
        Group {
            if player.phase.isLoading || player.isFailed {
                Text(player.phase.label)
                    .foregroundStyle(player.isFailed ? Mono.warning : Mono.mutedForeground)
            } else if player.isOffline {
                Label("Sur l'appareil", systemImage: "arrow.down.circle.fill")
            } else if player.isTorrent {
                let s = player.streamStatus
                Label("\(s.peers) pairs · \(Format.speed(s.downloadSpeed))", systemImage: "antenna.radiowaves.left.and.right")
            } else if let source = player.sourceName {
                Label(source, systemImage: "globe")
            }
        }
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
        .truncationMode(.middle)
        .accessibilityLabel(sourceDetail ?? player.phase.label)
    }

    /// The source, in full: the torrent's name and health, or the site.
    private var sourceDetail: String? {
        if player.isOffline { return "Téléchargé, lu depuis l'appareil" }
        guard let source = player.sourceName else { return nil }
        guard player.isTorrent else { return "\(source) · source directe, sans pairs" }
        let s = player.streamStatus
        return "\(source) · \(s.seeds) seeds · \(s.peers) pairs · \(Format.speed(s.downloadSpeed)) · \(Int(s.totalProgress * 100)) %"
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
                            .contentTransition(.symbolEffect(.replace))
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

    // MARK: Bottom bar

    /// Lyrics · AirPlay · queue.
    private var bottomBar: some View {
        HStack {
            PlayerToolButton(symbol: panel == .lyrics ? "quote.bubble.fill" : "quote.bubble",
                             label: panel == .lyrics ? "Masquer les paroles" : "Paroles",
                             active: panel == .lyrics) { show(panel == .lyrics ? .cover : .lyrics) }
            Spacer()
            #if os(iOS)
            AirPlayButton(diameter: 40)
                .frame(width: 40, height: 40)
            Spacer()
            #endif
            PlayerToolButton(symbol: "list.bullet", label: "File d'attente", active: panel == .queue) {
                show(panel == .queue ? .cover : .queue)
            }
        }
        .padding(.horizontal, 16)
    }

    private func show(_ new: Panel) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) { panel = new }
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
