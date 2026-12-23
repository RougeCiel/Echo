import EchoKit
import SwiftUI

/// « J'ai envie de… »: what the listener asks for (kept between launches in
/// UserDefaults "mix.wish"), the mix being made, and whether the sheet is up.
/// One for the app: the sheet hangs from the root, so Home and the Library
/// open the same one, and the root's playlist picker steps aside for it.
@MainActor
@Observable
final class MixWish {
    static let shared = MixWish()

    /// Why no mix came.
    enum Failure: Equatable {
        case network, nothing

        var message: String {
            switch self {
            case .network: return "Impossible de créer ce mix pour l'instant. Vérifiez la connexion et réessayez."
            case .nothing: return "Rien ne correspond à ces critères. Essayez une autre ambiance ou un autre style."
            }
        }

        var symbol: String { self == .network ? "wifi.exclamationmark" : "questionmark.circle" }
    }

    /// The colour of « J'ai envie de… »: its tile and its mixes' cover.
    static let color = Color(red: 0.45, green: 0.28, blue: 0.86)

    private(set) var isPresented = false
    var request: MixRequest {
        didSet { if request != oldValue { save() } }
    }
    /// The result page is pushed in the sheet.
    var showsResult = false
    /// « Créer le mix » is at work.
    private(set) var creating = false
    private(set) var failure: Failure?
    /// « Régénérer » is at work (the result stays on show meanwhile).
    private(set) var regenerating = false
    private(set) var regenerateFailure: Failure?
    /// When the result saved as a playlist was made: its button says « Enregistrée ».
    private(set) var savedStamp: Date?

    @ObservationIgnored private var task: Task<Void, Never>?
    private static let defaultsKey = "mix.wish"

    init() {
        // A request from another build decodes leniently; anything else is the default.
        request = UserDefaults.standard.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode(MixRequest.self, from: $0) } ?? MixRequest()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(request) else { return }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }

    // MARK: Sheet

    /// Opens on the choices (the last result is one tap away, from today).
    func open() {
        showsResult = false
        failure = nil
        regenerateFailure = nil
        isPresented = true
    }

    /// The sheet went away (« Annuler », a swipe, « Lire »): what it was
    /// making is dropped.
    func close() {
        cancel()
        isPresented = false
    }

    func reset() { request = MixRequest() }

    // MARK: Making

    /// « Créer le mix »: a new one replaces any being made; the result is
    /// pushed when it comes.
    func create() { run(request, reroll: 0, avoid: [], again: false) }

    /// « Régénérer »: another draw of the same request, away from the tracks
    /// just heard of.
    func regenerate() {
        guard let mix = MixStore.shared.lastWish, let request = mix.request else { return }
        run(request, reroll: mix.reroll + 1, avoid: MixStore.songKeys(of: mix), again: true)
    }

    private func cancel() {
        task?.cancel()
        task = nil
        creating = false
        regenerating = false
    }

    private func run(_ request: MixRequest, reroll: Int, avoid: Set<String>, again: Bool) {
        cancel()
        failure = nil
        regenerateFailure = nil
        if again { regenerating = true } else { creating = true }
        task = Task { [weak self] in
            let result = await MixStore.shared.make(request, reroll: reroll, avoid: avoid)
            // Cancelled: a newer request (or the sheet closing) owns the state.
            guard let self, !Task.isCancelled else { return }
            task = nil
            creating = false
            regenerating = false
            switch result {
            case .success:
                if !again { showsResult = true }
            case .failure(let error):
                let failure: Failure? = switch error {
                case .network: .network
                case .nothing: .nothing
                case .cancelled: nil
                }
                if again { regenerateFailure = failure } else { self.failure = failure }
            }
        }
    }

    // MARK: Result

    /// Plays the result and closes the sheet: listening is what it was for.
    func play(_ mix: GeneratedMix, shuffled: Bool = false, flowing: Bool = false) {
        if flowing { PlayerController.shared.playFlowing(mix.tracks) } else { MixStore.shared.play(mix, shuffled: shuffled) }
        close()
    }

    func markSaved(_ mix: GeneratedMix?) { savedStamp = mix?.generatedAt }
    func isSaved(_ mix: GeneratedMix) -> Bool { savedStamp == mix.generatedAt }
}

