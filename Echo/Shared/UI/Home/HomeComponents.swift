import EchoKit
import SwiftUI

/// Sizes of the home page's pieces, per platform.
enum HomeMetrics {
    #if os(tvOS)
    static let poster: CGFloat = Metrics.cardWidth
    static let largePoster: CGFloat = 380
    static let genreTile: CGFloat = 420
    static let posterRadius: CGFloat = 16
    static let heroRadius: CGFloat = 28
    static let heroWideHeight: CGFloat = 440
    static let quickPickArtwork: CGFloat = 96
    static let quickPickColumns = 4
    /// Two columns of a chart on show, the third peeking in.
    static let rankedColumnMax: CGFloat = 760
    static let browseTileMinimum: CGFloat = 360
    /// Full-width panels (Récap, Reprendre) barely grow when focused: their ring says it.
    static let panelFocusScale: CGFloat = 1.02
    #elseif os(macOS)
    static let poster: CGFloat = Metrics.cardWidth
    static let largePoster: CGFloat = 230
    static let genreTile: CGFloat = 250
    static let posterRadius: CGFloat = 10
    static let heroRadius: CGFloat = 18
    static let heroWideHeight: CGFloat = 290
    static let quickPickArtwork: CGFloat = 56
    static let quickPickColumns = 4
    static let rankedColumnMax: CGFloat = 440
    static let browseTileMinimum: CGFloat = 200
    static let panelFocusScale: CGFloat = 1.08
    #else
    static let poster: CGFloat = Metrics.cardWidth
    static let largePoster: CGFloat = 210
    static let genreTile: CGFloat = 220
    static let posterRadius: CGFloat = 10
    static let heroRadius: CGFloat = 20
    static let heroWideHeight: CGFloat = 300
    static let quickPickArtwork: CGFloat = 56
    static let quickPickColumns = 2
    static let rankedColumnMax: CGFloat = 440
    /// Larger on an iPad: eight small tiles to a row left the page empty.
    @MainActor static var browseTileMinimum: CGFloat { UIDevice.current.userInterfaceIdiom == .pad ? 240 : 150 }
    static let panelFocusScale: CGFloat = 1.08
    #endif
}

// MARK: - Bare cards

/// Bare cards (a cover and its text, no plate), as in Apple Music's shelves.
/// Pressed: shrinks a little. Mac pointer: grows a little. tvOS: grows and
/// casts a shadow; the label rings its cover (`monoFocused`).
struct MonoTileButtonStyle: ButtonStyle {
    var focusScale: CGFloat = 1.08

    func makeBody(configuration: Configuration) -> some View {
        TileBody(configuration: configuration, focusScale: focusScale)
    }

    private struct TileBody: View {
        let configuration: ButtonStyleConfiguration
        let focusScale: CGFloat
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        var body: some View {
            configuration.label
                .environment(\.monoFocused, isFocused)
                .contentShape(Rectangle())
                .scaleEffect(configuration.isPressed ? 0.96 : (isFocused ? focusScale : (hovering ? 1.02 : 1)))
                .shadow(color: .black.opacity(isFocused ? 0.55 : 0), radius: 26, y: 16)
                .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isFocused || hovering)
                #if !os(tvOS)
                .onHover { hovering = $0 }
                #endif
        }
    }
}

/// A white ring around a cover while its card has the focus (tvOS), read
/// from the card's label (`monoFocused`).
struct FocusRing: ViewModifier {
    var cornerRadius: CGFloat = HomeMetrics.posterRadius
    @Environment(\.monoFocused) private var focused

    func body(content: Content) -> some View {
        content.overlay {
            if focused {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).stroke(Mono.foreground, lineWidth: 4)
            }
        }
    }
}

/// A cover (square or round) with a title and a muted line under it.
struct PosterCard: View {
    @Environment(\.monoFocused) private var focused
    #if !os(tvOS)
    @Environment(\.posterReservesLines) private var reservesLines
    #endif
    let artworkURL: URL?
    let title: String
    var subtitle: String?
    /// Instead of a subtitle too long for the card: whole words rather than
    /// « Samuel Moriero · 20… ».
    var shortSubtitle: String?
    var width: CGFloat = HomeMetrics.poster
    var circle = false

