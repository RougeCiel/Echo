import EchoKit
import SwiftUI

// MARK: - Filter chips

/// What the Bibliothèque shows under its chips: everything, or one kind.
enum LibraryFilter: String, CaseIterable, Identifiable {
    case playlists = "Playlists", albums = "Albums", artists = "Artistes"
    var id: Self { self }
}

/// The chips at the top of the Bibliothèque: one kind at a time; the chosen
/// chip again, or the cross, shows everything again.
struct LibraryFilterBar: View {
    @Binding var filter: LibraryFilter?
    let counts: [LibraryFilter: Int]
    #if os(tvOS)
    @Environment(\.openPage) private var openPage
    @FocusState private var searchFocused: Bool
    @State private var searching = false
    #endif
    #if !os(tvOS)
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The row moved from its start: the first chip slides under the cross.
    @State private var scrolled = false
    #endif

    var body: some View {
        #if os(tvOS)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8 * Metrics.scale) {
                // A chip for everything, chosen while nothing else is: one
                // chip always shows what the page holds, and the row never
                // shifts under the focus as a cross comes and goes.
                Button("Tout") { choose(nil) }
                    .buttonStyle(MonoPillButtonStyle(selected: filter == nil))
                    .accessibilityAddTraits(filter == nil ? .isSelected : [])
                chips
                // The library search, on a page of its own: the tab carries
                // no search field on a TV.
                Button {
                    searching = true
                    openPage(LibraryRoute.search)
                } label: {
                    Label("Rechercher", systemImage: "magnifyingglass")
                }
                .buttonStyle(MonoPillButtonStyle(selected: false))
                .focused($searchFocused)
                .onAppear {
                    // BACK from the search: on this chip again, not the first.
                    // Once the page is back: sooner, the first chip took the
                    // focus after it.
                    guard searching else { return }
                    searching = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        searchFocused = false
                        DispatchQueue.main.async { searchFocused = true }
                    }
                }
            }
            .padding(.horizontal, Metrics.pagePadding)
            .padding(.vertical, 8 * Metrics.scale)
        }
        .scrollClipDisabled()
        #else
        HStack(spacing: 0) {
            // Beside the row, not in it: it scrolled away as the chosen chip
            // was brought to the centre.
            if filter != nil {
                Button { choose(nil) } label: {
                    ZStack {
                        // As tall as the chips' text.
                        Text(verbatim: " ")
                        Image(systemName: "xmark").font(.system(size: 13, weight: .bold))
                    }
                }
                .buttonStyle(MonoPillButtonStyle(selected: false))
                .monoIconLabel("Tout afficher")
                .padding(.leading, Metrics.pagePadding)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Self.chipSpacing) { chips }
                        .padding(.leading, filter == nil ? Metrics.pagePadding : Self.chipSpacing)
                        .padding(.trailing, Metrics.pagePadding)
                        .padding(.vertical, 8)
                        .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).minX < -1 } action: { scrolled = $0 }
                        .id(Self.rowID)
                }
                // Beside the cross, chips fade out instead of being cut; at rest
                // the fade falls on the gap.
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [filter == nil ? .black : .clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: scrolled ? 20 : Self.chipSpacing)
                        Color.black
                    }
                }
                // The chip chosen whole on screen: the last ones start cut at
                // the edge. None chosen: the row back on the page's margin.
                .onChange(of: filter) { _, f in
                    // After the layout that brings in the cross, or takes it
                    // away: sooner, the row moves under the scroll and the
                    // chip ends at the edge.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(60))
                        withAnimation(.easeInOut(duration: 0.25)) { show(f, in: proxy) }
                    }
                }
                // Back from a search, which rebuilds the row at its start.
                .onAppear {
                    guard let filter else { return }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(60))
                        show(filter, in: proxy)
                    }
                }
            }
        }
        #endif
    }

    #if !os(tvOS)
    /// The end of the row for the last chip, else its start, where the first
    /// two are whole (not in large type: the chosen one is then centred).
    private func show(_ f: LibraryFilter?, in proxy: ScrollViewProxy) {
        if let f, typeSize > .xLarge {
            proxy.scrollTo(f, anchor: .center)
        } else {
            proxy.scrollTo(Self.rowID, anchor: f == LibraryFilter.allCases.last ? .trailing : .leading)
        }
    }

    private static let rowID = "library-chips"
    #if os(iOS)
    /// Tight, for the three chips to fit a phone's width.
    private static let chipSpacing: CGFloat = 6
    #else
    private static let chipSpacing: CGFloat = 8
    #endif
    #endif

    private var chips: some View {
        ForEach(LibraryFilter.allCases) { f in
            Button { choose(filter == f ? nil : f) } label: {
                HStack(spacing: 6 * Metrics.scale) {
                    Text(f.rawValue)
                    if let n = counts[f], n > 0 {
                        Text(Format.number(n)).monospacedDigit().opacity(0.55)
                    }
                }
            }
            .buttonStyle(MonoPillButtonStyle(selected: filter == f))
            .accessibilityAddTraits(filter == f ? .isSelected : [])
            .id(f)
        }
    }

    private func choose(_ f: LibraryFilter?) {
        withAnimation(.easeInOut(duration: 0.2)) { filter = f }
    }
}