extension View {
    /// Presents « J'ai envie de… » when `MixWish` asks for it; once, at the root.
    func mixWishSheet() -> some View { modifier(MixWishPresenter()) }
}

/// Full screen on Apple TV, a sheet elsewhere.
private struct MixWishPresenter: ViewModifier {
    @State private var wish = MixWish.shared

    func body(content: Content) -> some View {
        let shown = Binding(get: { wish.isPresented }, set: { if !$0 { wish.close() } })
        #if os(tvOS)
        content.fullScreenCover(isPresented: shown) { MixWishSheet().remotePlayPause() }
        #else
        content.sheet(isPresented: shown) { MixWishSheet().modifier(WishSheetSizing()) }
        #endif
    }
}

/// On an iPad, the page's height rather than the small form sheet's: the
/// whole form fits, and the footer does not sit on the « Découverte » chips.
private struct WishSheetSizing: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *) {
            content.presentationSizing(.page)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

extension MixRequest.Mood {
    var symbol: String {
        switch self {
        case .energy: return "bolt.fill"
        case .goodMood: return "sun.max.fill"
        case .party: return "party.popper"
        case .chill: return "leaf.fill"
        case .focus: return "brain.head.profile"
        case .melancholy: return "cloud.rain.fill"
        }
    }
}

extension MixRequest.Familiarity {
    var label: String {
        switch self {
        case .known: return "Valeurs sûres"
        case .mixed: return "Équilibré"
        case .discover: return "Découvertes"
        }
    }

    var caption: String {
        switch self {
        case .known: return "Surtout des titres que vous connaissez."
        case .mixed: return "Moitié connus, moitié nouveaux."
        case .discover: return "Surtout des titres que vous n'avez jamais écoutés."
        }
    }
}

// MARK: - Sheet

/// The choices of « J'ai envie de… », read back as a sentence at the top:
/// an ambiance, up to 3 styles, how much to discover, how long; more options
/// (around an artist, no explicit tracks) folded away. The mix made is pushed
/// as a `MixView`.
struct MixWishSheet: View {
    @State private var wish = MixWish.shared
    @State private var store = MixStore.shared
    @State private var home = HomeModel.shared
    @State private var taste = TasteStore.shared
    @State private var library = LibraryStore.shared
    @State private var showsAllStyles = false
    @State private var showsSubStyles = false
    @State private var showsOptions = false
    @State private var genresTried = false
    /// Pictures of the artists to build around, by id.
    @State private var pictures: [String: URL] = [:]

    private static let durations = [30, 60, 120]
    private static let shortStyleList = 8
    private static let maxStyles = 3

    var body: some View {
        stack
        // The root's picker and toasts are under the sheet (on Apple TV, the
        // result's cover has its own).
        #if os(tvOS)
        .playlistPicker(active: !wish.showsResult)
        #else
        .playlistPicker()
        #endif
        .toastOverlay()
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 480, idealHeight: 640)
        #endif
        #if !os(tvOS)
        .toggleStyle(MonoSwitchToggleStyle())
        // Not on Apple TV: white system buttons there are white on their
        // white focus.
        .tint(Mono.foreground)
        #endif
        .preferredColorScheme(.dark)
        .task {
            if home.genres.isEmpty { await home.loadGenres() }
            genresTried = true
        }
        .task(id: showsOptions ? artistChoices.map(\.id) : []) {
            if showsOptions { await loadPictures() }
        }
        .onAppear {
            // Options chosen earlier stay in view.
            showsOptions = wish.request.artist != nil || wish.request.noExplicit
            showsSubStyles = wish.request.genres.contains { $0 == SubStyle.parentId || SubStyle.of($0) != nil }
        }
    }

