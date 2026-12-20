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
                    MonoMessage(symbol: "exclamationmark.triangle", title: "Album indisponible", message: error)
                }
            }
            .padding(.top, 16 * Metrics.scale)
            .padding(.bottom, 32 * Metrics.scale)
        }
        .scrollIndicators(.hidden)
        .background { PageBackdrop(url: shown?.artworkURL) }
        .modifier(ScrollRevealedTitle(title: shown?.title ?? "", after: 380))
        #if !os(tvOS)
        .toolbar {
            if let shown, let url = DeepLink.album(releaseId).webURL {
                let line = "\(shown.title) — \(shown.artistLine)"
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: url, subject: Text(shown.title), message: Text(line),
                              preview: .titled(line, artwork: shown.artworkURL)) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Partager")
                }
            }
        }
        #endif
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await load() }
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
                    .frame(width: Metrics.headerArtwork, height: Metrics.headerArtwork)
                    .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
                info(r)
                Spacer(minLength: 0)
            }
        }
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

    /// Artists (links), then year • n titres • length.
    private func meta(_ r: Release) -> some View {
        VStack(alignment: .leading, spacing: 4 * Metrics.scale) {
            ArtistLinks(artists: r.artists)
                .font(MonoFont.body)
            let rest = [r.year.map(String.init),
                        (release?.tracks.count ?? r.trackCount).map(Format.titles),
                        release.flatMap(Self.length)]
                .compactMap { $0 }
            if !rest.isEmpty {
                Text(rest.joined(separator: " • "))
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
        HStack(spacing: 10 * Metrics.scale) {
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
            Button {
                player.playShuffled(tracks)
            } label: {
                Label("Aléatoire", systemImage: "shuffle")
                    .labelStyle(CompactLabelStyle(iconOnly: compact))
            }
                .monoSecondaryButtonStyle()
                .accessibilityLabel("Aléatoire")
                .disabled(tracks.count < 2)
            if let r = shown {
                let saved = library.library.isSaved(release: r.id)
                Button { library.update { $0.toggleSave(r) } } label: {
                    Label(saved ? "Dans la bibliothèque" : "Ajouter", systemImage: saved ? "heart.fill" : "heart")
                        .labelStyle(.iconOnly)
                }
                .monoSecondaryButtonStyle()
                .accessibilityLabel(saved ? "Retirer de la bibliothèque" : "Ajouter à la bibliothèque")
            }
            if let release {
                DownloadButton(release: release, iconOnly: compact)
                Menu {
                    QueueMenuItems(tracks: release.tracks)
                    Button { library.addToPlaylist(release.tracks, name: release.title) } label: {
                        Label("Ajouter à une playlist", systemImage: "text.badge.plus")
                    }
                } label: { Image(systemName: "ellipsis").frame(minWidth: 20 * Metrics.scale, minHeight: 22 * Metrics.scale) }
                .monoSecondaryButtonStyle()
                .accessibilityLabel("Plus")
            }
        }
    }

    @ViewBuilder
    private var sourceBadge: some View {
        Group {
            if let sources {
                if let best = sources.first {
                    let p = best.candidate.parsed
                    Label("\(sources.count) source\(sources.count > 1 ? "s" : "") · \(p.format.rawValue.uppercased())\(p.bitDepth.map { " \($0) bits" } ?? "") · \(best.candidate.seeders) seeders",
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
            } else if release != nil {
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

/// Icon only on a phone's narrow header, icon and title elsewhere.
struct CompactLabelStyle: LabelStyle {
    let iconOnly: Bool
    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            Label(configuration).labelStyle(.iconOnly)
        } else {
            #if os(tvOS)
            // Spaced as a button's label, in a List too (whose rows draw the
            // icon against the title).
            HStack(spacing: 12) {
                configuration.icon
                configuration.title
            }
            .lineLimit(1)
            #else
            Label(configuration).lineLimit(1)
            #endif
        }
    }
}
