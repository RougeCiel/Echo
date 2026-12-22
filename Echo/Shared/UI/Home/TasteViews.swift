import EchoKit
import SwiftUI

/// Opens "Vos goûts" from the home page.
enum TasteRoute: Hashable { case profile }

// MARK: - Mix card

/// A mix made for the listener: its picture (the artist, the genre, a
/// cover), tinted with its colour, "Mix" and its name over it; tapping plays.
struct MixCard: View {
    let mix: HomeMix
    /// The play glyph on the cover; false where tapping opens the mix instead.
    var showsPlay = true
    let play: () -> Void

    var body: some View {
        Button(action: play) { MixCardFace(mix: mix, showsPlay: showsPlay) }
            .buttonStyle(MonoTileButtonStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Mix \(mix.title). \(mix.subtitle)")
            .accessibilityHint("Lance la lecture")
    }
}

/// What a mix card shows, whatever tapping it does (plays, or opens the
/// mix's page for « Faits pour vous »).
struct MixCardFace: View {
    let mix: HomeMix
    var showsPlay = true

    private var width: CGFloat { HomeMetrics.largePoster }

    var body: some View {
        VStack(alignment: .leading, spacing: 3 * Metrics.scale) {
            MixCover(title: mix.title, artworkURL: mix.artworkURL, side: width, base: base,
                     symbol: personal?.symbol, showsPlay: showsPlay)
                .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
                .padding(.bottom, 7 * Metrics.scale)
            Text(mix.subtitle)
                .font(MonoFont.secondary)
                .foregroundStyle(Mono.mutedForeground)
                .lineLimit(2, reservesSpace: true)
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var personal: PersonalMix.Kind? {
        if case .personal(let k) = mix.kind { return k }
        return nil
    }

    /// The genre's own colour, a made-for-you mix's own, else the picture's.
    private func base(_ tint: ArtworkColor) -> Color {
        if case .genre(let g) = mix.kind { return GenrePalette.color(for: g) }
        if case .personal(let k) = mix.kind { return k.color }
        if case .liked = mix.kind, mix.artworkURL == nil { return Color(white: 0.3) }
        return tint.shade(0.75)
    }
}

/// A mix's square cover: its picture fading into its colour, « MIX » and its
/// name over it. With a `symbol` (the mixes Echo makes, « J'ai envie de… »)
/// the colour is the mix's own and the picture is drawn in it, so each mix
/// keeps its colour whatever its first track; without a picture, the symbol
/// fills the corner.
struct MixCover: View {
    let title: String
    let artworkURL: URL?
    var side: CGFloat = HomeMetrics.largePoster
    /// The colour under the title, from the picture's when it has to be.
    var base: (ArtworkColor) -> Color = { $0.shade(0.75) }
    var symbol: String?
    var eyebrow: String? = "MIX"
    var showsPlay = true

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HomeMetrics.posterRadius, style: .continuous)
        // A mix with its own colour needs nothing from its picture.
        ArtworkTinted(url: symbol == nil ? artworkURL : nil) { tint in
            let color = base(tint)
            ZStack(alignment: .bottomLeading) {
                if symbol != nil {
                    LinearGradient(colors: [color, color.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        .background(Color.black)
                } else {
                    shape.fill(color)
                }
                picture
                LinearGradient(stops: [.init(color: .clear, location: 0.35),
                                       .init(color: color.opacity(0.85), location: 0.72),
                                       .init(color: color, location: 1)],
                               startPoint: .top, endPoint: .bottom)
                if let symbol, artworkURL == nil {
                    // Decoration: VoiceOver would read the symbol's name
                    // (« Ajouter À Calendrier » for Nouveautés).
                    Image(systemName: symbol)
                        .font(.system(size: side * 0.42, weight: .bold))
                        .foregroundStyle(.white.opacity(0.22))
                        .accessibilityHidden(true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, side * 0.14)
                        .padding(.trailing, side * 0.1)
                }
                // Under « MIX » and the symbol: the cover may have big
                // letters there.
                if eyebrow != nil, artworkURL != nil {
                    LinearGradient(stops: [.init(color: .black.opacity(0.6), location: 0),
                                           .init(color: .black.opacity(0.45), location: 0.2),
                                           .init(color: .clear, location: 0.45)],
                                   startPoint: .top, endPoint: .bottom)
                }
                labels
            }
            // The tinted picture blends with the colour only.
            .compositingGroup()
            .frame(width: side, height: side)
            .clipShape(shape)
            .modifier(FocusRing())
        }
    }

    @ViewBuilder
    private var picture: some View {
        let image = CachedImage(url: artworkURL, size: 500) { Color.clear }
            .frame(width: side, height: side)
            .clipped()
        if symbol != nil {
            // The cover's light and shade in the mix's colour.
            image.grayscale(1).blendMode(.luminosity).opacity(0.9)
        } else {
            image
        }
    }

    private var labels: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                if let eyebrow {
                    HStack(spacing: 5 * Metrics.scale) {
                        EchoLogo(size: 13 * Metrics.scale, color: .white)
                        Text(eyebrow)
                            .font(MonoFont.eyebrow)
                            .tracking(1.2)
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 8 * Metrics.scale)
                    .padding(.vertical, 5 * Metrics.scale)
                    .background(Capsule().fill(.black.opacity(0.7)))
                }
                Spacer(minLength: 0)
                if let symbol, artworkURL != nil {
                    Image(systemName: symbol)
                        .font(.system(size: 17 * Metrics.scale, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.5), radius: 4)
                        .accessibilityHidden(true)
                }
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 8 * Metrics.scale) {
                // « Énergie · Electro » breaks at its dot, not wherever it falls.
                Text(title.replacingOccurrences(of: " · ", with: "\n"))
                    .font(MonoFont.sectionTitle)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .shadow(color: .black.opacity(0.3), radius: 6)
                Spacer(minLength: 0)
                if showsPlay {
                    Image(systemName: "play.fill")
                        .font(.system(size: 14 * Metrics.scale, weight: .bold))
                        .foregroundStyle(Mono.primaryForeground)
                        .frame(width: 34 * Metrics.scale, height: 34 * Metrics.scale)
                        .background(Circle().fill(Mono.foreground))
                }
            }
        }
        .padding(12 * Metrics.scale)
    }
}

