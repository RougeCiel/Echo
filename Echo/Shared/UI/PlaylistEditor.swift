import EchoKit
import SwiftUI

/// What the playlist editor works on.
enum PlaylistEditorMode {
    /// A new playlist, maybe with tracks already (the queue, an album) and
    /// a suggested name.
    case create(tracks: [Track], name: String)
    /// A mix kept as a playlist (`MixStore.save`).
    case mix(GeneratedMix)
    /// Name and description of a playlist; its tracks stay on its page.
    case edit(Playlist)
}

/// « Nouvelle playlist » / « Modifier la playlist »: a live cover, the name,
/// a description and, when making one, its tracks (added from a search or
/// suggestions, `PlaylistTrackPicker`). Full screen on Apple TV.
struct PlaylistEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var store = LibraryStore.shared
    let mode: PlaylistEditorMode
    /// « Ou laissez Echo s'en charger » (J'ai envie de…, Importer): from the
    /// Bibliothèque only.
    var showsShortcuts = false
    var onCreate: ((UUID) -> Void)?
    @State private var draft: PlaylistDraft
    /// The draft as it opened (a suggested name, the queue's tracks…).
    private let initial: PlaylistDraft
    @State private var picking = false
    @State private var confirmAbandon = false
    @State private var savedCount = 0
    @FocusState private var nameFocused: Bool
    #if os(tvOS)
    @FocusState private var notesFocused: Bool
    #endif

    init(mode: PlaylistEditorMode, showsShortcuts: Bool = false, onCreate: ((UUID) -> Void)? = nil) {
        self.mode = mode
        self.showsShortcuts = showsShortcuts
        self.onCreate = onCreate
        let initial: PlaylistDraft = switch mode {
        case .create(let tracks, let name):
            PlaylistDraft(name: name, tracks: tracks)
        case .mix(let mix):
            PlaylistDraft(name: PlaylistNaming.name(of: mix), tracks: mix.tracks)
        case .edit(let playlist):
            PlaylistDraft(id: playlist.id, name: playlist.name, notes: playlist.notes ?? "", tracks: playlist.tracks)
        }
        self.initial = initial
        _draft = State(initialValue: initial)
    }

    private var isEdit: Bool { if case .edit = mode { return true } else { return false } }
    private var isCreate: Bool { if case .create = mode { return true } else { return false } }
    private var title: String { isEdit ? "Modifier la playlist" : "Nouvelle playlist" }
    private var confirmTitle: String { isEdit ? "Enregistrer" : "Créer" }
    private var defaultName: String {
        if case .edit(let p) = mode { return p.name }
        return store.library.defaultPlaylistName
    }
    /// Leaving would lose what was typed or picked since it opened.
    private var asksBeforeLeaving: Bool { draft != initial }

    var body: some View {
        NavigationStack {
            ScrollView {
                EditorStack(spacing: 24 * Metrics.scale) {
                    #if os(macOS)
                    // macOS 26 writes the title in the sheet's own bar.
                    if #unavailable(macOS 26.0) {
                        Text(title)
                            .font(MonoFont.pageTitle)
                            .foregroundStyle(Mono.foreground)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    #elseif os(tvOS)
                    // On the page: the bar's title floats, and the cover
                    // scrolled under it.
                    Text(title)
                        .font(MonoFont.pageTitle)
                        .foregroundStyle(Mono.foreground)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    #endif
                    cover
                    fields
                    #if os(tvOS)
                    // Above the tracks: under them all, « Créer » was out of
                    // the focus's reach.
                    tvActions
                    #endif
                    if !isEdit { tracksBlock }
                    if showsShortcuts && isCreate && draft.tracks.isEmpty { shortcuts }
                }
                .frame(maxWidth: 560 * Metrics.scale)
                .padding(.horizontal, Metrics.pagePadding)
                .padding(.vertical, 20 * Metrics.scale)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            #if os(iOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
            #if os(tvOS)
            // Menu asks too, like « Annuler ».
            .onExitCommand { cancel() }
            #endif
            .background(Mono.background.ignoresSafeArea())
            #if os(iOS)
            // The whole of it does not fit between « Annuler » and « Enregistrer ».
            .navigationTitle(isEdit ? "Modifier" : title)
            .navigationBarTitleDisplayMode(.inline)
            #elseif os(macOS)
            .navigationTitle(title)
            #endif
            #if !os(tvOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { cancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle) { commit() }.fontWeight(.semibold)
                }
            }
            #endif
            .navigationDestination(isPresented: $picking) {
                PlaylistTrackPicker(draft: $draft, defaultName: defaultName) { picking = false }
            }
            .confirmationDialog(isEdit ? "Abandonner les modifications ?" : "Abandonner cette playlist ?",
                                isPresented: $confirmAbandon, titleVisibility: .visible) {
                Button("Abandonner", role: .destructive) { dismiss() }
                Button("Continuer", role: .cancel) {}
            } message: {
                Text(isEdit ? "Le nom et la description resteront inchangés." : "Son nom et ses titres ne seront pas gardés.")
            }
            .task {
                // A playlist to name: the keyboard comes up at once.
                #if !os(tvOS)
                guard isCreate, draft.name.isEmpty, draft.tracks.isEmpty else { return }
                try? await Task.sleep(for: .milliseconds(450))
                nameFocused = true
                #endif
            }
        }
        .preferredColorScheme(.dark)
        #if !os(tvOS)
        // Not on Apple TV: white on the white focus of a dialog's button.
        .tint(Mono.foreground)
        #endif
        #if os(macOS)
        // Within the smallest window (560 pt high); its content scrolls.
        .frame(minWidth: 480, idealWidth: 520, minHeight: 480, idealHeight: 640)
        #endif
        #if os(iOS)
        .interactiveDismissDisabled(asksBeforeLeaving)
        .sensoryFeedback(.success, trigger: savedCount)
        #endif
    }

    // MARK: Pieces

    private var cover: some View {
        let coverURL: URL? = if case .edit(let p) = mode { p.coverURL } else { nil }
        return PlaylistCover(coverURL: coverURL, artworkURLs: draft.artworkURLs, seed: draft.id,
                             name: draft.displayName(default: defaultName), cornerRadius: HomeMetrics.posterRadius)
            .frame(width: Metrics.headerArtwork * 0.75, height: Metrics.headerArtwork * 0.75)
            .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
            .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.8), value: draft.artworkURLs)
    }

    /// The system's own placeholder grey barely showed, on the page as on the
    /// white plate of a focused field (Apple TV).
    private func prompt(_ text: String, focused: Bool = false) -> Text {
        #if os(tvOS)
        Text(text).foregroundStyle(focused ? Mono.primaryForeground.opacity(0.55) : Mono.mutedForeground)
        #else
        Text(text).foregroundStyle(Mono.mutedForeground)
        #endif
    }

    private var notesPrompt: Text {
        #if os(tvOS)
        // Drawn over the field instead: crossed quickly by the focus, the
        // field went back to the system's grey.
        Text(verbatim: " ")
        #else
        prompt("Ajouter une description")
        #endif
    }

    private var fields: some View {
        VStack(spacing: 12 * Metrics.scale) {
            TextField(defaultName, text: $draft.name, prompt: prompt(defaultName, focused: nameFocused))
                .font(MonoFont.sectionTitle)
                #if os(tvOS)
                // Dark on the white plate of the focused field.
                .foregroundStyle(nameFocused ? Mono.primaryForeground : Mono.foreground)
                #else
                .foregroundStyle(Mono.foreground)
                #endif
                .multilineTextAlignment(.center)
                .focused($nameFocused)
                .submitLabel(.done)
                .onSubmit { nameFocused = false }
                #if !os(tvOS)
                .textFieldStyle(.plain)
                .padding(.vertical, 8 * Metrics.scale)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(nameFocused ? Mono.mutedForeground : Mono.border).frame(height: 1)
                }
                #endif
                .accessibilityLabel("Nom de la playlist")
            TextField("Ajouter une description", text: $draft.notes, prompt: notesPrompt, axis: .vertical)
                .font(MonoFont.secondary)
                #if os(tvOS)
                .focused($notesFocused)
                .foregroundStyle(notesFocused ? Mono.primaryForeground.opacity(0.7) : Mono.mutedForeground)
                .overlay {
                    if draft.notes.isEmpty {
                        prompt("Ajouter une description", focused: notesFocused)
                            .font(MonoFont.secondary)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                #else
                // Lighter than its placeholder.
                .foregroundStyle(Mono.foreground.opacity(0.85))
                #endif
                .multilineTextAlignment(.center)
                .lineLimit(1...3)
                #if !os(tvOS)
                .textFieldStyle(.plain)
                #endif
                .accessibilityLabel("Description")
        }
    }

    private var tracksBlock: some View {
        EditorStack(alignment: .leading, spacing: 6 * Metrics.scale) {
            Button {
                // Not focused again on the way back: the keyboard hid the tracks added.
                nameFocused = false
                picking = true
            } label: {
                HStack(spacing: 12 * Metrics.scale) {
                    Image(systemName: "plus")
                        .font(.system(size: 18 * Metrics.scale, weight: .semibold))
                        // White on its square, which stays dark in focus.
                        .foregroundStyle(Mono.foreground)
                        .frame(width: Metrics.rowArtwork, height: Metrics.rowArtwork)
                        .background(RoundedRectangle(cornerRadius: Mono.radiusSmall, style: .continuous).fill(Mono.secondary))
                    Text("Ajouter des titres")
                        .font(MonoFont.body)
                        .monoLinkForeground(Mono.foreground)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(MonoFont.caption)
                        .monoLinkForeground(Mono.mutedForeground)
                }
                .padding(.horizontal, 12 * Metrics.scale)
                .padding(.vertical, 8 * Metrics.scale)
                .contentShape(Rectangle())
            }
            .buttonStyle(MonoRowButtonStyle())
            if !draft.tracks.isEmpty {
                Text([Format.titles(draft.tracks.count), Format.totalLength(draft.duration)].compactMap { $0 }.joined(separator: " · "))
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
                    .padding(.horizontal, 12 * Metrics.scale)
                    .padding(.top, 8 * Metrics.scale)
                // Keyed by track (and copy), so the row removed is the one that leaves.
                ForEach(TrackKeys.keyed(draft.tracks), id: \.key) { row in
                    DraftTrackRow(track: row.track) {
                        withAnimation(reduceMotion ? nil : .snappy) { draft.remove(at: row.index) }
                    }
                }
            }
        }
        .padding(.horizontal, -12 * Metrics.scale)
    }

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 10 * Metrics.scale) {
            Text("Ou laissez Echo s'en charger")
                .font(MonoFont.eyebrow)
                .textCase(.uppercase)
                .tracking(0.8)
                .foregroundStyle(Mono.mutedForeground)
            HStack(alignment: .top, spacing: 12 * Metrics.scale) {
                shortcut("wand.and.stars", "J'ai envie de…", "Un mix sur mesure") {
                    dismiss()
                    // Once this sheet is gone: one sheet at a time.
                    Task {
                        try? await Task.sleep(for: .milliseconds(500))
                        MixWish.shared.open()
                    }
                }
                #if !os(tvOS)
                shortcut("square.and.arrow.down", "Importer", "Spotify, Apple Music, YouTube…") {
                    dismiss()
                    Task {
                        try? await Task.sleep(for: .milliseconds(500))
                        LibraryStore.shared.requestsImport = true
                    }
                }
                #endif
            }
            // Both cards as tall as the taller one.
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func shortcut(_ symbol: String, _ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4 * Metrics.scale) {
                Image(systemName: symbol)
                    .font(.system(size: 20 * Metrics.scale, weight: .semibold))
                    .foregroundStyle(Mono.foreground)
                    #if !os(tvOS)
                    // The two symbols differ in height; the titles line up.
                    .frame(height: 24)
                    #endif
                    .padding(.bottom, 6 * Metrics.scale)
                Text(title)
                    .font(MonoFont.body.weight(.semibold))
                    .foregroundStyle(Mono.foreground)
                    .lineLimit(1)
                Text(detail)
                    .font(MonoFont.caption)
                    .foregroundStyle(Mono.mutedForeground)
                    .lineLimit(2)
            }
            .padding(14 * Metrics.scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .glassPanel(cornerRadius: HomeMetrics.posterRadius)
            .modifier(FocusRing())
        }
        .buttonStyle(MonoTileButtonStyle(focusScale: 1.04))
    }

    #if os(tvOS)
    private var tvActions: some View {
        HStack(spacing: 20) {
            Button(confirmTitle) { commit() }
                .buttonStyle(MonoPrimaryButtonStyle())
            Button("Annuler") { cancel() }
                .monoSecondaryButtonStyle()
        }
        .padding(.top, 10)
        // Reached from the whole width: the « − » of the tracks are at its end.
        .frame(maxWidth: .infinity)
        .focusSection()
    }
    #endif

    // MARK: Actions

    private func cancel() {
        if asksBeforeLeaving { confirmAbandon = true } else { dismiss() }
    }

    private func commit() {
        switch mode {
        case .create:
            var made: Playlist?
            // The draft's id: the cover keeps the colour shown here.
            store.update { made = $0.createPlaylist(id: draft.id, named: draft.name, notes: draft.notes, tracks: draft.tracks) }
            guard let made else { return }
            savedCount += 1
            ToastCenter.shared.show("Playlist « \(made.name) » créée", symbol: "checkmark")
            dismiss()
            onCreate?(made.id)
        case .mix(let mix):
            let made = MixStore.shared.save(mix, id: draft.id, named: draft.displayName(default: PlaylistNaming.name(of: mix)),
                                            notes: draft.notes, tracks: draft.tracks)
            savedCount += 1
            dismiss()
            if let made { onCreate?(made.id) }
        case .edit(let playlist):
            guard draft != initial else { dismiss(); return }
            store.update { $0.editPlaylist(playlist.id, name: draft.name, notes: draft.notes) }
            savedCount += 1
            ToastCenter.shared.show("Playlist mise à jour", symbol: "checkmark")
            dismiss()
        }
    }
}