// MARK: - Quick tiles

/// The four doors of the Bibliothèque (Titres aimés, Téléchargés,
/// Historique, Récap), as Home's quick picks: 2 columns on iPhone, 4 wider.
struct LibraryTilesGrid: View {
    @State private var store = LibraryStore.shared
    @State private var downloads = DownloadManager.shared
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    /// One column at accessibility text sizes: two cut every title to a few letters.
    private var columns: Int {
        if typeSize.isAccessibilitySize { return 1 }
        return sizeClass == .regular ? 4 : HomeMetrics.quickPickColumns
    }
    #elseif os(macOS)
    /// The grid's width: four tiles in a narrow window cut even their names.
    @State private var width: CGFloat = 0
    /// Four or two, never three and one left alone.
    private var columns: Int { width == 0 || width >= 680 ? 4 : 2 }
    #else
    private let columns = HomeMetrics.quickPickColumns
    #endif

    var body: some View {
        let library = store.library
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8 * Metrics.scale), count: columns),
                  spacing: 8 * Metrics.scale) {
            tile(.liked, symbol: "heart.fill", colors: [rgb(0.42, 0.16, 0.62), rgb(0.13, 0.40, 0.90)], title: "Titres aimés",
                 detail: library.likedTracks.isEmpty ? "Aucun titre" : Format.titles(library.likedTracks.count))
            tile(.downloads, symbol: "arrow.down.circle.fill", colors: [rgb(0.10, 0.58, 0.30), rgb(0.05, 0.53, 0.55)],
                 title: Self.downloadsTitle, detail: downloadsDetail)
            tile(.history, symbol: "clock.arrow.circlepath", colors: [rgb(0.91, 0.38, 0.13), rgb(0.85, 0.53, 0.05)],
                 title: "Historique", detail: library.recentTracks(limit: 1).first?.title ?? "Rien écouté")
            tile(.recap, symbol: "chart.bar.xaxis", colors: [rgb(0.42, 0.16, 0.62), rgb(0.86, 0.22, 0.42)],
                 title: "Récap", detail: RecapView.monthName(Calendar.current.component(.month, from: Date())))
        }
        #if os(macOS)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        #endif
        .padding(.horizontal, Metrics.pagePadding)
    }

    /// The short name everywhere: « Téléchargements » was cut on a small
    /// iPhone and in a narrow Mac window.
    private static let downloadsTitle = "Téléchargés"

    private var downloadsDetail: String {
        if !downloads.jobs.isEmpty { return "\(Format.number(downloads.jobs.count)) en cours" }
        let n = downloads.library.releases.count
        return n == 0 ? "Rien hors ligne" : (n == 1 ? "1 album" : "\(Format.number(n)) albums")
    }

    private func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r, green: g, blue: b) }

    private func tile(_ route: LibraryRoute, symbol: String, colors: [Color], title: String, detail: String) -> some View {
        NavigationLink(value: route) {
            LibraryTile(symbol: symbol, colors: colors, title: title, detail: detail)
        }
        .buttonStyle(MonoTileButtonStyle(focusScale: 1.05))
    }
}

