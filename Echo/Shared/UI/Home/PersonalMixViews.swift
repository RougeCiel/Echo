import EchoKit
import SwiftUI

/// Opens a « Faits pour vous » mix's page.
enum MixRoute: Hashable {
    case personal(PersonalMix.Kind)
}

extension PersonalMix.Kind {
    /// Each mix keeps its colour whatever its first track, so it is told at a
    /// glance; deep enough for white type.
    var color: Color {
        switch self {
        case .onRepeat: return Color(red: 0.93, green: 0.45, blue: 0.10)   // orange
        case .favorites: return Color(red: 0.88, green: 0.25, blue: 0.55)  // pink
        case .discover: return Color(red: 0.13, green: 0.42, blue: 0.86)   // blue
        case .energy: return Color(red: 0.82, green: 0.16, blue: 0.20)     // red
        case .chill: return Color(red: 0.07, green: 0.55, blue: 0.58)      // teal
        case .fresh: return Color(red: 0.16, green: 0.60, blue: 0.32)      // green
        }
    }

    /// The same symbols as the Control Center controls (`MixKind`).
    var symbol: String {
        switch self {
        case .onRepeat: return "repeat"
        case .favorites: return "star.fill"
        case .discover: return "sparkles"
        case .energy: return "bolt.fill"
        case .chill: return "leaf.fill"
        case .fresh: return "calendar.badge.plus"
        }
    }

    /// The page's footer.
    var renewal: String {
        self == .fresh || self == .favorites ? "Renouvelé chaque jour" : "Renouvelé chaque jour et au fil de vos écoutes"
    }
}

extension GeneratedMix.Note {
    /// Under a « J'ai envie de… » mix's sentence: why it is not quite what was asked.
    var text: String {
        switch self {
        case .widenedStyles: return "Peu de titres correspondaient : le mix s'ouvre à des styles proches."
        case .fewerNew: return "Peu de découvertes dans ce style : le mix contient plus de titres connus."
        case .fewerKnown: return "Peu de titres connus dans ce style : le mix contient plus de découvertes."
        case .shorter: return "Pas assez de titres pour cette demande : le mix est plus court."
        }
    }
}

/// What the cards and pages say about a mix.
enum MixText {
    /// « Avec A, B et C »: who the listener will hear most; the track count
    /// when no name stands out.
    static func lead(_ mix: GeneratedMix) -> String {
        let names = Array(mix.leadArtists.prefix(3))
        switch names.count {
        case 0: return Format.titles(mix.tracks.count)
        case 1: return "Avec \(names[0])"
        case 2: return "Avec \(names[0]) et \(names[1])"
        default: return "Avec \(names[0]), \(names[1]) et \(names[2])"
        }
    }