// MARK: - Invitation

/// The home page's invitation to pick tastes, while there is too little to
/// go on (a new listener). Dismissable.
struct TasteSetupCard: View {
    @State private var taste = TasteStore.shared

    var body: some View {
        HStack(alignment: .top, spacing: 14 * Metrics.scale) {
            Image(systemName: "sparkles")
                .font(.system(size: 22 * Metrics.scale, weight: .semibold))
                .foregroundStyle(Mono.foreground)
                .frame(width: 44 * Metrics.scale, height: 44 * Metrics.scale)
                .glassSurface(Circle())
            VStack(alignment: .leading, spacing: 6 * Metrics.scale) {
                Text("Un accueil fait pour vous")
                    .font(MonoFont.body.weight(.bold))
                    .foregroundStyle(Mono.foreground)
                Text("Choisissez quelques genres et artistes. Ensuite, Echo apprend de ce que vous écoutez, aimez et passez.")
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 16 * Metrics.scale) {
                    NavigationLink(value: TasteRoute.profile) {
                        Text("Choisir mes goûts")
                    }
                    .buttonStyle(MonoPrimaryButtonStyle())
                    #if os(tvOS)
                    // The corner's « × » is not on Apple TV.
                    Button("Plus tard") { withAnimation { taste.finishSetup() } }
                        .monoSecondaryButtonStyle()
                    #endif
                }
                .padding(.top, 6 * Metrics.scale)
            }
            Spacer(minLength: 0)
            #if !os(tvOS)
            Button { withAnimation { taste.finishSetup() } } label: {
                Image(systemName: "xmark").font(.system(size: 13, weight: .bold))
            }
            .buttonStyle(MonoIconButtonStyle(diameter: 30))
            .monoIconLabel("Plus tard")
            #endif
        }
        .padding(16 * Metrics.scale)
        .glassPanel(cornerRadius: 20 * Metrics.scale)
    }
}