/// The editor's stacks: lazy, so a queue of thousands opens at once with only
/// the rows on screen built. Plain on Apple TV, as before (focus).
#if os(tvOS)
private typealias EditorStack<Content: View> = VStack<Content>
#else
private typealias EditorStack<Content: View> = LazyVStack<Content>
#endif

/// A track chosen for the new playlist, with a button to take it out.
private struct DraftTrackRow: View {
    let track: Track
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 12 * Metrics.scale) {
            ArtworkView(url: track.artworkURL, cornerRadius: Mono.radiusSmall)
                .frame(width: Metrics.rowArtwork, height: Metrics.rowArtwork)
            VStack(alignment: .leading, spacing: 2 * Metrics.scale) {
                Text(track.title)
                    .font(MonoFont.body)
                    .foregroundStyle(Mono.foreground)
                    .lineLimit(1)
                Text(track.artistLine)
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(action: remove) {
                Image(systemName: "minus.circle.fill")
                    .font(.system(size: 20 * Metrics.scale))
                    .symbolRenderingMode(.hierarchical)
                    #if !os(tvOS)
                    .foregroundStyle(Mono.mutedForeground)
                    #endif
            }
            #if os(tvOS)
            // Its colours: dark on the white disc of the focus.
            .buttonStyle(MonoIconButtonStyle())
            #else
            .buttonStyle(.plain)
            #endif
            .monoIconLabel("Retirer « \(track.title) »")
        }
        .padding(.horizontal, 12 * Metrics.scale)
        .padding(.vertical, 6 * Metrics.scale)
        .transition(.opacity.combined(with: .move(edge: .trailing)))
    }
}