    var body: some View {
        VStack(alignment: circle ? .center : .leading, spacing: 3 * Metrics.scale) {
            ArtworkView(url: artworkURL, cornerRadius: HomeMetrics.posterRadius, circle: circle,
                        placeholderSymbol: circle ? "person.fill" : "music.note")
                // Its own size: in a row too low for the text, the cover gave
                // up the height that lacked and came out smaller.
                .frame(width: width, height: width)
                .overlay {
                    if focused {
                        (circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: HomeMetrics.posterRadius, style: .continuous)))
                            .stroke(Mono.foreground, lineWidth: 4)
                    }
                }
                .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
                .padding(.bottom, 7 * Metrics.scale)
            #if os(tvOS)
            texts
            #else
            ZStack(alignment: circle ? .top : .topLeading) {
                if reservesLines { reservedLines }
                texts
            }
            #endif
        }
        .multilineTextAlignment(circle ? .center : .leading)
        .frame(width: width, alignment: circle ? .center : .leading)
        .accessibilityElement(children: .combine)
    }

    private var texts: some View {
        VStack(alignment: circle ? .center : .leading, spacing: 3 * Metrics.scale) {
            Text(title)
                .font(MonoFont.body.weight(.semibold))
                .foregroundStyle(Mono.foreground)
                #if os(tvOS)
                .lineLimit(1)
                #else
                // Two lines, as in Apple Music (« … (Drumless Edition) »);
                // shelves and grids align their cards at the top.
                .lineLimit(2)
                #endif
            if let subtitle, !subtitle.isEmpty {
                ViewThatFits(in: .horizontal) {
                    Text(subtitle)
                    if let shortSubtitle, !shortSubtitle.isEmpty { Text(shortSubtitle) }
                }
                .font(MonoFont.secondary)
                .foregroundStyle(Mono.mutedForeground)
                .lineLimit(1)
            }
        }
    }

    #if !os(tvOS)
    /// The height of a title of two lines, unseen: every card of a shelf is
    /// as tall, and a short title's spare line falls under its subtitle, not
    /// between them.
    private var reservedLines: some View {
        VStack(spacing: 3 * Metrics.scale) {
            Text(verbatim: " ")
                .font(MonoFont.body.weight(.semibold))
                .lineLimit(2, reservesSpace: true)
            if subtitle?.isEmpty == false {
                Text(verbatim: " ").font(MonoFont.secondary)
            }
        }
        .hidden()
        .accessibilityHidden(true)
    }
    #endif
}

extension PosterCard {
    init(release: Release, width: CGFloat = HomeMetrics.poster, showsArtist: Bool = true) {
        let year = release.year.map(String.init)
        let line = showsArtist ? [release.artistLine, year] : [year, release.kind.label]
        self.init(artworkURL: release.artworkURL, title: release.title,
                  subtitle: line.compactMap { $0 }.joined(separator: " · "),
                  shortSubtitle: showsArtist ? release.artistLine : nil, width: width)
    }

    init(playlist: CatalogPlaylist, width: CGFloat = HomeMetrics.largePoster) {
        self.init(artworkURL: playlist.pictureURL, title: playlist.title,
                  subtitle: playlist.trackCount.map(Format.titles), width: width)
    }

    init(artist: ArtistSummary, width: CGFloat = HomeMetrics.poster) {
        self.init(artworkURL: artist.avatarURL, title: artist.name, subtitle: Self.artistSubtitle, width: width, circle: true)
    }

    /// Under an artist's name: none but on Apple TV, as every artist shelf
    /// and grid already says « Artistes ».
    #if os(tvOS)
    static let artistSubtitle: String? = "Artiste"
    #else
    static let artistSubtitle: String? = nil
    #endif
}

// MARK: - Quick picks

/// What was played last, as a grid of small tiles (cover and title) at the top
/// of the page: one tap starts it again.
struct QuickPicksGrid: View {
    @Environment(PlayerController.self) private var player
    let tracks: [Track]
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Half the columns at accessibility text sizes (one on an iPhone): more
    /// cut the titles to a few letters.
    private var columns: Int {
        let columns = sizeClass == .regular ? 4 : HomeMetrics.quickPickColumns
        return typeSize.isAccessibilitySize ? max(columns / 2, 1) : columns
    }
    #elseif os(macOS)
    @State private var width: CGFloat = 0
    /// Two in a small window, where four cut the titles to a few letters;
    /// never three, which leaves the last row short.
    private var columns: Int { width == 0 || width >= 680 ? HomeMetrics.quickPickColumns : 2 }
    #else
    private let columns = HomeMetrics.quickPickColumns
    #endif

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8 * Metrics.scale), count: columns),
                  spacing: 8 * Metrics.scale) {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, track in
                Button { player.play(tracks, startAt: i) } label: { QuickPickTile(track: track) }
                    .buttonStyle(MonoTileButtonStyle(focusScale: 1.05))
                    .contextMenu { TrackMenu(track: track) }
            }
        }
        #if os(macOS)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        #endif
        .padding(.horizontal, Metrics.pagePadding)
    }
}