// MARK: - Vos goûts

/// What Echo knows of the listener's tastes, and where they change it: their
/// genres and artists as worked out (shares, top artists), the genres and
/// artists picked by hand, the artists no longer recommended, a reset.
struct TasteView: View {
    @State private var taste = TasteStore.shared
    @State private var home = HomeModel.shared
    @State private var store = LibraryStore.shared
    /// Artists of each genre's chart, to pick from.
    @State private var suggestions: [String: [ArtistSummary]] = [:]
    @State private var pictures: [String: URL] = [:]
    @State private var confirmReset = false
    /// False where the stack already opens artist pages (the home page's).
    var opensArtists = true

    private var profile: TasteProfile { taste.profile }

    /// Picked genres, else the profile's favourites, else the catalog's first.
    private var suggestionGenres: [Genre] {
        let picked = taste.settings.genres.compactMap { id in home.pickableGenres.first { $0.id == id } }
        if !picked.isEmpty { return picked }
        let top = profile.topGenres(3).compactMap { id in home.pickableGenres.first { $0.id == id } }
        return top.isEmpty ? Array(home.pickableGenres.prefix(3)) : top
    }

    /// An artist to pick, with the genre whose chart has them.
    private struct Suggestion: Identifiable {
        let artist: ArtistSummary
        let genre: String
        var id: String { artist.id }
    }

