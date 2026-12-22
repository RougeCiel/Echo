import EchoKit
import SwiftUI

/// The album page (#page-album): the blurred cover behind the header, a large
/// cover, type, huge title, artists · year · titles · length, Play / Shuffle,
/// then the numbered track list and the label.
struct ReleaseView: View {
    @Environment(PlayerController.self) private var player
    @State private var library = LibraryStore.shared
    let releaseId: String
    var preview: Release?
    @State private var release: Release?
    @State private var error: String?
    @State private var sources: [ReleaseMatching.Ranked]?
    /// Without a torrent: how many tracks the direct sources stream, and
    /// which of them (nil: not looked yet).
    @State private var direct: (count: Int, sources: [String])?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }
    #else
    private let compact = false
    #endif
    #if os(macOS)
    /// The page's width: a small window gets a smaller cover, so that the
    /// buttons beside it still fit.
    @State private var pageWidth: CGFloat = 0
    #endif

    #if os(iOS)
    /// The album on screen: the full player does not open it over itself.
    @MainActor static private(set) var visibleId: String?
    #endif

    private var shown: Release? { release ?? preview }
    private var tracks: [Track] { release?.tracks ?? [] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if let r = shown {
                    header(r)
                        .padding(.horizontal, Metrics.pagePadding)
                    if release == nil, error == nil {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 20)
                    }
                    if !tracks.isEmpty {
                        TrackList(tracks: tracks)
                            .padding(.horizontal, Metrics.pagePadding - 12 * Metrics.scale)
                        footer(r)
                            .padding(.horizontal, Metrics.pagePadding)
                    }
                }
                if let error {
                    MonoMessage(symbol: "wifi.exclamationmark", title: "Album indisponible", message: error,
                                retry: { Task { await load() } })
                }
            }
            .padding(.top, 16 * Metrics.scale)
            .padding(.bottom, 32 * Metrics.scale)
            .scrollingBackdrop(url: shown?.artworkURL)
        }
        .detailPageBackground(url: shown?.artworkURL)
        #if os(macOS)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        #endif
        // Beside its text, the cover is all the header's height.
        .modifier(ScrollRevealedTitle(title: shown?.title ?? "", after: compact ? 380 : coverSide))
        #if !os(tvOS)
        .toolbar {
            if let shown, let url = DeepLink.album(releaseId).webURL {
                let line = "\(shown.title) — \(shown.artistLine)"
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: url, subject: Text(shown.title), message: Text(line),
                              preview: .titled(line, artwork: shown.artworkURL)) {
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
        #if os(iOS)
        .onAppear { Self.visibleId = releaseId }
        .onDisappear { if Self.visibleId == releaseId { Self.visibleId = nil } }
        #elseif os(macOS)
        .onAppear { MacNavigation.shared.shownAlbum = (MacNavigation.shared.section, releaseId) }
        .onDisappear {
            let nav = MacNavigation.shared
            if nav.section != .nowPlaying, nav.shownAlbum?.id == releaseId { nav.shownAlbum = nil }
        }
        #endif
    }

    // MARK: Header (.detail-header)

    @ViewBuilder
    private func header(_ r: Release) -> some View {
        if compact {
            VStack(alignment: .leading, spacing: 20) {
                ArtworkView(url: r.artworkURL)
                    .frame(maxWidth: Metrics.headerArtwork)
                    .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
                    .frame(maxWidth: .infinity)
                info(r)
            }
        } else {
            HStack(alignment: .bottom, spacing: 32 * Metrics.scale) {
                ArtworkView(url: r.artworkURL)
                    .frame(width: coverSide, height: coverSide)
                    .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
                // No spacer after it: its gap took room from the title and
                // the buttons.
                info(r).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// The cover beside the title.
    private var coverSide: CGFloat {
        #if os(macOS)
        // At the smallest window size the full cover pushed the page wider
        // than its pane, and the sidebar off the window.
        pageWidth > 0 && pageWidth < 660 ? 160 : Metrics.headerArtwork
        #else
        Metrics.headerArtwork
        #endif
    }

    private func info(_ r: Release) -> some View {
        VStack(alignment: .leading, spacing: 10 * Metrics.scale) {
            Text(r.kind.label.uppercased())
                .font(MonoFont.eyebrow)
                .tracking(1)
                .foregroundStyle(Mono.foreground.opacity(0.85))
            Text(r.title)
                .font(Format.heroFont(for: r.title))
                .tracking(-0.5)
                .foregroundStyle(Mono.foreground)
                .lineLimit(3)
                .minimumScaleFactor(0.5)
            meta(r)
            sourceBadge
            actions
                .padding(.top, 8 * Metrics.scale)
        }
    }

    /// Artists (links), then year · n titres · length.
    private func meta(_ r: Release) -> some View {
        VStack(alignment: .leading, spacing: 4 * Metrics.scale) {
            ArtistLinks(artists: r.artists)
                .font(MonoFont.body)
            let rest = [r.year.map(String.init),
                        (release?.tracks.count ?? r.trackCount).map(Format.titles),
                        release.flatMap(Self.length)]
                .compactMap { $0 }
            if !rest.isEmpty {
                Text(rest.joined(separator: " · "))
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
            }
        }
    }

    /// The release's length: in minutes, or a single's own (3:30, which
    /// minutes rounded to « 4 min »).
    private static func length(_ release: Release) -> String? {
        let total = release.tracks.reduce(0) { $0 + $1.duration }
        guard release.tracks.count == 1 else { return Format.totalLength(total) }
        return total > 0 ? Format.duration(total) : nil
    }

    private var actions: some View {
        FittedActionRow(titled: !compact, spacing: 10 * Metrics.scale) {
            Button {
                if !tracks.isEmpty { player.play(tracks) }
            } label: { Label("Lire", systemImage: "play.fill").lineLimit(1).fixedSize() }
                .buttonStyle(MonoPrimaryButtonStyle())
                #if os(tvOS)
                // Focusable while the tracks load (the press waits for them),
                // so that the page opens on it.
                .initialFocus()
                #else
                .disabled(tracks.isEmpty)
                #endif
        } others: { iconOnly in
            Button {
                player.playShuffled(tracks)
            } label: {
                Label("Aléatoire", systemImage: "shuffle")
                    .labelStyle(CompactLabelStyle(iconOnly: iconOnly))
            }
                .monoSecondaryButtonStyle()
                .monoIconLabel("Aléatoire")
                .disabled(tracks.count < 2)
            if let r = shown {
                let saved = library.library.isSaved(release: r.id)
                Button { library.update { $0.toggleSave(r) } } label: {
                    Label(saved ? "Dans la bibliothèque" : "Ajouter", systemImage: saved ? "heart.fill" : "heart")
                        .labelStyle(CompactLabelStyle(iconOnly: true))
                }
                .monoSecondaryButtonStyle()
                .monoIconLabel(saved ? "Retirer de la bibliothèque" : "Ajouter à la bibliothèque")
            }
            // From the start, out of reach until the album is loaded: coming
            // later, they took the titles off the buttons already there.
            // Apple TV waits for the album.
            #if os(tvOS)
            let album = release
            #else
            let album = shown
            #endif
            if let album {
                DownloadButton(release: album, iconOnly: iconOnly)
                    .disabled(release == nil)
                Menu {
                    QueueMenuItems(tracks: tracks)
                    Button { library.addToPlaylist(tracks, name: album.title) } label: {
                        Label("Ajouter à une playlist", systemImage: "text.badge.plus")
                    }
                } label: { MonoMoreLabel() }
                .monoMoreMenuStyle()
                .monoIconLabel("Plus")
                .disabled(release == nil)
            }
        }
    }

    @ViewBuilder
    private var sourceBadge: some View {
        Group {
            if let sources {
                if let best = sources.first {
                    let p = best.candidate.parsed
                    Label("\(sources.count) source\(sources.count > 1 ? "s" : "")\(p.format == .unknown ? "" : " · " + p.format.rawValue.uppercased())\(p.bitDepth.map { " \($0) bits" } ?? "")",
                          systemImage: "antenna.radiowaves.left.and.right")
                        .foregroundStyle(Mono.mutedForeground)
                } else if let direct, direct.count > 0, let release {
                    let all = direct.count >= release.tracks.count
                    let names = direct.sources.count == 1 ? direct.sources[0] : direct.sources.map { $0.components(separatedBy: " · ")[0] }.joined(separator: " et ") + " · MP3 128 kbit/s"
                    Label(names + (all ? "" : " · \(direct.count) titre\(direct.count > 1 ? "s" : "") sur \(release.tracks.count)"),
                          systemImage: "dot.radiowaves.left.and.right")
                        .foregroundStyle(Mono.mutedForeground)
                } else if direct == nil {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Recherche sur Bandcamp et Audiomack…")
                    }
                    .foregroundStyle(Mono.mutedForeground)
                } else if SourceSettings.shared.youtubeFallback {
                    // No torrent nor direct source: YouTube stands in, playback and downloads.
                    Label("YouTube · AAC 128 kbit/s", systemImage: "play.rectangle.fill")
                        .foregroundStyle(Mono.mutedForeground)
                } else {
                    Label("Aucune source", systemImage: "antenna.radiowaves.left.and.right.slash")
                        .foregroundStyle(Mono.warning)
                }
            } else if error == nil {
                // From the start, its line reserved: the header slid down
                // when the album arrived.
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Recherche de sources…")
                }
                .foregroundStyle(Mono.mutedForeground)
            }
        }
        .font(MonoFont.caption)
    }

    // MARK: Footer

    private func footer(_ r: Release) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let date = r.releaseDate {
                Text(date.formatted(date: .long, time: .omitted))
            }
            if let label = r.label, !label.isEmpty {
                Text(verbatim: "© \(label)")
            }
        }
        .font(MonoFont.caption)
        .foregroundStyle(Mono.mutedForeground)
    }

    private func load() async {
        error = nil
        do {
            let r = try await Catalog.shared.release(id: releaseId)
            release = r
            let found = await SourceResolver.shared.candidates(for: r)
            sources = found
            if found.isEmpty { direct = await DirectSources.streamable(in: r) }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Artist names linking to their pages (.meta a), comma-separated.
struct ArtistLinks: View {
    let artists: [ArtistRef]
    #if os(tvOS)
    @FocusState private var focused: Int?
    #endif

    var body: some View {
        #if os(tvOS)
        // The comma rides with the name before it (a comma of its own, padded
        // clear of the plates, read « Showtek  ,  Suraya »), and the names
        // stand a word apart: the focused one's plate goes over its
        // neighbour's edge, drawn above it.
        HStack(spacing: 10) {
            ForEach(Array(artists.enumerated()), id: \.offset) { i, artist in
                name(artist, comma: i < artists.count - 1)
                    .focused($focused, equals: i)
                    .zIndex(focused == i ? 1 : 0)
            }
        }
        .lineLimit(1)
        #else
        HStack(spacing: 0) {
            ForEach(Array(artists.enumerated()), id: \.offset) { i, artist in
                if i > 0 {
                    Text(verbatim: ", ").foregroundStyle(Mono.mutedForeground)
                }
                if artist.id.isEmpty {
                    Text(artist.name).foregroundStyle(Mono.foreground)
                } else {
                    NavigationLink(value: ArtistLink(id: artist.id)) {
                        Text(artist.name)
                            .fontWeight(.semibold)
                            .monoLinkForeground(Mono.foreground)
                    }
                    .buttonStyle(MonoTextLinkButtonStyle())
                }
            }
        }
        .lineLimit(1)
        #endif
    }

    #if os(tvOS)
    @ViewBuilder
    private func name(_ artist: ArtistRef, comma: Bool) -> some View {
        let separator = Text(verbatim: comma ? "," : "")
        if artist.id.isEmpty {
            (Text(artist.name) + separator).foregroundStyle(Mono.foreground)
        } else {
            NavigationLink(value: ArtistLink(id: artist.id)) {
                (Text(artist.name) + separator)
                    .fontWeight(.semibold)
                    .monoLinkForeground(Mono.foreground)
            }
            .buttonStyle(MonoTextLinkButtonStyle())
        }
    }
    #endif
}

/// A detail page's buttons, on one row: « Lire », then the others, with their
/// titles where they fit (`titled`), else as icons. When even the icons are
/// too wide (large text), « Lire » goes above them: the row widened the
/// page past the screen's edges. Apple TV always has room for the titles.
struct FittedActionRow<Play: View, Others: View>: View {
    var titled = true
    var spacing: CGFloat = 10
    @ViewBuilder let play: Play
    /// The other buttons; true: icons only.
    @ViewBuilder let others: (Bool) -> Others

    var body: some View {
        #if os(tvOS)
        HStack(spacing: spacing) {
            play
            others(false)
        }
        #else
        ViewThatFits(in: .horizontal) {
            if titled { row(iconOnly: false, spacing: spacing) }
            row(iconOnly: true, spacing: spacing)
            // A download's percentage takes a little more room: closer
            // together rather than on two lines.
            row(iconOnly: true, spacing: spacing * 0.6)
            VStack(alignment: .leading, spacing: spacing) {
                play
                HStack(spacing: spacing) { others(true) }
                    .monoActionRow()
            }
        }
        #endif
    }

    #if !os(tvOS)
    /// At its full width, or it would be offered less and cut its titles
    /// instead of leaving the place to the next one.
    private func row(iconOnly: Bool, spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            play
            others(iconOnly)
        }
        .monoActionRow()
        .fixedSize(horizontal: true, vertical: false)
    }
    #endif
}

extension View {
    /// The cover's wash behind the top of a page's content (inside the
    /// ScrollView): it scrolls away with the header. Fixed, it stayed under
    /// the tracks, unreadable over a light cover. Apple TV keeps it fixed
    /// (`detailPageBackground`).
    @ViewBuilder
    func scrollingBackdrop(url: URL?) -> some View {
        #if os(tvOS)
        self
        #else
        background(alignment: .top) {
            // Reaches up under the navigation bar, and further when the
            // page is pulled down.
            PageBackdrop(url: url, height: 920 * Metrics.scale, inContent: true)
                .frame(height: 920 * Metrics.scale)
                .offset(y: -400 * Metrics.scale)
                .allowsHitTesting(false)
        }
        #endif
    }

    /// The background of a page whose content has a `scrollingBackdrop`, and
    /// no scroll bar.
    @ViewBuilder
    func detailPageBackground(url: URL?) -> some View {
        #if os(tvOS)
        scrollIndicators(.hidden).background { PageBackdrop(url: url) }
        #elseif os(macOS)
        // `.hidden` still keeps the bar's gutter with a mouse, where the
        // backdrop, in the content, stopped short of the window's edge.
        scrollIndicators(.never, axes: .vertical).background(Mono.background.ignoresSafeArea())
        #else
        scrollIndicators(.hidden).background(Mono.background.ignoresSafeArea())
        #endif
    }
}

/// Icon only on a phone's narrow header, icon and title elsewhere.
struct CompactLabelStyle: LabelStyle {
    let iconOnly: Bool
    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            Label(configuration).labelStyle(.iconOnly)
                #if !os(tvOS)
                // Symbols are not all as wide: buttons of one width.
                .frame(minWidth: 22)
                #endif
        } else {
            // By hand: in a List, a Label is drawn as a row's, its icon far
            // from the title, which a button of its own width then loses.
            HStack(spacing: 6 * Metrics.scale) {
                configuration.icon
                configuration.title
            }
            .lineLimit(1)
        }
    }
}