// MARK: - Adding tracks

/// Picking tracks for a playlist: the catalog and the library searched
/// together, or suggestions (Pour vous, Récents, Aimés). A tap adds or
/// removes a track, never plays it. `locked`: ids already in the playlist
/// (shown ticked, not offered again).
struct PlaylistTrackPicker: View {
    @Binding var draft: PlaylistDraft
    var locked: Set<String> = []
    /// The name the cover shows while none is typed (« Playlist 3 »).
    var defaultName = ""
    /// « Terminé ».
    let done: () -> Void

    enum Suggestion: String, CaseIterable, Identifiable {
        case forYou = "Pour vous", recent = "Récents", liked = "Aimés"
        var id: Self { self }
    }

    @State private var store = LibraryStore.shared
    @SearchText private var query
    @State private var catalogTracks: [Track] = []
    @State private var searchedQuery: String?
    @State private var searching = false
    @State private var failed = false
    @State private var suggestion: Suggestion = TasteStore.shared.profile.topArtists(1).isEmpty ? .recent : .forYou
    /// nil while loading.
    @State private var forYou: [Track]?
    /// The library's matches for the query, searched off the main thread
    /// when it changes, not on each tap that adds a track.
    @State private var mine: [Track] = []

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }
    private var isSearching: Bool { !trimmedQuery.isEmpty }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14 * Metrics.scale) {
                #if os(tvOS)
                tvHeader
                #endif
                if isSearching { results } else { suggestions }
            }
            .padding(.vertical, 12 * Metrics.scale)
        }
        .scrollIndicators(.hidden)
        .background(Mono.background.ignoresSafeArea())
        .navigationTitle("Ajouter des titres")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Titres, artistes, albums")
        .sensoryFeedback(.selection, trigger: draft.tracks.count)
        #else
        .searchable(text: $query, prompt: "Titres, artistes, albums")
        #endif
        #if !os(tvOS)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        #endif
        .task(id: trimmedQuery) { await search() }
        .task(id: trimmedQuery) { await searchLibrary() }
        .task { await loadForYou() }
    }

    // MARK: Suggestions

    private var availableSuggestions: [Suggestion] {
        Suggestion.allCases.filter { $0 != .forYou || forYou?.isEmpty != true }
    }

    @ViewBuilder
    private var suggestions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8 * Metrics.scale) {
                ForEach(availableSuggestions) { s in
                    Button(s.rawValue) { withAnimation(.easeInOut(duration: 0.2)) { suggestion = s } }
                        .buttonStyle(MonoPillButtonStyle(selected: suggestion == s))
                        .accessibilityAddTraits(suggestion == s ? .isSelected : [])
                }
            }
            .padding(.horizontal, Metrics.pagePadding)
            .padding(.vertical, 6 * Metrics.scale)
        }
        #if os(tvOS)
        .scrollClipDisabled()
        #endif
        switch suggestion {
        case .forYou:
            if let forYou {
                rows(forYou)
            } else {
                LoadingRows()
            }
        case .recent:
            let recent = store.library.recentTracks(limit: 40)
            if recent.isEmpty {
                MonoMessage(symbol: "clock", title: "Rien écouté pour l'instant",
                            message: "Cherchez un titre, un artiste ou un album ci-dessus.")
            } else {
                rows(recent)
            }
        case .liked:
            let liked = store.library.likedTracks.map(\.item)
            if liked.isEmpty {
                MonoMessage(symbol: "heart", title: "Aucun titre aimé",
                            message: "Cherchez un titre, un artiste ou un album ci-dessus.")
            } else {
                rows(liked)
            }
        }
    }

    /// Radios of the favourite artists and songs to rediscover, taken in
    /// turn. Offline or with no taste yet: nothing, and the pill goes.
    private func loadForYou() async {
        guard forYou == nil else { return }
        let library = store.library
        let seeds = TasteStore.shared.profile.topArtists(3)
        var lists: [[Track]] = []
        await withTaskGroup(of: [Track].self) { group in
            for seed in seeds {
                group.addTask { Array(((try? await Catalog.shared.radio(artistId: seed.id)) ?? []).prefix(12)) }
            }
            for await list in group where !list.isEmpty { lists.append(list) }
        }
        lists.append(TasteEngine.rediscover(library, limit: 12))
        let merged = PlaylistSuggestions.merge(lists, excluding: locked, limit: 40)
        forYou = merged
        if merged.isEmpty && suggestion == .forYou { suggestion = .recent }
    }

    // MARK: Search

    @ViewBuilder
    private var results: some View {
        let mineIds = Set(mine.map(\.id))
        let catalog = catalogTracks.filter { !mineIds.contains($0.id) }
        if !mine.isEmpty {
            header("Dans votre bibliothèque")
            rows(mine)
        }
        if !catalog.isEmpty {
            header("Catalogue")
            rows(catalog)
        } else if searching || (searchedQuery != trimmedQuery && trimmedQuery.count >= 2) {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 30 * Metrics.scale)
        } else if failed {
            MonoMessage(symbol: "wifi.exclamationmark", title: "Catalogue indisponible",
                        message: mine.isEmpty ? "Vérifiez la connexion, ou cherchez dans vos titres." : nil)
        } else if mine.isEmpty && (searchedQuery == trimmedQuery || trimmedQuery.count < 2) {
            MonoMessage(symbol: "magnifyingglass", title: "Aucun résultat", message: "Rien ne correspond à « \(trimmedQuery) ».")
                .padding(.top, 30 * Metrics.scale)
        }
    }

    private func searchLibrary() async {
        let q = trimmedQuery
        guard !q.isEmpty else { mine = []; return }
        // A pass over the whole library: once typing pauses, not per letter.
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        let library = store.library
        let found = await Task.detached(priority: .userInitiated) {
            Array(LibrarySearch.search(q, in: library, limit: 5).tracks)
        }.value
        guard !Task.isCancelled else { return }
        mine = found
    }

    private func search() async {
        let q = trimmedQuery
        guard q.count >= 2 else {
            catalogTracks = []
            searchedQuery = nil
            failed = false
            // A cancelled search may have left it on.
            searching = false
            return
        }
        try? await Task.sleep(for: .milliseconds(300)) // debounce
        guard !Task.isCancelled else { return }
        searching = true
        do {
            let found = try await Catalog.shared.search(q)
            guard !Task.isCancelled else { return }
            catalogTracks = found.tracks
            failed = false
        } catch {
            guard !Task.isCancelled else { return }
            catalogTracks = []
            failed = true
        }
        searchedQuery = q
        searching = false
    }

    // MARK: Rows

    private func header(_ title: String) -> some View {
        SectionHeader(title)
            .padding(.horizontal, Metrics.pagePadding)
            .padding(.top, 6 * Metrics.scale)
    }

    private func rows(_ tracks: [Track]) -> some View {
        LazyVStack(spacing: 2 * Metrics.scale) {
            // Keyed by track: switching lists does not animate unrelated rows.
            ForEach(TrackKeys.unique(tracks), id: \.id) { track in
                let isLocked = locked.contains(track.id)
                let added = isLocked || draft.contains(track)
                Button {
                    withAnimation(.snappy) { _ = draft.toggle(track) }
                } label: {
                    PickerTrackRow(track: track, added: added, locked: isLocked)
                }
                .buttonStyle(MonoRowButtonStyle())
                .disabled(isLocked)
                .accessibilityLabel("\(track.title), \(track.primaryArtist)")
                .accessibilityValue(isLocked ? "Déjà dans la playlist" : (added ? "Ajouté" : "Non ajouté"))
            }
        }
        .padding(.horizontal, Metrics.pagePadding - 12 * Metrics.scale)
    }

    private var countText: String {
        switch draft.tracks.count {
        case 0: return "Aucun titre"
        case 1: return "1 titre ajouté"
        case let n: return "\(Format.number(n)) titres ajoutés"
        }
    }

    #if !os(tvOS)
    private var footer: some View {
        HStack(spacing: 12 * Metrics.scale) {
            PlaylistCover(coverURL: nil, artworkURLs: draft.artworkURLs, seed: draft.id,
                          name: draft.displayName(default: defaultName))
                .frame(width: 40 * Metrics.scale, height: 40 * Metrics.scale)
            Text(countText)
                .font(MonoFont.body.weight(.semibold))
                .foregroundStyle(Mono.foreground)
                .contentTransition(.numericText())
                .animation(.snappy, value: draft.tracks.count)
            Spacer(minLength: 8)
            Button("Terminé", action: done)
                .buttonStyle(MonoPrimaryButtonStyle())
        }
        .padding(.horizontal, Metrics.pagePadding)
        .padding(.top, 20 * Metrics.scale)
        .padding(.bottom, 12 * Metrics.scale)
        .background {
            // The rows scroll away under it and fade above it.
            VStack(spacing: 0) {
                LinearGradient(colors: [Mono.background.opacity(0), Mono.background], startPoint: .top, endPoint: .bottom)
                    .frame(height: 20 * Metrics.scale)
                Mono.background
            }
            .ignoresSafeArea()
        }
    }
    #else
    private var tvHeader: some View {
        HStack(spacing: 24) {
            Text(countText)
                .font(MonoFont.body.weight(.semibold))
                .foregroundStyle(Mono.foreground)
            Spacer()
            Button("Terminé", action: done)
                .buttonStyle(MonoPrimaryButtonStyle())
        }
        .padding(.horizontal, Metrics.pagePadding)
        // Up from the pills, at the other end of the row.
        .focusSection()
    }
    #endif
}