private struct QuickPickTile: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.monoFocused) private var focused
    let track: Track

    private var isCurrent: Bool { player.current?.id == track.id }

    private var title: some View {
        Text(track.title)
            .font(MonoFont.secondary.weight(.semibold))
            .foregroundStyle(focused ? Mono.primaryForeground : Mono.foreground)
    }

    private var artist: some View {
        Text(track.primaryArtist)
            .font(MonoFont.caption)
            .foregroundStyle(focused ? Mono.primaryForeground.opacity(0.7) : Mono.mutedForeground)
            .lineLimit(1)
    }

    var body: some View {
        HStack(spacing: 10 * Metrics.scale) {
            ArtworkView(url: track.artworkURL, cornerRadius: 0)
                .frame(width: HomeMetrics.quickPickArtwork, height: HomeMetrics.quickPickArtwork)
            #if os(tvOS)
            // The title and the artist when the title holds on one line,
            // else the title alone on two: whole, seen from afar.
            ViewThatFits(in: .horizontal) {
                VStack(alignment: .leading, spacing: 1) {
                    title.lineLimit(1)
                    artist
                }
                title.lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, isCurrent ? 0 : 10 * Metrics.scale)
            #else
            // Every tile alike, title then artist. A long title is cut, not
            // set smaller: next to the others, it looked like a mistake.
            VStack(alignment: .leading, spacing: 1) {
                title
                    .lineLimit(1)
                artist
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, isCurrent ? 0 : 10 * Metrics.scale)
            #endif
            if isCurrent {
                NowPlayingGlyph(color: focused ? Mono.primaryForeground : Mono.highlight)
                    .padding(.trailing, 10 * Metrics.scale)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(focused ? Mono.foreground : Mono.foreground.opacity(0.09))
        .clipShape(RoundedRectangle(cornerRadius: 6 * Metrics.scale, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

// MARK: - Charts

/// A chart as Apple Music shows its top songs: numbered rows four by four, in
/// columns scrolled sideways, the next column peeking in.
struct RankedTrackColumns: View {
    @Environment(PlayerController.self) private var player
    let tracks: [Track]
    var rows = 4
    /// Numbered (a chart); false: covers only ("À redécouvrir").
    var ranked = true

    /// Where a row's text starts (row padding, rank, cover, spacing): the
    /// separators start there.
    private var textInset: CGFloat { (ranked ? 62 : 26) * Metrics.scale + Metrics.rowArtwork }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: shelfIndicators) {
            LazyHStack(alignment: .top, spacing: 16 * Metrics.scale) {
                ForEach(Array(stride(from: 0, to: tracks.count, by: rows)), id: \.self) { start in
                    column(from: start)
                        .containerRelativeFrame(.horizontal) { length, _ in
                            // HomeMetrics are per platform already: not scaled again.
                            // Numbered, narrower: the next column shows its
                            // covers, not a row of lone digits.
                            min(length * (ranked ? 0.82 : 0.9), HomeMetrics.rankedColumnMax)
                        }
                }
            }
            .scrollTargetLayout()
            .padding(.vertical, 6 * Metrics.scale)
        }
        .shelfScrollIndicators()
        .contentMargins(.horizontal, Metrics.pagePadding - 12 * Metrics.scale, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        #if os(tvOS)
        .scrollClipDisabled()
        .focusSection()
        #endif
    }

    private func column(from start: Int) -> some View {
        let end = min(start + rows, tracks.count)
        return VStack(spacing: 0) {
            ForEach(start..<end, id: \.self) { i in
                Button { player.play(tracks, startAt: i) } label: {
                    TrackRow(track: tracks[i], leading: ranked ? .ranked(i + 1) : .artwork)
                }
                .buttonStyle(MonoRowButtonStyle())
                .trackMenu(tracks[i])
                if i < end - 1 {
                    Rectangle().fill(Mono.border).frame(height: 0.5 * Metrics.scale)
                        .padding(.leading, textInset)
                        .padding(.trailing, 12 * Metrics.scale)
                }
            }
        }
    }
}

// MARK: - Play buttons

/// The white play disc of cards and banners: loads the tracks (an album, a
/// playlist), then plays them.
struct PlayDiscButton: View {
    @Environment(PlayerController.self) private var player
    var diameter: CGFloat = 46 * Metrics.scale
    var shuffled = false
    let tracks: () async -> [Track]
    @State private var loading = false

    var body: some View {
        Button {
            Task {
                loading = true
                defer { loading = false }
                let list = await tracks()
                guard !list.isEmpty else { return }
                if shuffled { player.playShuffled(list) } else { player.play(list) }
            }
        } label: {
            ZStack {
                if loading {
                    ProgressView().tint(Mono.primaryForeground)
                } else {
                    Image(systemName: shuffled ? "shuffle" : "play.fill")
                        .font(.system(size: diameter * 0.36, weight: .bold))
                        .offset(x: shuffled ? 0 : diameter * 0.03)
                }
            }
        }
        .buttonStyle(MonoPlayDiscButtonStyle(diameter: diameter))
        .disabled(loading)
        .monoIconLabel(shuffled ? "Aléatoire" : "Lire")
    }
}

extension PlayDiscButton {
    /// Plays an album, loaded first (search results and charts list it without its tracks).
    init(release: Release, diameter: CGFloat = 46 * Metrics.scale) {
        self.init(diameter: diameter) { (try? await Catalog.shared.release(id: release.id).tracks) ?? [] }
    }

    init(playlist: CatalogPlaylist, diameter: CGFloat = 46 * Metrics.scale) {
        self.init(diameter: diameter) { (try? await Catalog.shared.playlistTracks(id: playlist.id)) ?? [] }
    }
}

// MARK: - Genres

/// A colour per genre (Deezer's ids), for the tiles and banners; others take
/// one from the same palette.
enum GenrePalette {
    private static let known: [String: (Double, Double, Double)] = [
        "132": (0.86, 0.17, 0.47),  // Pop
        "116": (0.91, 0.38, 0.13),  // Rap/Hip Hop
        "152": (0.78, 0.12, 0.16),  // Rock
        "113": (0.52, 0.26, 0.86),  // Dance
        "165": (0.72, 0.18, 0.62),  // R&B
        "85": (0.05, 0.53, 0.55),   // Alternative
        "106": (0.13, 0.40, 0.90),  // Electro
        "466": (0.46, 0.52, 0.18),  // Folk
        "144": (0.10, 0.58, 0.30),  // Reggae
        "129": (0.16, 0.27, 0.58),  // Jazz
        "52": (0.33, 0.31, 0.76),   // Chanson française
        "84": (0.70, 0.45, 0.15),   // Country
        "98": (0.36, 0.43, 0.52),   // Classique
        "173": (0.56, 0.11, 0.26),  // Films/Jeux vidéo
        "464": (0.27, 0.27, 0.31),  // Metal
        "169": (0.80, 0.55, 0.10),  // Soul & Funk
        "153": (0.10, 0.31, 0.62),  // Blues
        "95": (0.20, 0.64, 0.84),   // Jeunesse
        "197": (0.92, 0.35, 0.35),  // Latino
        "2": (0.85, 0.53, 0.05),    // Musique africaine
        "12": (0.02, 0.50, 0.42),   // Musique arabe
        "16": (0.84, 0.30, 0.56),   // Musique asiatique
        "75": (0.33, 0.62, 0.16),   // Musique brésilienne
        "81": (0.93, 0.48, 0.10),   // Musique indienne
    ]

    static func color(for genre: Genre) -> Color {
        let rgb = known[genre.id] ?? Array(known.values.sorted { $0.0 < $1.0 })[stableIndex(genre.id, count: known.count)]
        return Color(red: rgb.0, green: rgb.1, blue: rgb.2)
    }

    /// A colour of the palette for any key (a playlist's id), always the same.
    static func color(forKey key: String) -> Color {
        let palette = known.values.sorted { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }
        let rgb = palette[stableIndex(key, count: palette.count)]
        return Color(red: rgb.0, green: rgb.1, blue: rgb.2)
    }

    private static func stableIndex(_ id: String, count: Int) -> Int {
        id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % count
    }
}

/// A genre as a coloured tile: its name, and its picture tilted in the corner.
struct GenreTile: View {
    @Environment(\.monoFocused) private var focused
    let genre: Genre

    var body: some View {
        let color = GenrePalette.color(for: genre)
        let shape = RoundedRectangle(cornerRadius: HomeMetrics.posterRadius, style: .continuous)
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [color, color.opacity(0.75)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .background(Color.black)
            GeometryReader { geo in
                let side = geo.size.height * 0.62
                ArtworkView(url: genre.pictureURL, cornerRadius: 6 * Metrics.scale)
                    .frame(width: side, height: side)
                    .rotationEffect(.degrees(25))
                    .shadow(color: .black.opacity(0.35), radius: 8, x: -2, y: 4)
                    .position(x: geo.size.width - side * 0.32, y: geo.size.height - side * 0.36)
            }
            Text(genre.name)
                .font(.system(size: 17 * Metrics.scale, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .padding(12 * Metrics.scale)
                .padding(.trailing, 28 * Metrics.scale)
        }
        .aspectRatio(1.75, contentMode: .fit)
        .clipShape(shape)
        .overlay { if focused { shape.stroke(Mono.foreground, lineWidth: 4) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(genre.name)
    }
}

// MARK: - Page

/// The page's colour wash: the colour of the cover on show, fading into the
/// background (it follows the hero as it turns).
struct HomeBackdrop: View {
    let url: URL?

    var body: some View {
        ArtworkTinted(url: url) { tint in
            LinearGradient(stops: [.init(color: tint.color.opacity(0.65), location: 0),
                                   .init(color: tint.color.opacity(0.5), location: 0.3),
                                   .init(color: tint.shade(0.6).opacity(0.22), location: 0.65),
                                   .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .accessibilityHidden(true)
    }
}

/// Grey blocks in the shape of the page while the catalog answers.
struct HomeSkeleton: View {
    enum Part { case all, hero, shelves }
    var part = Part.all
    @State private var dimmed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if !os(tvOS)
    /// The page's width (nil until measured): the hero's layout follows it.
    @State private var width: CGFloat?
    #endif
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalClass
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
            if part != .shelves {
                RoundedRectangle(cornerRadius: HomeMetrics.heroRadius, style: .continuous)
                    .fill(Mono.card)
                    .frame(height: heroHeight)
                    .padding(.horizontal, Metrics.pagePadding)
                    #if !os(tvOS)
                    // The page dots' room under the slides.
                    .padding(.bottom, 28 * Metrics.scale)
                    #endif
            }
            if part != .hero { shelves }
        }
        // The page's width, whatever the row of six posters asks: wider, it
        // widened the whole page, shifted left and cut.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        #if !os(tvOS)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        #endif
        .clipped()
        .opacity(dimmed ? 0.45 : 1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dimmed)
        .onAppear { dimmed = true }
        .accessibilityElement()
        .accessibilityLabel("Chargement")
        // Split around « Pour vous », the page still says it once.
        .accessibilityHidden(part == .shelves)
    }

    /// The hero's own height, from the same layout as the carousel: the tall
    /// slide's shape on an iPhone, the wide slide's height elsewhere (lower
    /// on an iPhone in landscape), so the page does not jump when it comes.
    private var heroHeight: CGFloat {
        #if os(tvOS)
        HomeMetrics.heroWideHeight * (Metrics.scale == 1 ? 1.3 : 1)
        #elseif os(iOS)
        let layout = HeroLayout(width: width, compactClass: sizeClass == .compact)
        if layout.tall, let slideWidth = layout.slideWidth { return slideWidth / 0.86 }
        return verticalClass == .compact ? HeroLayout.landscapePhoneHeight : HomeMetrics.heroWideHeight
        #else
        HomeMetrics.heroWideHeight
        #endif
    }

    private var shelves: some View {
        ForEach(0..<2, id: \.self) { _ in
            VStack(alignment: .leading, spacing: 14 * Metrics.scale) {
                RoundedRectangle(cornerRadius: 4).fill(Mono.card)
                    .frame(width: 180 * Metrics.scale, height: 22 * Metrics.scale)
                HStack(spacing: 16 * Metrics.scale) {
                    ForEach(0..<6, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: HomeMetrics.posterRadius, style: .continuous).fill(Mono.card)
                            .frame(width: HomeMetrics.poster, height: HomeMetrics.poster)
                    }
                }
            }
            .padding(.horizontal, Metrics.pagePadding)
        }
    }
}