    /// The artists picked, so they can be unpicked; then chart artists of
    /// those genres in turn, each once, not hidden.
    private var suggestedArtists: [Suggestion] {
        let picked = taste.settings.artists.map { a in
            Suggestion(artist: ArtistSummary(id: a.id, name: a.name, avatarURL: pictures[a.id] ?? home.avatars[a.id]),
                       genre: taste.settings.artistGenres[a.id] ?? "")
        }
        let lists = suggestionGenres.map { g in (suggestions[g.id] ?? []).map { Suggestion(artist: $0, genre: g.id) } }
        var seen = Set(taste.settings.hiddenArtists.map(\.id)).union(picked.map(\.id))
        var out: [Suggestion] = []
        for i in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where i < list.count && seen.insert(list[i].id).inserted { out.append(list[i]) }
        }
        return picked + out.prefix(max(18 - picked.count, 9))
    }

    /// A favourite genre and its share of the listening.
    private struct Share: Identifiable {
        let genre: Genre
        let share: Double
        var id: String { genre.id }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                // On Apple TV the page's title is in the page (none in the
                // bar), and the block, with nothing to press, is made
                // reachable: up from the artists brings the top back.
                VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                    #if os(tvOS)
                    Text("Vos goûts")
                        .font(MonoFont.pageTitle)
                        .foregroundStyle(Mono.foreground)
                        .accessibilityAddTraits(.isHeader)
                    #endif
                    intro
                    basis
                    if !profile.genres.isEmpty { genreShares }
                }
                .monoReadableBlock()
                .padding(.horizontal, Metrics.pagePadding)
                if !profile.artists.isEmpty { topArtists }
                genrePicker
                artistPicker
                if !taste.settings.hiddenArtists.isEmpty { hidden }
                resetButton
            }
            .padding(.vertical, 16 * Metrics.scale)
        }
        .scrollIndicators(.hidden)
        .background(Mono.background.ignoresSafeArea())
        .monoNavigationTitle("Vos goûts")
        .settingsTitleEdge()
        #if os(iOS)
        // Small on iPad (see `inlineTitleOnPad`).
        .navigationBarTitleDisplayMode(UIDevice.current.userInterfaceIdiom == .pad ? .inline : .large)
        #endif
        .modifier(ArtistDestination(enabled: opensArtists))
        .task { await home.loadGenres() }
        .task(id: suggestionGenres.map(\.id)) { await loadSuggestions() }
        .task(id: profile.topArtists(10).map(\.id) + taste.settings.artists.map(\.id)) { await loadPictures() }
        .onDisappear { taste.finishSetup() }
        .confirmationDialog("Réinitialiser vos goûts ?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Réinitialiser", role: .destructive) { taste.reset() }
        } message: {
            Text("Les genres et artistes choisis, les artistes masqués et les titres passés sont oubliés. Votre bibliothèque et votre historique restent.")
        }
    }

    // MARK: Sections

    private var intro: some View {
        Text("Echo apprend de vos écoutes, de vos titres aimés, de vos albums, des artistes suivis et des titres que vous passez. Tout reste sur l'appareil.")
            .font(MonoFont.secondary)
            .foregroundStyle(Mono.mutedForeground)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// What counts most right now, so an import or a session shows.
    @ViewBuilder
    private var basis: some View {
        let basis = TasteEngine.basis(LibraryStore.shared.library)
        let parts = [basis.playsToday > 0 ? "\(Format.number(basis.playsToday)) \(basis.playsToday > 1 ? "écoutes" : "écoute") ces dernières 24 h" : nil,
                     basis.addedLately > 0 ? "\(Format.titles(basis.addedLately)) \(basis.addedLately > 1 ? "ajoutés" : "ajouté") ce dernier mois" : nil,
                     basis.yearPlaylist.map { "votre playlist « \($0) »" }].compactMap { $0 }
        if !parts.isEmpty {
            Label("Ce qui compte le plus en ce moment : \(parts.formatted(.list(type: .and).locale(Locale(identifier: "fr_FR")))).", systemImage: "sparkles")
                .font(MonoFont.secondary.weight(.medium))
                .foregroundStyle(Mono.foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The favourite genres as bars, in each genre's colour.
    private var genreShares: some View {
        let shown = profile.genres.prefix(6).compactMap { g -> Share? in
            guard let genre = home.genres.first(where: { $0.id == g.item }) else { return nil }
            return Share(genre: genre, share: g.share)
        }
        let maxShare = shown.map(\.share).max() ?? 1
        return VStack(alignment: .leading, spacing: 12 * Metrics.scale) {
            SectionHeader("Vos genres")
            ForEach(shown) { item in
                let genre = item.genre, share = item.share
                HStack(spacing: 12 * Metrics.scale) {
                    Text(genre.name)
                        .font(MonoFont.body)
                        .foregroundStyle(Mono.foreground)
                        .frame(width: 120 * Metrics.scale, alignment: .leading)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    GeometryReader { geo in
                        Capsule()
                            .fill(GenrePalette.color(for: genre).gradient)
                            .frame(width: max(8, geo.size.width * share / maxShare))
                    }
                    .frame(height: 10 * Metrics.scale)
                    Text("\(Int((share * 100).rounded())) %")
                        .font(MonoFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(Mono.mutedForeground)
                        .frame(width: 44 * Metrics.scale, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var topArtists: some View {
        let artists = profile.artists.prefix(10).map { ArtistSummary(id: $0.item.id, name: $0.item.name, avatarURL: pictures[$0.item.id]) }
        return Shelf(title: "Vos artistes", items: artists) { artist in
            NavigationLink(value: ArtistLink(id: artist.id)) { PosterCard(artist: artist) }
                .buttonStyle(MonoTileButtonStyle())
                .contextMenu {
                    Button { taste.hide(ArtistRef(id: artist.id, name: artist.name)) } label: {
                        Label("Ne plus recommander", systemImage: "hand.thumbsdown")
                    }
                }
        }
    }

    private var genrePicker: some View {
        VStack(alignment: .leading, spacing: 12 * Metrics.scale) {
            SectionHeader("Genres que vous aimez")
            if home.pickableGenres.isEmpty {
                ProgressView().frame(maxWidth: .infinity)
            } else {
                FlowLayout(spacing: 8 * Metrics.scale) {
                    ForEach(home.pickableGenres) { genre in
                        let picked = taste.settings.isPicked(genre: genre.id)
                        Button {
                            withAnimation(.easeOut(duration: 0.15)) { taste.toggle(genre: genre.id) }
                        } label: {
                            Label(genre.name, systemImage: picked ? "checkmark" : "plus")
                                .labelStyle(PillLabelStyle())
                        }
                        .buttonStyle(MonoPillButtonStyle(selected: picked))
                        .accessibilityAddTraits(picked ? .isSelected : [])
                    }
                }
                #if os(tvOS)
                // Down from the artists above lands in the pills, whichever column.
                .focusSection()
                #endif
            }
        }
        .padding(.horizontal, Metrics.pagePadding)
    }

    private var artistPicker: some View {
        VStack(alignment: .leading, spacing: 12 * Metrics.scale) {
            VStack(alignment: .leading, spacing: 2 * Metrics.scale) {
                SectionHeader("Artistes que vous aimez")
                Text(suggestionGenres.isEmpty ? "Les artistes du moment" : "Populaires en " + suggestionGenres.map(\.name).joined(separator: ", "))
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
            }
            let suggested = suggestedArtists
            if suggested.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 20)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96 * Metrics.scale), spacing: 12 * Metrics.scale, alignment: .top)],
                          spacing: 16 * Metrics.scale) {
                    ForEach(suggested) { s in
                        ArtistBubble(artist: s.artist, picked: taste.settings.isPicked(artist: s.artist.id), fillsColumn: true) {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                taste.toggle(artist: ArtistRef(id: s.artist.id, name: s.artist.name), genre: s.genre)
                            }
                        }
                    }
                }
                #if os(tvOS)
                .focusSection()
                #endif
            }
        }
        .padding(.horizontal, Metrics.pagePadding)
    }

    private var hidden: some View {
        VStack(alignment: .leading, spacing: 10 * Metrics.scale) {
            SectionHeader("Ne plus recommander")
            ForEach(taste.settings.hiddenArtists, id: \.id) { artist in
                HStack {
                    Text(artist.name).font(MonoFont.body).foregroundStyle(Mono.foreground)
                    Spacer()
                    Button("Recommander à nouveau") { withAnimation { taste.unhide(artist.id) } }
                        .font(MonoFont.secondary.weight(.semibold))
                        .monoInlineActionStyle()
                }
                .padding(.vertical, 4 * Metrics.scale)
            }
        }
        .padding(.horizontal, Metrics.pagePadding)
    }

    private var resetButton: some View {
        Button(role: .destructive) { confirmReset = true } label: {
            Label("Réinitialiser vos goûts", systemImage: "arrow.counterclockwise")
        }
        .monoSecondaryButtonStyle()
        .frame(maxWidth: .infinity)
        #if os(tvOS)
        // The full width leads to the button: down from any column of the
        // artists reaches it.
        .focusSection()
        #endif
    }

    // MARK: Loading

    private func loadSuggestions() async {
        for genre in suggestionGenres where suggestions[genre.id] == nil {
            if let feed = home.charts[genre.id] {
                suggestions[genre.id] = feed.artists
            } else if let feed = try? await Catalog.shared.genreFeed(id: genre.id) {
                suggestions[genre.id] = feed.artists
            }
        }
    }

    private func loadPictures() async {
        let followed = Dictionary(store.library.followedArtists.compactMap { f in f.item.avatarURL.map { (f.item.id, $0) } }) { a, _ in a }
        let wanted = profile.topArtists(10) + taste.settings.artists.filter { a in !profile.topArtists(10).contains { $0.id == a.id } }
        for a in wanted where pictures[a.id] == nil {
            if let url = home.avatars[a.id] ?? followed[a.id] {
                pictures[a.id] = url
            } else if let url = try? await Catalog.shared.artistSummary(id: a.id)?.avatarURL {
                pictures[a.id] = url
            }
        }
    }
}

/// Opens artist pages, where the navigation stack does not already.
private struct ArtistDestination: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                .navigationDestination(for: ArtistLink.self) { ArtistView(artistId: $0.id) }
                .navigationDestination(for: DiscographyLink.self) { DiscographyView(artist: $0.artist, filter: $0.filter) }
        } else {
            content
        }
    }
}