    /// « Mis à jour aujourd'hui », « … hier », « … le 11 déc. ».
    static func updated(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Mis à jour aujourd'hui" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Mis à jour hier"
        }
        return "Mis à jour le \(PlaylistNaming.day(date))"
    }

    /// « 30 titres · 1 h 52 min », and when it was made if asked.
    static func meta(_ mix: GeneratedMix, updated showsUpdate: Bool) -> String {
        [Format.titles(mix.tracks.count), Format.totalLength(mix.duration), showsUpdate ? updated(mix.generatedAt) : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

extension HomeMix {
    /// A « Faits pour vous » mix as a card: its first track's cover, in its colour.
    init(personal mix: GeneratedMix, kind: PersonalMix.Kind) {
        self.init(kind: .personal(kind), title: kind.title, subtitle: MixText.lead(mix),
                  artworkURL: mix.tracks.first?.artworkURL)
    }
}

/// The actions on a « Faits pour vous » mix, shared by its card and its page.
@MainActor
enum MixActions {
    /// « Renouveler le mix »: a new draw now (after the refresh running, if
    /// any), confirmed by a toast. Not tied to a view: leaving the page does
    /// not stop it.
    static func renew(_ kind: PersonalMix.Kind) {
        Task {
            switch await MixStore.shared.renew(kind) {
            case .renewed:
                ToastCenter.shared.show("Mix renouvelé", symbol: "checkmark")
            case .unchanged:
                // En boucle and Nouveautés often have nothing else to draw from.
                ToastCenter.shared.show("Mix déjà à jour", symbol: "checkmark")
            case .failed:
                ToastCenter.shared.show("Renouvellement impossible pour l'instant", symbol: "exclamationmark.arrow.circlepath")
            }
        }
    }

    /// « Renouveler le mix » is under way, or the mix is being made: asking
    /// again would only queue another.
    static func isRenewing(_ kind: PersonalMix.Kind, in store: MixStore) -> Bool {
        store.working.contains(kind) || store.renewing.contains(kind)
    }
}

// MARK: - Faits pour vous

/// An item of « Faits pour vous ».
enum ForYouItem: Identifiable {
    /// « J'ai envie de… », always first.
    case wish
    case mix(GeneratedMix)

    var id: String {
        switch self {
        case .wish: return "wish"
        case .mix(let mix): return "personal-\(mix.id)"
        }
    }
}

/// « Faits pour vous »: « J'ai envie de… », then the mixes Echo made for the
/// listener that hold enough tracks, always in the same order so each is
/// found where it was yesterday.
struct ForYouShelf: View {
    @State private var store = MixStore.shared
    @State private var naming: PlaylistNaming?

    private var items: [ForYouItem] {
        [.wish] + PersonalMix.Kind.allCases.compactMap { store.ready($0).map(ForYouItem.mix) }
    }

    var body: some View {
        Shelf(title: "Faits pour vous", items: items) { item in
            switch item {
            case .wish:
                MixWishTile()
            case .mix(let mix):
                if let kind = mix.kind { PersonalMixCard(kind: kind, mix: mix, naming: $naming) }
            }
        }
        .playlistNaming($naming)
    }
}

/// A mix made for the listener: opens its page; its menu plays, saves or
/// renews it.
private struct PersonalMixCard: View {
    let kind: PersonalMix.Kind
    let mix: GeneratedMix
    @Binding var naming: PlaylistNaming?
    @State private var store = MixStore.shared

    var body: some View {
        let card = HomeMix(personal: mix, kind: kind)
        NavigationLink(value: MixRoute.personal(kind)) {
            MixCardFace(mix: card, showsPlay: false)
        }
        .buttonStyle(MonoTileButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mix \(card.title). \(card.subtitle)")
        .accessibilityHint("Ouvre le mix")
        .accessibilityAction(named: "Lire") { MixStore.shared.play(mix) }
        .contextMenu {
            Button { MixStore.shared.play(mix) } label: { Label("Lire", systemImage: "play.fill") }
            Button { MixStore.shared.play(mix, shuffled: true) } label: { Label("Aléatoire", systemImage: "shuffle") }
            Button { naming = .mix(mix) } label: {
                Label("Enregistrer comme playlist", systemImage: "music.note.list")
            }
            DJPrepareMenuItem(source: .mix(mix.id), tracks: mix.tracks)
            Button { MixActions.renew(kind) } label: {
                Label("Renouveler le mix", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(MixActions.isRenewing(kind, in: store))
        }
    }
}

/// « J'ai envie de… »: opens the sheet that makes a mix to order.
private struct MixWishTile: View {
    var body: some View {
        Button { MixWish.shared.open() } label: {
            VStack(alignment: .leading, spacing: 3 * Metrics.scale) {
                MixCover(title: "J'ai envie de…", artworkURL: nil, base: { _ in MixWish.color },
                         symbol: "wand.and.stars", eyebrow: nil, showsPlay: false)
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
                    .padding(.bottom, 7 * Metrics.scale)
                Text("Un mix sur mesure")
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
                    .lineLimit(2, reservesSpace: true)
            }
            .frame(width: HomeMetrics.largePoster, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(MonoTileButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("J'ai envie de…, un mix sur mesure")
    }
}

// MARK: - Mix page

/// A mix's page: a « Faits pour vous » mix, or the result of « J'ai envie
/// de… » (pushed in its sheet). Its cover, what it is, Lire (in the mix's
/// order: its energy curve), Aléatoire, Enregistrer as a playlist; then its
/// tracks, each to play from or to take out.
struct MixView: View {
    enum Content: Hashable {
        case personal(PersonalMix.Kind)
        /// `MixStore.lastWish`.
        case wish
    }

    let content: Content

    @State private var store = MixStore.shared
    @State private var home = HomeModel.shared
    @State private var library = LibraryStore.shared
    @State private var wish = MixWish.shared
    @State private var naming: PlaylistNaming?
    /// The page's own refresh is running: a mix not made yet shows a spinner.
    @State private var refreshing = true
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }
    /// A phone on its side: too low for a cover above the text.
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var headerShape: TrackPageHeaderShape { TrackPageHeaderShape(compactWidth: compact, compactHeight: verticalSizeClass == .compact) }
    #elseif os(macOS)
    private let compact = false
    /// The result of « J'ai envie de… » sits in a sheet, too narrow for both.
    private var headerShape: TrackPageHeaderShape { content == .wish ? .stacked : .beside }
    #else
    private let compact = false
    private let headerShape = TrackPageHeaderShape.stacked
    #endif

    private var kind: PersonalMix.Kind? {
        if case .personal(let k) = content { return k }
        return nil
    }

    /// Live from the store: a removal or a new draw shows at once.
    private var mix: GeneratedMix? {
        switch content {
        case .personal(let k): return store.mix(k)
        case .wish: return store.wish
        }
    }

    private var color: Color { kind?.color ?? MixWish.color }

    private var title: String { kind?.title ?? mix?.title ?? "J'ai envie de…" }

    var body: some View {
        Group {
            if let mix {
                page(mix)
                    #if os(iOS)
                    // The bar's title once the header's is gone, as on playlists.
                    .modifier(ScrollRevealedTitle(title: title, after: headerShape.titleScroll(cover: Metrics.headerArtwork * 0.8)))
                    #endif
            } else {
                unavailable
                    #if os(iOS)
                    .navigationTitle(title)
                    #endif
            }
        }
        .background { PageWash(color: color) }
        #if !os(iOS)
        .monoNavigationTitle(title)
        #endif
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(macOS)
        .toolbar {
            if content == .wish {
                ToolbarItem(placement: .cancellationAction) {
                    // Before macOS 26, a sheet has no bar to go back with.
                    if #available(macOS 26.0, *) {
                        Button("Fermer") { wish.close() }
                    } else {
                        Button("Retour") { wish.showsResult = false }
                    }
                }
            }
        }
        #endif
        #if os(tvOS)
        // BACK from a « J'ai envie de… » result goes back to the choices,
        // not out of the cover.
        .onExitCommand(perform: content == .wish ? { wish.showsResult = false } : nil)
        #endif
        .playlistNaming($naming) { _ in
            if content == .wish { wish.markSaved(store.lastWish) }
        }
        .task(id: content) {
            // Pushing this page stopped Home's refresh: carry on from here,
            // so a mix being made gets done (nothing happens when up to date).
            guard content != .wish else { return }
            refreshing = true
            await store.refresh()
            refreshing = false
        }
    }

    // MARK: Page

    @ViewBuilder
    private func page(_ mix: GeneratedMix) -> some View {
        #if os(tvOS)
        // In a List the rows kept the system's own focus plate, and one
        // stayed lit after the focus left.
        scrollPage(mix)
        #elseif os(macOS)
        // In a sheet, the Mac's List left a blank strip and a line under the bar.
        if content == .wish { scrollPage(mix) } else { listPage(mix) }
        #else
        listPage(mix)
        #endif
    }

    #if !os(iOS)
    /// A ScrollView, as on the album pages.
    private func scrollPage(_ mix: GeneratedMix) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2 * Metrics.scale) {
                header(mix)
                    .padding(.bottom, 20 * Metrics.scale)
                ForEach(Array(mix.tracks.enumerated()), id: \.element.id) { i, track in
                    let removal = TrackRemoval(title: removalTitle) { remove(track) }
                    Button { store.play(mix, startAt: i) } label: { TrackRow(track: track, removal: removal) }
                        .buttonStyle(MonoRowButtonStyle())
                        // The covers under the header's text.
                        .padding(.horizontal, -12 * Metrics.scale)
                        .trackMenu(track, removal: removal)
                }
            }
            .padding(.horizontal, Metrics.pagePadding)
            .padding(.vertical, 16 * Metrics.scale)
        }
        .scrollIndicators(.hidden)
    }
    #endif

    #if !os(tvOS)
    private func listPage(_ mix: GeneratedMix) -> some View {
        List {
            Section { header(mix).trackPageHeaderRow() }
            #if os(iOS)
            Section {
                trackRows(mix)
                // A row, not the section's footer: in a plain list that one
                // stays stuck to the bottom of the screen.
                if kind != nil {
                    renewalNote
                        .padding(.horizontal, 12)
                        .trackPageRow(vertical: 6)
                }
            }
            #else
            Section { trackRows(mix) } footer: { renewalNote.libraryHeaderInsets() }
            #endif
        }
        .trackPageList()
        .scrollContentBackground(.hidden)
    }

    private func trackRows(_ mix: GeneratedMix) -> some View {
        ForEach(Array(mix.tracks.enumerated()), id: \.element.id) { i, track in
            Button { store.play(mix, startAt: i) } label: {
                TrackRow(track: track, removal: TrackRemoval(title: removalTitle) { remove(track) })
            }
            .buttonStyle(.plain)
            .swipeActions {
                Button(role: .destructive) { remove(track) } label: {
                    Label(removalTitle, systemImage: "minus.circle")
                }
                // The app's tint, white, hid the symbol.
                .tint(.red)
            }
            .trackPageRow()
        }
    }

    @ViewBuilder
    private var renewalNote: some View {
        if let kind {
            Text(kind.renewal)
                .font(MonoFont.caption)
                .foregroundStyle(Mono.mutedForeground)
                .padding(.top, 6 * Metrics.scale)
        }
    }
    #endif

    private var removalTitle: String { kind == nil ? "Retirer" : "Retirer du mix" }

    /// « Retirer du mix » keeps the song out of the next ones for 30 days;
    /// « Retirer » touches this result only.
    private func remove(_ track: Track) {
        withAnimation {
            if let kind { store.remove(track, from: kind) } else { store.removeFromWish(track) }
        }
    }

    // MARK: Header

    /// The cover, then the text and the buttons: under it on a phone, beside
    /// it where the page is wide or low, as on playlists.
    private func header(_ mix: GeneratedMix) -> some View {
        headerShape.layout {
            MixCover(title: kind?.title ?? mix.title, artworkURL: mix.tracks.first?.artworkURL,
                     side: headerShape.coverSide(Metrics.headerArtwork * 0.8), base: { _ in color },
                     symbol: kind?.symbol ?? "wand.and.stars", showsPlay: false)
                .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                .frame(maxWidth: headerShape == .stacked ? .infinity : nil)
                .accessibilityHidden(true)
            headerInfo(mix)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 8)
        // The first cover of the list is not one with the header's.
        #if os(iOS)
        .padding(.bottom, 20)
        #else
        .padding(.bottom, 8)
        #endif
    }

    private func headerInfo(_ mix: GeneratedMix) -> some View {
        VStack(alignment: .leading, spacing: 14 * Metrics.scale) {
            VStack(alignment: .leading, spacing: 6 * Metrics.scale) {
                Text(kind == nil ? "MIX SUR MESURE" : "MIX")
                    .font(MonoFont.eyebrow)
                    .tracking(1)
                    .foregroundStyle(Mono.foreground.opacity(0.85))
                Text(mix.title)
                    .font(Format.heroFont(for: mix.title))
                    .foregroundStyle(Mono.foreground)
                    .lineLimit(2)
                    .minimumScaleFactor(0.5)
                Text(description(mix))
                    .font(MonoFont.body)
                    .foregroundStyle(Mono.foreground.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if kind == nil, !mix.notes.isEmpty {
                VStack(alignment: .leading, spacing: 6 * Metrics.scale) {
                    ForEach(mix.notes, id: \.self) { note in
                        Label(note.text, systemImage: "info.circle")
                            .font(MonoFont.secondary)
                            .foregroundStyle(Mono.mutedForeground)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack(spacing: 8 * Metrics.scale) {
                Text(MixText.meta(mix, updated: kind != nil))
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
                if let kind, store.working.contains(kind) {
                    ProgressView().controlSize(.small)
                }
            }
            #if os(tvOS)
            // Under the last track (the List's footer elsewhere) it could
            // never be scrolled to.
            if let kind {
                Text(kind.renewal)
                    .font(MonoFont.caption)
                    .foregroundStyle(Mono.mutedForeground)
            }
            #endif
            DJPrepareStatus(source: .mix(mix.id), tracks: mix.tracks)
            if let kind {
                personalActions(mix, kind: kind)
            } else {
                wishActions(mix)
                if let failure = wish.regenerateFailure {
                    Label(failure.message, systemImage: failure.symbol)
                        .font(MonoFont.secondary)
                        .foregroundStyle(Mono.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func description(_ mix: GeneratedMix) -> String {
        if let kind { return kind.blurb }
        let names = Dictionary(home.genres.map { ($0.id, $0.name) }) { a, _ in a }
        return mix.request?.summary { names[$0] ?? SubStyle.of($0)?.name } ?? ""
    }

    @ViewBuilder
    private func personalActions(_ mix: GeneratedMix, kind: PersonalMix.Kind) -> some View {
        #if os(tvOS)
        ViewThatFits(in: .horizontal) {
            personalRow(mix, kind: kind, iconOnly: false, savesInMenu: false)
            personalRow(mix, kind: kind, iconOnly: false, savesInMenu: true)
        }
        #else
        // Each at its full width, or the row measured would be a clipped one.
        ViewThatFits(in: .horizontal) {
            if !compact {
                personalRow(mix, kind: kind, iconOnly: false, savesInMenu: false).fixedSize(horizontal: true, vertical: false)
            }
            personalRow(mix, kind: kind, iconOnly: true, savesInMenu: false).fixedSize(horizontal: true, vertical: false)
            // A narrow phone has no room for every button: « Enregistrer » moves into « … ».
            personalRow(mix, kind: kind, iconOnly: true, savesInMenu: true).fixedSize(horizontal: true, vertical: false)
            // Large text: the row pushed the page wider than the screen.
            VStack(alignment: .leading, spacing: 10) {
                personalPlay(mix)
                HStack(spacing: 10) { personalSecondary(mix, kind: kind, iconOnly: true, savesInMenu: true) }
                    .monoActionRow()
            }
        }
        .buttonStyle(.borderless)
        #endif
    }

    private func personalRow(_ mix: GeneratedMix, kind: PersonalMix.Kind, iconOnly: Bool, savesInMenu: Bool) -> some View {
        HStack(spacing: 10 * Metrics.scale) {
            personalPlay(mix)
            personalSecondary(mix, kind: kind, iconOnly: iconOnly, savesInMenu: savesInMenu)
        }
        .monoActionRow()
        .buttonStyle(.borderless)
    }

    private func personalPlay(_ mix: GeneratedMix) -> some View {
        playButton { store.play(mix) }
            .disabled(mix.tracks.isEmpty)
            // For its order the next time (`MixStore.reflow`).
            .learnsTempos(of: mix.tracks)
    }

    @ViewBuilder
    private func personalSecondary(_ mix: GeneratedMix, kind: PersonalMix.Kind, iconOnly: Bool, savesInMenu: Bool) -> some View {
        shuffleButton(iconOnly: iconOnly) { store.play(mix, shuffled: true) }
            .disabled(mix.tracks.count < 2)
        if !savesInMenu {
            Button { naming = .mix(mix) } label: {
                Label("Enregistrer", systemImage: "music.note.list").labelStyle(CompactLabelStyle(iconOnly: iconOnly))
            }
            .monoSecondaryButtonStyle()
            .disabled(mix.tracks.isEmpty)
            .monoIconLabel("Enregistrer comme playlist")
        }
        TracksDownloadButton(tracks: mix.tracks, iconOnly: iconOnly)
        Menu {
            if savesInMenu {
                Button { naming = .mix(mix) } label: {
                    Label("Enregistrer comme playlist", systemImage: "music.note.list")
                }
                .disabled(mix.tracks.isEmpty)
                Divider()
            }
            QueueMenuItems(tracks: mix.tracks)
            DJPrepareMenuItem(source: .mix(mix.id), tracks: mix.tracks)
            Button { library.addToPlaylist(mix.tracks, name: PlaylistNaming.name(of: mix)) } label: {
                Label("Ajouter à une playlist", systemImage: "text.badge.plus")
            }
            .disabled(mix.tracks.isEmpty)
            Divider()
            Button { MixActions.renew(kind) } label: {
                Label("Renouveler le mix", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(MixActions.isRenewing(kind, in: store))
        } label: {
            MonoMoreLabel()
        }
        .monoMoreMenuStyle()
        .monoIconLabel("Plus")
    }

    @ViewBuilder
    private func wishActions(_ mix: GeneratedMix) -> some View {
        #if os(tvOS)
        wishRow(mix, iconOnly: false)
        #else
        ViewThatFits(in: .horizontal) {
            if !compact {
                wishRow(mix, iconOnly: false).fixedSize(horizontal: true, vertical: false)
            }
            wishRow(mix, iconOnly: true).fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 10) {
                wishPlay(mix)
                HStack(spacing: 10) { wishSecondary(mix, iconOnly: true) }
                    .monoActionRow()
            }
        }
        .buttonStyle(.borderless)
        #endif
    }

    private func wishRow(_ mix: GeneratedMix, iconOnly: Bool) -> some View {
        HStack(spacing: 10 * Metrics.scale) {
            wishPlay(mix)
            wishSecondary(mix, iconOnly: iconOnly)
        }
        .monoActionRow()
        .buttonStyle(.borderless)
    }

    /// Starting the mix is what the sheet was for: it closes.
    private func wishPlay(_ mix: GeneratedMix) -> some View {
        playButton { wish.play(mix) }
            .disabled(mix.tracks.isEmpty)
    }

    @ViewBuilder
    private func wishSecondary(_ mix: GeneratedMix, iconOnly: Bool) -> some View {
        let saved = wish.isSaved(mix)
        shuffleButton(iconOnly: iconOnly) { wish.play(mix, shuffled: true) }
            .disabled(mix.tracks.count < 2)
        Button { if !wish.regenerating { wish.regenerate() } } label: {
            // As wide while it works: the button after it jumped.
            Label("Régénérer", systemImage: "arrow.triangle.2.circlepath")
                .labelStyle(CompactLabelStyle(iconOnly: iconOnly))
                .opacity(wish.regenerating ? 0 : 1)
                .overlay { if wish.regenerating { ProgressView().controlSize(.small) } }
        }
        .monoSecondaryButtonStyle()
        #if !os(tvOS)
        // On Apple TV a button disabled under the focus throws the focus
        // elsewhere: these stay, and do nothing while busy or done.
        .disabled(wish.regenerating)
        #endif
        .monoIconLabel("Régénérer")
        Button { if !saved { naming = .mix(mix) } } label: {
            Label(saved ? "Enregistrée" : "Enregistrer", systemImage: saved ? "checkmark" : "music.note.list")
                .labelStyle(CompactLabelStyle(iconOnly: iconOnly))
        }
        .monoSecondaryButtonStyle()
        #if os(tvOS)
        .disabled(mix.tracks.isEmpty)
        #else
        .disabled(saved || mix.tracks.isEmpty)
        #endif
        .monoIconLabel(saved ? "Enregistrée" : "Enregistrer comme playlist")
    }

    private func playButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label("Lire", systemImage: "play.fill").labelStyle(CompactLabelStyle(iconOnly: false)).fixedSize()
        }
        .buttonStyle(MonoPrimaryButtonStyle())
    }

    private func shuffleButton(iconOnly: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label("Aléatoire", systemImage: "shuffle").labelStyle(CompactLabelStyle(iconOnly: iconOnly))
        }
        .monoSecondaryButtonStyle()
        .monoIconLabel("Aléatoire")
    }

    // MARK: Not ready

    /// A « Faits pour vous » mix with nothing to show: being made, the catalog
    /// out of reach, or too little heard yet.
    @ViewBuilder
    private var unavailable: some View {
        VStack(spacing: 14 * Metrics.scale) {
            if let kind {
                if store.working.contains(kind) || (refreshing && !store.tooFew.contains(kind) && !store.failed.contains(kind)) {
                    ProgressView().controlSize(.large)
                } else if store.failed.contains(kind) {
                    MonoMessage(symbol: "wifi.exclamationmark", title: "Mix indisponible pour l'instant")
                    Button("Réessayer") { Task { _ = await store.renew(kind) } }
                        .monoSecondaryButtonStyle()
                        .disabled(MixActions.isRenewing(kind, in: store))
                } else if kind == .fresh {
                    MonoMessage(symbol: kind.symbol, title: "Aucune nouveauté pour l'instant",
                                message: "Suivez des artistes pour recevoir leurs nouveautés.")
                } else {
                    MonoMessage(symbol: kind.symbol, title: "Pas encore assez d'écoutes",
                                message: "Écoutez encore un peu : ce mix se remplit avec vos écoutes.")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 60 * Metrics.scale)
    }
}