/// A coloured square with a symbol, a title and a muted line, on a faint
/// plate (Home's quick pick tiles).
struct LibraryTile: View {
    @Environment(\.monoFocused) private var focused
    let symbol: String
    let colors: [Color]
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 10 * Metrics.scale) {
            Image(systemName: symbol)
                .font(.system(size: 22 * Metrics.scale, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: HomeMetrics.quickPickArtwork, height: HomeMetrics.quickPickArtwork)
                .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            // Always the title and its line: a long detail (the last track played) is cut,
            // never traded for the title alone; a large text size shrinks the title a little.
            VStack(alignment: .leading, spacing: 1) {
                titleText.lineLimit(1).minimumScaleFactor(0.8)
                Text(detail)
                    .font(MonoFont.caption)
                    .foregroundStyle(focused ? Mono.primaryForeground.opacity(0.7) : Mono.mutedForeground)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(focused ? Mono.foreground : Mono.foreground.opacity(0.09))
        .clipShape(RoundedRectangle(cornerRadius: 6 * Metrics.scale, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(detail)
    }

    private var titleText: some View {
        Text(title)
            .font(MonoFont.secondary.weight(.semibold))
            .foregroundStyle(focused ? Mono.primaryForeground : Mono.foreground)
    }
}

// MARK: - Covers

/// A playlist's cover: the catalog's own, else its tracks' covers (one, or
/// a 2×2 grid of four), else a cover made from its name (a colour of its
/// own, its initials).
struct PlaylistCover: View {
    let coverURL: URL?
    let artworkURLs: [URL]
    let seed: UUID
    let name: String
    var cornerRadius: CGFloat = Mono.radiusSmall

    init(coverURL: URL?, artworkURLs: [URL], seed: UUID, name: String, cornerRadius: CGFloat = Mono.radiusSmall) {
        self.coverURL = coverURL
        self.artworkURLs = artworkURLs
        self.seed = seed
        self.name = name
        self.cornerRadius = cornerRadius
    }

    init(playlist: Playlist, cornerRadius: CGFloat = Mono.radiusSmall) {
        self.init(coverURL: playlist.coverURL, artworkURLs: playlist.artworkURLs, seed: playlist.id,
                  name: playlist.name, cornerRadius: cornerRadius)
    }

    var body: some View {
        Group {
            if let coverURL {
                ArtworkView(url: coverURL, cornerRadius: 0)
            } else if !artworkURLs.isEmpty {
                CoverMosaic(urls: artworkURLs)
            } else {
                GeneratedCover(seed: seed, name: name)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// One cover, or four in a 2×2 grid.
struct CoverMosaic: View {
    let urls: [URL]

    var body: some View {
        if urls.count >= 4 {
            // In a square of its own: the tiles never widen the cover.
            Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow { tile(urls[0]); tile(urls[1]) }
                    GridRow { tile(urls[2]); tile(urls[3]) }
                }
            }
            .clipped()
        } else {
            tile(urls.first)
        }
    }

    private func tile(_ url: URL?) -> some View {
        ArtworkView(url: url, cornerRadius: 0)
    }
}

/// The cover of a playlist without covers: a gradient in a colour of its
/// own (from its id), a large faint symbol and its initials.
struct GeneratedCover: View {
    let seed: UUID
    let name: String

    var body: some View {
        let color = GenrePalette.color(forKey: seed.uuidString)
        let initials = Playlist.initials(of: name)
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            ZStack {
                LinearGradient(colors: [color, color.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .background(Color.black)
                if side < 60 * Metrics.scale {
                    // A thumbnail: the initials alone, else the symbol.
                    if initials.isEmpty {
                        Image(systemName: "music.note.list")
                            .font(.system(size: side * 0.4, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    } else {
                        Text(initials)
                            .font(.system(size: side * 0.38, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
                    }
                } else {
                    Image(systemName: "music.note.list")
                        .font(.system(size: side * 0.42, weight: .bold))
                        .foregroundStyle(.white.opacity(0.22))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, side * 0.1)
                        .padding(.trailing, side * 0.1)
                    if !initials.isEmpty {
                        Text(initials)
                            .font(.system(size: side * 0.28, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                            .padding(side * 0.1)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentTransition(.opacity)
        }
        .accessibilityHidden(true)
    }
}

/// A folder's cover: its playlists' covers dimmed, a folder glyph on glass.
struct FolderCover: View {
    let urls: [URL]
    var cornerRadius: CGFloat = HomeMetrics.posterRadius

    var body: some View {
        ZStack {
            Mono.secondary
            if !urls.isEmpty {
                CoverMosaic(urls: urls).opacity(0.55)
            }
            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height)
                Image(systemName: "folder.fill")
                    .font(.system(size: side * 0.2, weight: .semibold))
                    .foregroundStyle(Mono.foreground)
                    .frame(width: side * 0.42, height: side * 0.42)
                    .glassSurface(Circle())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }
}

// MARK: - Cards

/// A card's name and the line under it. Two lines for the name, as the album
/// cards: playlists often start alike. One on Apple TV.
struct CardTexts: View {
    let name: String
    let detail: String
    /// Instead of a detail too long for the card (`PosterCard.shortSubtitle`).
    var shortDetail: String?
    /// In a shelf: room for two lines under every card. The row takes its
    /// height from the first ones, and a longer name further on shrank its cover.
    var reservesLines = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            #if !os(tvOS)
            if reservesLines {
                texts("A\nA", "A").hidden().accessibilityHidden(true)
            }
            #endif
            texts(name, detail)
        }
        .multilineTextAlignment(.leading)
    }

    private func texts(_ name: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3 * Metrics.scale) {
            Text(name)
                .font(MonoFont.body.weight(.semibold))
                .foregroundStyle(Mono.foreground)
                #if os(tvOS)
                .lineLimit(1)
                #else
                .lineLimit(2)
                #endif
            ViewThatFits(in: .horizontal) {
                Text(detail)
                if let shortDetail { Text(shortDetail) }
            }
            .font(MonoFont.secondary)
            .foregroundStyle(Mono.mutedForeground)
            .lineLimit(1)
        }
    }
}

/// A playlist as a large cover, its name and what it holds (« Deezer ·
/// 62 titres », « Mix · 30 titres », « Vide »). Fills its grid cell; give it
/// a width in a shelf.
struct PlaylistCard: View {
    let playlist: Playlist
    var pinned = false
    /// In a shelf (`CardTexts`).
    var reservesLines = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3 * Metrics.scale) {
            PlaylistCover(playlist: playlist, cornerRadius: HomeMetrics.posterRadius)
                .modifier(FocusRing())
                .overlay(alignment: .topLeading) { if pinned { PinBadge().padding(6 * Metrics.scale) } }
                .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
                .padding(.bottom, 7 * Metrics.scale)
            CardTexts(name: playlist.name, detail: Self.subtitle(of: playlist), reservesLines: reservesLines)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Where it comes from, and how many tracks.
    static func subtitle(of playlist: Playlist) -> String {
        let count = playlist.tracks.isEmpty ? "Vide" : Format.titles(playlist.tracks.count)
        if playlist.source?.catalogId != nil { return "Deezer · \(count)" }
        if playlist.source?.mix != nil { return "Mix · \(count)" }
        return count
    }
}

/// A folder as a card: its playlists' covers under a folder glyph.
struct FolderCard: View {
    let folder: PlaylistFolder
    let playlists: [Playlist]
    var pinned = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3 * Metrics.scale) {
            FolderCover(urls: Self.covers(of: playlists))
                .modifier(FocusRing())
                .overlay(alignment: .topLeading) { if pinned { PinBadge().padding(6 * Metrics.scale) } }
                .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
                .padding(.bottom, 7 * Metrics.scale)
            CardTexts(name: folder.name,
                      detail: "Dossier · " + (playlists.count == 1 ? "1 playlist" : "\(playlists.count) playlists"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// One cover per playlist, up to four.
    static func covers(of playlists: [Playlist]) -> [URL] {
        Array(playlists.compactMap { $0.coverURL ?? $0.artworkURLs.first }.prefix(4))
    }
}

/// The first card of the grid: a dashed square with a plus.
struct NewPlaylistCard: View {
    @Environment(\.monoFocused) private var focused

    var body: some View {
        VStack(alignment: .leading, spacing: 3 * Metrics.scale) {
            NewPlaylistSquare(cornerRadius: HomeMetrics.posterRadius, highlighted: focused)
                .modifier(FocusRing())
                .padding(.bottom, 7 * Metrics.scale)
            Text("Nouvelle playlist")
                .font(MonoFont.body.weight(.semibold))
                .foregroundStyle(Mono.foreground)
                .lineLimit(1)
            Text("Créer ou générer")
                .font(MonoFont.secondary)
                .foregroundStyle(Mono.mutedForeground)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A faint square with a dashed border and a plus.
struct NewPlaylistSquare: View {
    var cornerRadius: CGFloat = Mono.radiusSmall
    var highlighted = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(Mono.foreground.opacity(highlighted ? 0.16 : 0.06))
            .overlay {
                shape.strokeBorder(Mono.mutedForeground.opacity(0.45),
                                   style: StrokeStyle(lineWidth: 1.5 * Metrics.scale, dash: [6 * Metrics.scale, 4 * Metrics.scale]))
            }
            .overlay {
                GeometryReader { geo in
                    Image(systemName: "plus")
                        .font(.system(size: max(14, geo.size.width * 0.24), weight: .light))
                        .foregroundStyle(Mono.foreground.opacity(0.85))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .accessibilityHidden(true)
    }
}

private struct PinBadge: View {
    var body: some View {
        Image(systemName: "pin.fill")
            .font(.system(size: 11 * Metrics.scale, weight: .bold))
            .foregroundStyle(Mono.foreground)
            .frame(width: 26 * Metrics.scale, height: 26 * Metrics.scale)
            .glassSurface(Circle())
            .accessibilityLabel("Épinglé")
    }
}

// MARK: - Rows (list layout, search, pickers)

struct PlaylistRow: View {
    let playlist: Playlist
    var pinned = false
    var side: CGFloat = 48

    var body: some View {
        HStack(spacing: 14 * Metrics.scale) {
            PlaylistCover(playlist: playlist)
                .frame(width: side * Metrics.scale, height: side * Metrics.scale)
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name).monoLinkForeground(Mono.foreground).lineLimit(1)
                Text(PlaylistCard.subtitle(of: playlist))
                    .font(MonoFont.secondary)
                    .monoLinkForeground(Mono.mutedForeground)
                    .lineLimit(1)
            }
            if pinned { PinMark() }
        }
    }
}

struct FolderRow: View {
    let folder: PlaylistFolder
    let playlists: [Playlist]
    var pinned = false
    var side: CGFloat = 48

    var body: some View {
        HStack(spacing: 14 * Metrics.scale) {
            FolderCover(urls: FolderCard.covers(of: playlists), cornerRadius: Mono.radiusSmall)
                .frame(width: side * Metrics.scale, height: side * Metrics.scale)
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name).monoLinkForeground(Mono.foreground).lineLimit(1)
                Text("Dossier · " + (playlists.count == 1 ? "1 playlist" : "\(playlists.count) playlists"))
                    .font(MonoFont.secondary)
                    .monoLinkForeground(Mono.mutedForeground)
            }
            if pinned { PinMark() }
        }
    }
}

private struct PinMark: View {
    var body: some View {
        Spacer()
        Image(systemName: "pin.fill")
            .font(MonoFont.caption)
            .monoLinkForeground(Mono.mutedForeground)
            .accessibilityLabel("Épinglé")
    }
}

// MARK: - Actions

/// « Enchaîner », next to « Aléatoire » on the lists of tracks: an order that
/// flows, by tempo and energy (`PlayerController.playFlowing`).
struct FlowButton: View {
    @Environment(PlayerController.self) private var player
    let tracks: [Track]
    var iconOnly = false

    static let title = "Enchaîner"
    static let symbol = "metronome"
    static let hint = "Lit les titres dans un ordre qui suit le tempo, la tonalité et l'énergie."

    var body: some View {
        Button { player.playFlowing(tracks) } label: {
            Label(Self.title, systemImage: Self.symbol).labelStyle(CompactLabelStyle(iconOnly: iconOnly))
        }
        .monoSecondaryButtonStyle()
        .disabled(tracks.count < 3)
        .monoIconLabel(Self.title)
        .accessibilityHint(Self.hint)
        .learnsTempos(of: tracks)
    }

    /// Changes when the list does, cheaply.
    fileprivate static func key(_ tracks: [Track]) -> String {
        "\(tracks.count)|\(tracks.first?.id ?? "")|\(tracks.last?.id ?? "")"
    }
}

extension View {
    /// Shown, asks Deezer for the tempos « Enchaîner » does not know yet.
    func learnsTempos(of tracks: [Track]) -> some View {
        task(id: FlowButton.key(tracks)) { TempoStore.shared.warm(tracks) }
    }
}

/// « Enchaîner » in a menu (a playlist's « … »).
struct FlowMenuItem: View {
    @Environment(PlayerController.self) private var player
    let tracks: [Track]

    var body: some View {
        Button { player.playFlowing(tracks) } label: {
            Label(FlowButton.title, systemImage: FlowButton.symbol)
        }
        .disabled(tracks.count < 3)
    }
}

/// « Préparer pour le DJ » in the menu of a playlist or a mix, or what stops it.
struct DJPrepareMenuItem: View {
    let source: DJPreparation.Source
    let tracks: [Track]
    @State private var preparation = DJPreparation.shared

    var body: some View {
        if preparation.isPreparing(source) {
            Button { preparation.stop() } label: { Label("Arrêter la préparation", systemImage: "stop.circle") }
        } else {
            Button { preparation.prepare(source, tracks: tracks) } label: {
                Label("Préparer pour le DJ", systemImage: "waveform.badge.magnifyingglass")
            }
            .disabled(tracks.isEmpty)
        }
    }
}

/// How « Préparer pour le DJ » goes, under the name of the playlist or the mix.
struct DJPrepareStatus: View {
    let source: DJPreparation.Source
    let tracks: [Track]
    @State private var preparation = DJPreparation.shared

    var body: some View {
        if let progress = preparation.progress(of: source, tracks: tracks) {
            HStack(spacing: 8 * Metrics.scale) {
                if !progress.isOver, !progress.isHot { ProgressView().controlSize(.small) }
                Text(Self.text(progress))
                    .font(MonoFont.secondary)
                    .monospacedDigit()
                    .foregroundStyle(Mono.mutedForeground)
                #if !os(tvOS)
                // On Apple TV, in the menu: one more stop above the buttons for the remote.
                if !progress.isOver {
                    Button { preparation.stop() } label: {
                        Text("Arrêter").font(MonoFont.secondary.weight(.semibold)).foregroundStyle(Mono.foreground)
                    }
                    // Else the whole row of the list would be the button.
                    .buttonStyle(.borderless)
                }
                #endif
            }
        }
    }

    static func text(_ p: DJPreparer.Progress) -> String {
        var parts = [String]()
        if !p.isOver {
            parts.append("\(Format.titles(p.done)) sur \(p.total)")
            if p.isHot { parts.append("en pause, l'appareil est chaud") }
        } else {
            parts.append("DJ : \(Format.titles(p.ready)) \(p.ready > 1 ? "prêts" : "prêt")" + (p.isNotKept ? " sur \(p.total)" : ""))
            if p.isNotKept { parts.append("enregistrement impossible, vérifiez l'espace libre") }
            if p.left > 0 { parts.append("\(p.left) \(p.left > 1 ? "laissés" : "laissé") à AutoMix") }
            if p.beyond > 0 { parts.append("\(p.beyond) au-delà du nombre gardé") }
        }
        if p.missing > 0 { parts.append("\(p.missing) \(p.missing > 1 ? "absents" : "absent") de l'appareil") }
        return parts.joined(separator: " · ")
    }
}

/// A playlist's actions: play, queue, pin, file in a folder, edit, delete
/// (asked first through `onDelete`).
struct PlaylistActions: View {
    @Environment(PlayerController.self) private var player
    @State private var store = LibraryStore.shared
    let playlist: Playlist
    @Binding var naming: PlaylistNaming?
    var onDelete: () -> Void

    var body: some View {
        let library = store.library
        let pinned = library.isPinned(playlist.id)
        Button { player.play(playlist.tracks) } label: { Label("Lire", systemImage: "play.fill") }
            .disabled(playlist.tracks.isEmpty)
        Button { player.playShuffled(playlist.tracks) } label: { Label("Aléatoire", systemImage: "shuffle") }
            .disabled(playlist.tracks.count < 2)
        FlowMenuItem(tracks: playlist.tracks)
        QueueMenuItems(tracks: playlist.tracks)
        DJPrepareMenuItem(source: .playlist(playlist.id), tracks: playlist.tracks)
        Divider()
        Button { store.update { $0.togglePin(playlist.id) } } label: {
            Label(pinned ? "Désépingler" : "Épingler", systemImage: pinned ? "pin.slash" : "pin")
        }
        if !library.folders.isEmpty {
            let current = library.folder(containing: playlist.id)?.id
            Menu {
                ForEach(library.folders.filter { $0.id != current }) { folder in
                    Button(folder.name) { store.update { $0.move(playlist: playlist.id, to: folder.id) } }
                }
                if current != nil {
                    Button { store.update { $0.move(playlist: playlist.id, to: nil) } } label: {
                        Label("Sortir du dossier", systemImage: "folder.badge.minus")
                    }
                }
            } label: {
                Label("Déplacer vers", systemImage: "folder")
            }
        }
        Button { naming = .rename(playlist) } label: { Label("Nom et description…", systemImage: "pencil") }
        Divider()
        Button(role: .destructive, action: onDelete) { Label("Supprimer", systemImage: "trash") }
    }
}

/// A folder's actions: pin, rename, delete (its playlists stay; asked first
/// through `onDelete`).
struct FolderActions: View {
    @State private var store = LibraryStore.shared
    let folder: PlaylistFolder
    @Binding var naming: PlaylistNaming?
    var onDelete: () -> Void

    var body: some View {
        let pinned = store.library.isPinned(folder.id)
        Button { store.update { $0.togglePin(folder.id) } } label: {
            Label(pinned ? "Désépingler" : "Épingler", systemImage: pinned ? "pin.slash" : "pin")
        }
        Button { naming = .renameFolder(folder) } label: { Label("Renommer", systemImage: "pencil") }
        Divider()
        Button(role: .destructive, action: onDelete) { Label("Supprimer le dossier", systemImage: "trash") }
    }
}

// MARK: - Grid

/// Playlists and folders as large covers (or rows), « Nouvelle playlist »
/// first when `onNew` is given. Deleting asks first.
struct PlaylistGrid: View {
    @State private var store = LibraryStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    #endif
    let entries: [LibraryEntry]
    var asList = false
    var onNew: (() -> Void)?
    @Binding var naming: PlaylistNaming?
    @State private var pendingDelete: LibraryEntry?

    var body: some View {
        Group {
            if asList { list } else { grid }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.85), value: entries.map(\.id))
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { entry in
            switch entry {
            case .playlist(let p):
                Button("Supprimer", role: .destructive) { withAnimation { store.update { $0.deletePlaylist(p.id) } } }
            case .folder(let f):
                Button("Supprimer le dossier", role: .destructive) { withAnimation { store.update { $0.deleteFolder(f.id) } } }
            }
        } message: { entry in
            if case .folder = entry { Text("Ses playlists sont gardées.") }
        }
    }

    private var deleteTitle: String {
        switch pendingDelete {
        case .playlist(let p): return "Supprimer « \(p.name) » ?"
        case .folder(let f): return "Supprimer le dossier « \(f.name) » ?"
        case nil: return ""
        }
    }

    private var columns: [GridItem] {
        #if os(iOS)
        if sizeClass == .compact {
            // One column at accessibility text sizes: two cut every title to a few letters.
            return Array(repeating: GridItem(.flexible(), spacing: LibraryGridColumns.spacing, alignment: .top),
                         count: typeSize.isAccessibilitySize ? 1 : 2)
        }
        return [GridItem(.adaptive(minimum: LibraryGridColumns.minimum), spacing: LibraryGridColumns.spacing, alignment: .top)]
        #else
        return [GridItem(.adaptive(minimum: Metrics.cardWidth), spacing: 16 * Metrics.scale, alignment: .top)]
        #endif
    }

    private var grid: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 20 * Metrics.scale) {
            if let onNew {
                Button(action: onNew) { NewPlaylistCard() }
                    .buttonStyle(MonoTileButtonStyle())
                    .contextMenu { newMenu }
                    .accessibilityHint("Crée une playlist")
            }
            ForEach(entries) { entry in
                card(entry)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .padding(.horizontal, Metrics.pagePadding)
        .transition(.opacity)
    }

    private var list: some View {
        LazyVStack(alignment: .leading, spacing: 2 * Metrics.scale) {
            if let onNew {
                Button(action: onNew) {
                    HStack(spacing: 14 * Metrics.scale) {
                        NewPlaylistSquare()
                            .frame(width: 56 * Metrics.scale, height: 56 * Metrics.scale)
                        Text("Nouvelle playlist").monoLinkForeground(Mono.foreground)
                        Spacer(minLength: 0)
                    }
                    .rowPadding()
                }
                .buttonStyle(MonoRowButtonStyle())
                .contextMenu { newMenu }
            }
            ForEach(entries) { entry in
                row(entry)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, Metrics.pagePadding - 8 * Metrics.scale)
        .transition(.opacity)
    }

    @ViewBuilder
    private var newMenu: some View {
        Button { naming = .newFolder } label: { Label("Nouveau dossier", systemImage: "folder.badge.plus") }
        Button { MixWish.shared.open() } label: { Label("J'ai envie de…", systemImage: "wand.and.stars") }
    }

    @ViewBuilder
    private func card(_ entry: LibraryEntry) -> some View {
        let library = store.library
        switch entry {
        case .playlist(let p):
            NavigationLink(value: LibraryRoute.playlist(p.id)) {
                PlaylistCard(playlist: p, pinned: library.isPinned(p.id))
            }
            .buttonStyle(MonoTileButtonStyle())
            .contextMenu { PlaylistActions(playlist: p, naming: $naming) { pendingDelete = entry } }
        case .folder(let f):
            NavigationLink(value: LibraryRoute.folder(f.id)) {
                FolderCard(folder: f, playlists: library.playlists(in: f.id), pinned: library.isPinned(f.id))
            }
            .buttonStyle(MonoTileButtonStyle())
            .contextMenu { FolderActions(folder: f, naming: $naming) { pendingDelete = entry } }
        }
    }

    @ViewBuilder
    private func row(_ entry: LibraryEntry) -> some View {
        let library = store.library
        switch entry {
        case .playlist(let p):
            NavigationLink(value: LibraryRoute.playlist(p.id)) {
                PlaylistRow(playlist: p, pinned: library.isPinned(p.id), side: 56).rowPadding()
            }
            .buttonStyle(MonoRowButtonStyle())
            .contextMenu { PlaylistActions(playlist: p, naming: $naming) { pendingDelete = entry } }
        case .folder(let f):
            NavigationLink(value: LibraryRoute.folder(f.id)) {
                FolderRow(folder: f, playlists: library.playlists(in: f.id), pinned: library.isPinned(f.id), side: 56).rowPadding()
            }
            .buttonStyle(MonoRowButtonStyle())
            .contextMenu { FolderActions(folder: f, naming: $naming) { pendingDelete = entry } }
        }
    }
}

private extension View {
    func rowPadding() -> some View {
        padding(.horizontal, 8 * Metrics.scale)
            .padding(.vertical, 5 * Metrics.scale)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }
}

/// A small sort menu (arrows), for a section's header.
struct LibrarySortMenu<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]

    var body: some View {
        Menu {
            Picker("Trier par", selection: $selection) {
                ForEach(options.indices, id: \.self) { i in Text(options[i].1).tag(options[i].0) }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(MonoFont.secondary.weight(.semibold))
                .monoMutedActionLabel()
                #if os(iOS)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                #elseif os(macOS)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
                #endif
        }
        #if os(tvOS)
        .monoSecondaryButtonStyle()
        #else
        .buttonStyle(.plain)
        #endif
        #if os(macOS)
        .menuIndicator(.hidden)
        .fixedSize()
        #endif
        .monoIconLabel("Trier")
    }
}

// MARK: - Sections and pages

/// The playlists of the Bibliothèque: a sort menu and a grid / list switch
/// in the header, « Nouvelle playlist » first, pins, folders, then playlists.
struct PlaylistsSection: View {
    @State private var store = LibraryStore.shared
    @AppStorage("library.playlists.order") private var order: PlaylistOrder = .recent
    @AppStorage("library.playlists.list") private var asList = false
    @Binding var naming: PlaylistNaming?
    /// Its own title (the Bibliothèque); the Playlists page has it in the bar.
    var showsTitle = true
    /// The Bibliothèque's overview: the first few, then « Tout afficher »
    /// (`showAll`) in place of the sort and layout controls.
    var showAll: (() -> Void)?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The page's width, for the grid's columns on iPad.
    @State private var width: CGFloat = 0
    /// A row and a half of the grid on iPhone (two rows with « Nouvelle playlist »);
    /// on iPad one full row of as many columns as the grid lays out, « Nouvelle
    /// playlist » included (4 columns in portrait: 3, not 5 and a half-empty row).
    private var overviewCount: Int {
        if sizeClass == .compact { return 3 }
        guard width > 0 else { return 5 }
        let columns = LibraryGridColumns.count(width: width - 2 * Metrics.pagePadding, compact: false)
        return max(columns - 1, 3)
    }
    /// At accessibility sizes the title and its controls stack: side by side
    /// both were hyphenated.
    private var headerLayout: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4 * Metrics.scale))
                                     : AnyLayout(HStackLayout(alignment: .center, spacing: 4 * Metrics.scale))
    }
    private var stacksHeader: Bool { typeSize.isAccessibilitySize }
    #else
    #if os(tvOS)
    /// One row of the grid, « Nouvelle playlist » included.
    private let overviewCount = 4
    #else
    private let overviewCount = 5
    #endif
    private var headerLayout: AnyLayout { AnyLayout(HStackLayout(alignment: .center, spacing: 4 * Metrics.scale)) }
    private let stacksHeader = false
    #endif

    var body: some View {
        let all = store.library.playlistEntries(order: order)
        let limited = showAll != nil && all.count > overviewCount
        let entries = limited ? Array(all.prefix(overviewCount)) : all
        // Every playlist, those in folders too: the number the Playlists chip shows.
        let total = store.library.playlists.count
        VStack(alignment: .leading, spacing: 14 * Metrics.scale) {
            headerLayout {
                if showsTitle {
                    Text("Playlists")
                        .font(MonoFont.sectionTitle)
                        .foregroundStyle(Mono.foreground)
                        .accessibilityAddTraits(.isHeader)
                }
                if !stacksHeader { Spacer(minLength: 12) }
                if limited, let showAll {
                    // No colour of its own: on Apple TV the focused button turns it dark.
                    Button(action: showAll) {
                        Text("Tout afficher")
                            .font(MonoFont.secondary.weight(.semibold))
                    }
                    .monoInlineActionStyle()
                    .accessibilityLabel(total == 1 ? "Afficher la playlist" : "Afficher les \(Format.number(total)) playlists")
                } else if !entries.isEmpty {
                    // Together, also when the header stacks.
                    HStack(spacing: 4 * Metrics.scale) {
                    LibrarySortMenu(selection: $order, options: [(.recent, "Récentes"), (.name, "Nom"), (.created, "Date de création")])
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { asList.toggle() }
                    } label: {
                        Image(systemName: asList ? "square.grid.2x2" : "list.bullet")
                            .font(MonoFont.secondary.weight(.semibold))
                            .monoMutedActionLabel()
                            #if os(iOS)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                            #elseif os(macOS)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                            #endif
                    }
                    #if os(tvOS)
                    .monoSecondaryButtonStyle()
                    #else
                    .buttonStyle(.plain)
                    #endif
                    .monoIconLabel(asList ? "Afficher en grille" : "Afficher en liste")
                    }
                }
            }
            .padding(.horizontal, Metrics.pagePadding)
            PlaylistGrid(entries: entries, asList: asList, onNew: { naming = .new(tracks: []) }, naming: $naming)
            if entries.isEmpty {
                PlaylistsEmptyState { naming = .new(tracks: []) }
                    .padding(.horizontal, Metrics.pagePadding)
            }
        }
        #if os(iOS)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        #endif
    }
}

#if os(iOS)
/// The columns of the library's grids (PlaylistGrid, Albums, Artistes): two
/// on a phone, as many 170 pt columns as fit wider, so they all line up.
enum LibraryGridColumns {
    static let spacing: CGFloat = 16
    static let minimum: CGFloat = 170

    /// The columns in `width` (the grid's own width, inside the margins).
    static func count(width: CGFloat, compact: Bool) -> Int {
        if compact { return 2 }
        return max(1, Int((width + spacing) / (minimum + spacing)))
    }

    /// A column's width, for cards of a fixed width that should fill it.
    static func cardWidth(width: CGFloat, count: Int) -> CGFloat {
        max(0, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
    }
}
#endif

/// No playlist yet: an invitation to make one, or to let Echo make a mix.
struct PlaylistsEmptyState: View {
    let onNew: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12 * Metrics.scale) {
            Image(systemName: "music.note.list")
                .font(.system(size: 28 * Metrics.scale, weight: .semibold))
                .foregroundStyle(Mono.mutedForeground)
            Text("Créez votre première playlist")
                .font(MonoFont.sectionTitle)
                .foregroundStyle(Mono.foreground)
            Text("Rassemblez vos titres préférés, ou laissez Echo en composer une selon votre envie.")
                .font(MonoFont.secondary)
                .foregroundStyle(Mono.mutedForeground)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10 * Metrics.scale) { buttons }.monoActionRow()
                VStack(alignment: .leading, spacing: 10 * Metrics.scale) { buttons }
            }
            .padding(.top, 4 * Metrics.scale)
        }
        .padding(18 * Metrics.scale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(cornerRadius: HomeMetrics.posterRadius)
    }

    @ViewBuilder
    private var buttons: some View {
        Button(action: onNew) { Label("Nouvelle playlist", systemImage: "plus").lineLimit(1).fixedSize() }
            .buttonStyle(MonoPrimaryButtonStyle())
        Button { MixWish.shared.open() } label: { Label("J'ai envie de…", systemImage: "wand.and.stars").lineLimit(1).fixedSize() }
            .monoSecondaryButtonStyle()
    }
}

/// Every playlist on a page of its own (Home's « Vos playlists »).
struct LibraryPlaylistsPage: View {
    @State private var naming: PlaylistNaming?
    @Environment(\.openPage) private var openPage

    var body: some View {
        ScrollView {
            #if os(tvOS)
            PlaylistsSection(naming: $naming, showsTitle: true)
                .padding(.vertical, 12 * Metrics.scale)
            #else
            PlaylistsSection(naming: $naming, showsTitle: false)
                .padding(.vertical, 12 * Metrics.scale)
            #endif
        }
        .scrollIndicators(.hidden)
        .background(Mono.background.ignoresSafeArea())
        .monoNavigationTitle("Playlists")
        .inlineTitleOnPad()
        .settingsTitleEdge()
        .playlistNaming($naming) { openPage(LibraryRoute.playlist($0)) }
    }
}

/// Home's « Vos playlists »: the pinned ones, then the latest changed.
struct YourPlaylistsShelf: View {
    @State private var store = LibraryStore.shared

    var body: some View {
        let library = store.library
        let recent = UserLibrary.sorted(library.playlists, by: .recent)
        let shown = Array((recent.filter { library.isPinned($0.id) } + recent.filter { !library.isPinned($0.id) }).prefix(10))
        Shelf(title: "Vos playlists", items: shown, seeAll: .playlists) { playlist in
            NavigationLink(value: LibraryRoute.playlist(playlist.id)) {
                PlaylistCard(playlist: playlist, pinned: library.isPinned(playlist.id), reservesLines: true)
                    .frame(width: HomeMetrics.poster)
            }
            .buttonStyle(MonoTileButtonStyle())
        }
    }
}