/// An artist to pick: round picture, a check once picked, the name under it.
struct ArtistBubble: View {
    let artist: ArtistSummary
    let picked: Bool
    /// Shown without a picture (« Aucun » in « J'ai envie de… »).
    var placeholderSymbol = "person.fill"
    /// As wide as its column (in a grid: the first ones on the page's margin).
    var fillsColumn = false
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            BubbleFace(artist: artist, picked: picked, placeholderSymbol: placeholderSymbol, fillsColumn: fillsColumn)
        }
        .buttonStyle(MonoTileButtonStyle(focusScale: 1.06))
        #if os(iOS)
        .sensoryFeedback(.selection, trigger: picked)
        #endif
        .accessibilityLabel(artist.name)
        .accessibilityAddTraits(picked ? [.isSelected, .isButton] : .isButton)
    }
}

/// The bubble's picture and name, read from inside the button: on Apple TV a
/// white ring away from the picture marks the focus (the ring on the picture
/// marks a pick), and the name brightens.
private struct BubbleFace: View {
    @Environment(\.monoFocused) private var focused
    let artist: ArtistSummary
    let picked: Bool
    let placeholderSymbol: String
    let fillsColumn: Bool

    #if os(tvOS)
    private var side: CGFloat? { 84 * Metrics.scale }
    /// Clear of the focus ring.
    private static let nameSpacing: CGFloat = 22
    #else
    private static let nameSpacing = 6 * Metrics.scale
    private var side: CGFloat? { fillsColumn ? nil : 84 * Metrics.scale }
    #endif