    @ViewBuilder
    private var stack: some View {
        #if os(tvOS)
        // The result in a cover of its own: BACK in a cover closes the whole
        // cover before the page can pop (or hear it), so BACK from the result
        // now closes only its cover, back to the choices.
        NavigationStack { page }
            .fullScreenCover(isPresented: $wish.showsResult) {
                NavigationStack { MixView(content: .wish) }
                    .playlistPicker()
                    .toastOverlay()
                    .remotePlayPause()
            }
        #else
        NavigationStack {
            page.navigationDestination(isPresented: $wish.showsResult) { MixView(content: .wish) }
        }
        #endif
    }

    private var page: some View {
        form
            .monoNavigationTitle("J'ai envie de…")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .modifier(OpaqueBar())
            #endif
            #if !os(tvOS)
            // Apple TV: the remote's BACK closes the cover; « Annuler »
            // floated over the choices as they scrolled.
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { wish.close() }
                }
            }
            #endif
    }

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28 * Metrics.scale) {
                #if os(tvOS)
                // The cover on Apple TV shows no navigation title (see
                // `monoNavigationTitle`).
                pageTitle
                #elseif os(macOS)
                // Nor does a sheet on the Mac before macOS 26, which draws it
                // in the sheet's bar.
                if #unavailable(macOS 26.0) { pageTitle }
                #endif
                resume
                sentence
                moods
                styles
                discovery
                duration
                options
                #if os(tvOS)
                footer
                #endif
            }
            .frame(maxWidth: 720 * Metrics.scale, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Metrics.pagePadding)
            .padding(.vertical, 16 * Metrics.scale)
        }
        .scrollIndicators(.hidden)
        .background(Mono.background.ignoresSafeArea())
        #if !os(tvOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            footer
                .frame(maxWidth: 720 * Metrics.scale)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Metrics.pagePadding)
                .padding(.top, 20 * Metrics.scale)
                .padding(.bottom, 12 * Metrics.scale)
                .background {
                    // The choices scroll away under it: they fade above the
                    // buttons and never show through them.
                    VStack(spacing: 0) {
                        LinearGradient(colors: [Mono.background.opacity(0), Mono.background],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 20 * Metrics.scale)
                        Mono.background
                    }
                    .ignoresSafeArea()
                }
        }
        #endif
    }

    #if os(macOS) || os(tvOS)
    private var pageTitle: some View {
        Text("J'ai envie de…")
            .font(MonoFont.pageTitle)
            .foregroundStyle(Mono.foreground)
            .accessibilityAddTraits(.isHeader)
    }
    #endif

    private func genreName(_ id: String) -> String? { home.genres.first { $0.id == id }?.name ?? SubStyle.of(id)?.name }

    // MARK: Top

    /// Today's last result, to go back to without making it again.
    @ViewBuilder
    private var resume: some View {
        if let last = store.lastWish, Calendar.current.isDateInToday(last.generatedAt), !last.tracks.isEmpty {
            Button { wish.showsResult = true } label: {
                HStack(spacing: 12 * Metrics.scale) {
                    ArtworkView(url: last.tracks.first?.artworkURL, cornerRadius: 8 * Metrics.scale)
                        .frame(width: 48 * Metrics.scale, height: 48 * Metrics.scale)
                    VStack(alignment: .leading, spacing: 2 * Metrics.scale) {
                        Text("Reprendre « \(last.title) »")
                            .font(MonoFont.body.weight(.semibold))
                            .foregroundStyle(Mono.foreground)
                            .lineLimit(1)
                        Text(MixText.meta(last, updated: false))
                            .font(MonoFont.secondary)
                            .foregroundStyle(Mono.mutedForeground)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13 * Metrics.scale, weight: .semibold))
                        .foregroundStyle(Mono.mutedForeground)
                }
                .padding(12 * Metrics.scale)
                .glassPanel(cornerRadius: 16 * Metrics.scale)
                .modifier(FocusRing(cornerRadius: 16 * Metrics.scale))
                .contentShape(Rectangle())
            }
            .buttonStyle(MonoTileButtonStyle(focusScale: HomeMetrics.panelFocusScale))
        }
    }

    /// The choices read back as one sentence, as they change.
    private var sentence: some View {
        Text(wish.request.summary(genreName: genreName))
            .font(MonoFont.sectionTitle)
            .foregroundStyle(Mono.foreground)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentTransition(.opacity)
            .animation(.easeInOut(duration: 0.2), value: wish.request)
    }

    // MARK: Choices

    private func section<Content: View>(_ title: String, hint: String? = nil,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12 * Metrics.scale) {
            VStack(alignment: .leading, spacing: 3 * Metrics.scale) {
                Text(title)
                    .font(MonoFont.body.weight(.bold))
                    .foregroundStyle(Mono.foreground)
                    .accessibilityAddTraits(.isHeader)
                if let hint {
                    Text(hint)
                        .font(MonoFont.secondary)
                        .foregroundStyle(Mono.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content()
        }
    }

    private func pill(_ title: String, symbol: String? = nil, selected: Bool,
                      action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { action() }
        } label: {
            if let symbol {
                Label(title, systemImage: symbol).labelStyle(PillLabelStyle())
            } else {
                Text(title)
            }
        }
        .buttonStyle(MonoPillButtonStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .reachableFromRow()
    }

    /// One ambiance or none: tapping the chosen one again clears it.
    private var moods: some View {
        section("Ambiance") {
            FlowLayout(spacing: 8 * Metrics.scale) {
                ForEach(MixRequest.Mood.allCases, id: \.self) { mood in
                    let picked = wish.request.mood == mood
                    pill(mood.title, symbol: mood.symbol, selected: picked) {
                        wish.request.mood = picked ? nil : mood
                    }
                }
            }
        }
    }

    /// The listener's genres first; the first 8, the rest on demand (and any
    /// chosen among them, so a choice never hides).
    private var shownGenres: [Genre] {
        let all = home.chartGenres
        guard !showsAllStyles else { return all }
        return Array(all.prefix(Self.shortStyleList))
            + all.dropFirst(Self.shortStyleList).filter { wish.request.genres.contains($0.id) }
    }

    private var styles: some View {
        section("Style", hint: "Jusqu'à 3 styles. Sans choix : vos styles habituels.") {
            if home.chartGenres.isEmpty {
                if !genresTried { ProgressView().frame(maxWidth: .infinity) }
            } else {
                FlowLayout(spacing: 8 * Metrics.scale) {
                    ForEach(shownGenres) { stylePill($0.id, $0.name) }
                }
                if home.chartGenres.count > Self.shortStyleList {
                    disclosure(showsAllStyles ? "Moins de styles" : "Plus de styles", open: $showsAllStyles)
                }
            }
            // The catalog's « Electro » holds them all: chosen one by one here.
            disclosure("Techno et sous-styles", open: $showsSubStyles)
            // Folded, the chosen ones stay: a choice never hides.
            let shown = SubStyle.all.filter { showsSubStyles || wish.request.genres.contains($0.id) }
            if !shown.isEmpty {
                FlowLayout(spacing: 8 * Metrics.scale) {
                    ForEach(shown) { stylePill($0.id, $0.name) }
                }
                #if os(tvOS)
                .focusSection()
                #endif
            }
        }
    }

    private func stylePill(_ id: String, _ name: String) -> some View {
        let chosen = wish.request.genres
        let picked = chosen.contains(id)
        return pill(name, symbol: picked ? "checkmark" : "plus", selected: picked) {
            if picked {
                wish.request.genres.removeAll { $0 == id }
            } else if chosen.count < Self.maxStyles {
                wish.request.genres.append(id)
            }
        }
        .disabled(!picked && chosen.count >= Self.maxStyles)
    }

    private func disclosure(_ title: String, open: Binding<Bool>) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { open.wrappedValue.toggle() }
        } label: {
            // The chevron after the text, as « Plus d'options ».
            HStack(spacing: 6 * Metrics.scale) {
                Text(title)
                Image(systemName: "chevron.down")
                    .font(.system(size: 12 * Metrics.scale, weight: .bold))
                    .rotationEffect(.degrees(open.wrappedValue ? 180 : 0))
            }
            .font(MonoFont.secondary.weight(.semibold))
            .contentShape(Rectangle())
        }
        .monoInlineActionStyle()
        .accessibilityValue(open.wrappedValue ? "Développé" : "Replié")
        .reachableFromRow()
    }

    private var discovery: some View {
        section("Découverte") {
            FlowLayout(spacing: 8 * Metrics.scale) {
                ForEach(MixRequest.Familiarity.allCases, id: \.self) { f in
                    pill(f.label, selected: wish.request.familiarity == f) { wish.request.familiarity = f }
                }
            }
            Text(wish.request.familiarity.caption)
                .font(MonoFont.secondary)
                .foregroundStyle(Mono.mutedForeground)
                .contentTransition(.opacity)
        }
    }

    private var duration: some View {
        section("Durée") {
            FlowLayout(spacing: 8 * Metrics.scale) {
                ForEach(Self.durations, id: \.self) { minutes in
                    pill(minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h",
                         selected: wish.request.minutes == minutes) { wish.request.minutes = minutes }
                }
            }
        }
    }

    // MARK: More options

    /// The listener's top artists; one chosen earlier stays, so it can be
    /// unchosen.
    private var artistChoices: [ArtistRef] {
        var list = taste.profile.topArtists(6)
        if let chosen = wish.request.artist, !list.contains(where: { $0.id == chosen.id }) {
            list.insert(chosen, at: 0)
        }
        return list
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 20 * Metrics.scale) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showsOptions.toggle() }
            } label: {
                HStack(spacing: 6 * Metrics.scale) {
                    Text("Plus d'options")
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12 * Metrics.scale, weight: .bold))
                        .rotationEffect(.degrees(showsOptions ? 180 : 0))
                }
                .font(MonoFont.body.weight(.semibold))
                #if !os(tvOS)
                .foregroundStyle(Mono.foreground)
                #endif
                .contentShape(Rectangle())
            }
            #if os(tvOS)
            // Its focus colours the label (white on white otherwise).
            .monoSecondaryButtonStyle()
            #else
            .buttonStyle(.plain)
            #endif
            .accessibilityValue(showsOptions ? "Développé" : "Replié")
            .reachableFromRow()
            if showsOptions {
                let artists = artistChoices
                if !artists.isEmpty {
                    section("Autour d'un artiste") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96 * Metrics.scale), spacing: 12 * Metrics.scale,
                                                     alignment: .top)],
                                  spacing: 16 * Metrics.scale) {
                            ArtistBubble(artist: ArtistSummary(id: "", name: "Aucun"), picked: wish.request.artist == nil,
                                         placeholderSymbol: "circle.slash", fillsColumn: true) {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { wish.request.artist = nil }
                            }
                            ForEach(artists) { artist in
                                let picked = wish.request.artist?.id == artist.id
                                ArtistBubble(artist: ArtistSummary(id: artist.id, name: artist.name, avatarURL: pictures[artist.id]),
                                             picked: picked, fillsColumn: true) {
                                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                        wish.request.artist = picked ? nil : artist
                                    }
                                }
                            }
                        }
                        #if os(tvOS)
                        // The focus ring clear of the title above.
                        .padding(.top, 10)
                        .focusSection()
                        #endif
                    }
                }
                #if os(tvOS)
                // A switch on Apple TV is a full-width plate saying « Off »:
                // a pill like the other choices, a check when it is on.
                let noExplicit = wish.request.noExplicit
                pill("Sans titres explicites", symbol: noExplicit ? "checkmark" : nil, selected: noExplicit) {
                    wish.request.noExplicit.toggle()
                }
                #else
                Toggle("Sans titres explicites", isOn: $wish.request.noExplicit)
                    .font(MonoFont.body)
                    .foregroundStyle(Mono.foreground)
                #endif
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        #if os(tvOS)
        // Side by side on Apple TV: « Je cherche des titres… » never pushes
        // the buttons, and the focus on them, down off the screen.
        HStack(spacing: 40) {
            footerButtons
            status.frame(maxWidth: .infinity, alignment: .leading)
        }
        .reachableFromRow()
        .animation(.easeInOut(duration: 0.2), value: wish.creating)
        .animation(.easeInOut(duration: 0.2), value: wish.failure)
        #else
        VStack(spacing: 12 * Metrics.scale) {
            status
            footerButtons
        }
        .animation(.easeInOut(duration: 0.2), value: wish.creating)
        .animation(.easeInOut(duration: 0.2), value: wish.failure)
        #endif
    }

    @ViewBuilder
    private var status: some View {
        if wish.creating {
            HStack(spacing: 8 * Metrics.scale) {
                ProgressView().controlSize(.small)
                Text("Je cherche des titres…")
            }
            .font(MonoFont.secondary)
            .foregroundStyle(Mono.mutedForeground)
            .transition(.opacity)
        } else if let failure = wish.failure {
            VStack(spacing: 8 * Metrics.scale) {
                Label(failure.message, systemImage: failure.symbol)
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if failure == .network {
                    Button("Réessayer") { wish.create() }
                        .monoSecondaryButtonStyle()
                }
            }
            .transition(.opacity)
        }
    }

    private var footerButtons: some View {
        #if os(tvOS)
        // Room for the focused button to grow without covering its neighbour.
        let spacing: CGFloat = 40
        #else
        let spacing = 10 * Metrics.scale
        #endif
        return HStack(spacing: spacing) {
            Button("Réinitialiser") {
                withAnimation(.easeOut(duration: 0.15)) { wish.reset() }
            }
            .monoSecondaryButtonStyle()
            #if !os(tvOS)
            // On Apple TV a button disabled under the focus throws the focus
            // elsewhere: it stays, and does nothing with nothing to reset.
            .disabled(wish.request == MixRequest())
            #endif
            // Always enabled: a new tap starts again from the choices as they are.
            Button { wish.create() } label: {
                Label("Créer le mix", systemImage: "wand.and.stars")
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1)
                    #if !os(tvOS)
                    .frame(maxWidth: .infinity)
                    #endif
            }
            .buttonStyle(MonoPrimaryButtonStyle())
        }
        .monoActionRow()
    }

    // MARK: Loading

    /// The pictures Home already has, then the catalog's, one artist at a time.
    private func loadPictures() async {
        let followed = Dictionary(library.library.followedArtists.compactMap { f in f.item.avatarURL.map { (f.item.id, $0) } }) { a, _ in a }
        for artist in artistChoices where pictures[artist.id] == nil {
            if let url = home.avatars[artist.id] ?? followed[artist.id] {
                pictures[artist.id] = url
            } else if let url = try? await Catalog.shared.artistSummary(id: artist.id)?.avatarURL {
                pictures[artist.id] = url
            }
            if Task.isCancelled { return }
        }
    }
}

#if os(iOS)
/// An opaque bar, the choices scrolled up not showing through it. Not on
/// iOS 26: they fade out under its bar, and the opaque one cut them flat.
private struct OpaqueBar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            content
                .toolbarBackground(Mono.background, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        }
    }
}
#endif