/// A track to pick: cover, title and artist, and a plus that turns into a tick.
struct PickerTrackRow: View {
    @Environment(\.monoFocused) private var focused
    let track: Track
    let added: Bool
    var locked = false

    private var primary: Color { focused ? Mono.primaryForeground : Mono.foreground }
    private var muted: Color { focused ? Mono.primaryForeground.opacity(0.7) : Mono.mutedForeground }

    var body: some View {
        HStack(spacing: 12 * Metrics.scale) {
            ArtworkView(url: track.artworkURL, cornerRadius: Mono.radiusSmall)
                .frame(width: Metrics.rowArtwork, height: Metrics.rowArtwork)
            VStack(alignment: .leading, spacing: 2 * Metrics.scale) {
                HStack(spacing: 6 * Metrics.scale) {
                    Text(track.title)
                        .font(MonoFont.body)
                        .foregroundStyle(primary)
                        .lineLimit(1)
                    if track.explicit { ExplicitBadge(inverted: focused) }
                }
                Text(track.artistLine)
                    .font(MonoFont.secondary)
                    .foregroundStyle(muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: locked ? "checkmark.circle" : (added ? "checkmark.circle.fill" : "plus.circle"))
                .font(.system(size: 22 * Metrics.scale, weight: .regular))
                .foregroundStyle(added && !locked ? primary : muted)
                .contentTransition(.symbolEffect(.replace))
        }
        .padding(.vertical, 6 * Metrics.scale)
        .padding(.horizontal, 12 * Metrics.scale)
        .opacity(locked ? 0.6 : 1)
        .contentShape(Rectangle())
    }
}

/// Grey rows while the suggestions load.
private struct LoadingRows: View {
    @State private var dimmed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 14 * Metrics.scale) {
            ForEach(0..<6, id: \.self) { _ in
                HStack(spacing: 12 * Metrics.scale) {
                    RoundedRectangle(cornerRadius: Mono.radiusSmall).fill(Mono.card)
                        .frame(width: Metrics.rowArtwork, height: Metrics.rowArtwork)
                    VStack(alignment: .leading, spacing: 6 * Metrics.scale) {
                        RoundedRectangle(cornerRadius: 3).fill(Mono.card).frame(width: 160 * Metrics.scale, height: 12 * Metrics.scale)
                        RoundedRectangle(cornerRadius: 3).fill(Mono.card).frame(width: 100 * Metrics.scale, height: 10 * Metrics.scale)
                    }
                }
            }
        }
        .padding(.horizontal, Metrics.pagePadding)
        .opacity(dimmed ? 0.45 : 1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dimmed)
        .onAppear { dimmed = true }
        .accessibilityElement()
        .accessibilityLabel("Chargement")
    }
}