    var body: some View {
        VStack(spacing: Self.nameSpacing) {
            ArtworkView(url: artist.avatarURL, circle: true, placeholderSymbol: placeholderSymbol)
                .frame(width: side, height: side)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    Circle().stroke(Mono.foreground, lineWidth: picked ? 3 : 0)
                }
                .overlay {
                    if focused {
                        Circle().stroke(Mono.foreground, lineWidth: 4).padding(-10)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if picked {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12 * Metrics.scale, weight: .bold))
                            .foregroundStyle(Mono.primaryForeground)
                            .frame(width: 26 * Metrics.scale, height: 26 * Metrics.scale)
                            .background(Circle().fill(Mono.foreground))
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .scaleEffect(picked ? 1.04 : 1)
            Text(artist.name)
                .font(MonoFont.caption)
                .foregroundStyle(picked || focused ? Mono.foreground : Mono.mutedForeground)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

extension View {
    /// Apple TV: reached by up and down from anywhere above or below, not only
    /// from right under it: the focus skipped the rows that end before it.
    /// Takes the width offered (`FlowLayout` gives the last of a row the rest).
    @ViewBuilder
    func reachableFromRow() -> some View {
        #if os(tvOS)
        frame(maxWidth: .infinity, alignment: .leading).focusSection()
        #else
        self
        #endif
    }
}

/// Icon then title, tight, for pills.
struct PillLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5 * Metrics.scale) {
            configuration.icon.font(.system(size: 11 * Metrics.scale, weight: .bold))
            configuration.title
        }
    }
}

/// Lays its children out in rows, wrapping to the next row when one is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(for: subviews, width: proposal.width ?? .infinity)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(for: subviews, width: bounds.width) {
            var x = bounds.minX
            for i in row.indices {
                let size = subviews[i].sizeThatFits(.unspecified)
                var offer = size
                #if os(tvOS)
                // The rest of the row to its last view: see `reachableFromRow`.
                if i == row.indices.last { offer.width = max(size.width, bounds.maxX - x) }
                #endif
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(offer))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func rows(for subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.indices.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(i)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