/// « Ajouter des titres » on a playlist's page: the picker, then the
/// chosen tracks added at the end.
struct AddTracksSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = LibraryStore.shared
    let playlist: Playlist
    @State private var draft: PlaylistDraft
    @State private var confirmAbandon = false

    init(playlist: Playlist) {
        self.playlist = playlist
        _draft = State(initialValue: PlaylistDraft(id: playlist.id, name: playlist.name))
    }

    var body: some View {
        NavigationStack {
            PlaylistTrackPicker(draft: $draft, locked: Set(playlist.tracks.map(\.id)), defaultName: playlist.name) { commit() }
                #if !os(tvOS)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Annuler") { cancel() } }
                }
                #else
                .onExitCommand { cancel() }
                #endif
                .confirmationDialog("Abandonner la sélection ?", isPresented: $confirmAbandon, titleVisibility: .visible) {
                    Button("Abandonner", role: .destructive) { dismiss() }
                    Button("Continuer", role: .cancel) {}
                } message: {
                    Text("Les titres choisis ne seront pas ajoutés.")
                }
        }
        #if !os(tvOS)
        .interactiveDismissDisabled(!draft.tracks.isEmpty)
        #endif
        .preferredColorScheme(.dark)
        #if !os(tvOS)
        // Not on Apple TV: white on the white focus of a dialog's button.
        .tint(Mono.foreground)
        #endif
        #if os(macOS)
        // Within the smallest window (560 pt high); its content scrolls.
        .frame(minWidth: 480, idealWidth: 520, minHeight: 480, idealHeight: 640)
        #endif
    }

    /// Picks would be lost: asks first.
    private func cancel() {
        if draft.tracks.isEmpty { dismiss() } else { confirmAbandon = true }
    }

    private func commit() {
        let tracks = draft.tracks
        if !tracks.isEmpty {
            store.update { $0.add(tracks, to: playlist.id) }
            ToastCenter.shared.show(tracks.count == 1 ? "1 titre ajouté à « \(playlist.name) »"
                                                      : "\(Format.number(tracks.count)) titres ajoutés à « \(playlist.name) »",
                                    symbol: "checkmark")
        }
        dismiss()
    }
}

/// Stable row identities for track lists that may hold a song twice (the
/// editor, a playlist's page).
enum TrackKeys {
    /// Each track with its index and a key: its id and which copy it is.
    static func keyed(_ tracks: [Track]) -> [(key: String, index: Int, track: Track)] {
        var copies: [String: Int] = [:]
        return tracks.enumerated().map { i, track in
            let n = copies[track.id, default: 0]
            copies[track.id] = n + 1
            return ("\(track.id)#\(n)", i, track)
        }
    }

    /// Each id once, in order.
    static func unique(_ tracks: [Track]) -> [Track] {
        var seen = Set<String>()
        return tracks.filter { seen.insert($0.id).inserted }
    }
}
