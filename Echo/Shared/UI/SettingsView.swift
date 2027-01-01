import EchoKit
import SwiftUI

/// Settings (#page-settings): grouped sections on the dark background, cards
/// in --card, muted explanations under each group (on Apple TV, in the side
/// pane, see `settingsPage`).
struct SettingsView: View {
    @State private var cache = StreamCache.shared
    @State private var downloads = DownloadManager.shared
    @State private var confirmClear = false
    @State private var analyses = DJPreparation.shared
    @State private var confirmForget = false
    @State private var uploads = UploadControl.shared
    @State private var quality = ReleaseMatching.Preferences.stored()
    @State private var audio = EqualizerStore.shared
    @State private var address = PublicAddress.shared
    @State private var sources = SourceSettings.shared
    @State private var sync = SyncCenter.shared
    @State private var importing = false
    @State private var importer = LibraryImporter.shared
    /// The public address last shown: its rows stay, dimmed, while it is
    /// checked again, so the list below does not jump.
    @State private var shownAddress: PublicAddress.Info?
    @State private var ownPath = NavigationPath()
    /// The root view owns the stack: links from the full player open on it,
    /// and on Apple TV BACK from the tab bar closes the page on top instead
    /// of leaving the app.
    private let outerPath: Binding<NavigationPath>?
    @Environment(PlayerController.self) private var player

    init(path: Binding<NavigationPath>? = nil) {
        outerPath = path
    }

    var body: some View {
        NavigationStack(path: outerPath ?? $ownPath) {
            Form {
                Section {
                    NavigationLink(value: SettingsRoute.sync) {
                        LabeledContent {
                            Text(sync.summary).settingsValue()
                        } label: {
                            Label("Synchronisation", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .monoRow()
                    #if !os(tvOS)
                    Button {
                        // On its choices, not on the last import's summary.
                        importer.reset()
                        importing = true
                    } label: {
                        Label("Importer depuis un autre service", systemImage: "square.and.arrow.down")
                    }
                    .monoRow()
                    #endif
                } header: {
                    sectionTitle("Bibliothèque")
                } footer: {
                    SettingsFooter(Self.libraryFooter)
                }
                .settingsHelp(Self.libraryFooter)
                Section {
                    LabeledContent("Utilisé") {
                        Text(cacheUsage)
                            .monospacedDigit()
                            .settingsValue()
                    }
                    .monoRow()
                    SettingsPicker("Taille maximale", selection: $cache.quota, choices: StreamCachePolicy.quotaChoices) {
                        Format.binaryBytes($0)
                    }
                    .monoRow()
                    Button(role: .destructive) { confirmClear = true } label: {
                        Text("Vider le cache").destructiveRowLabel()
                    }
                    #if os(iOS)
                    // The iPhone shows it as a popover: next to the button
                    // that asks, not at the top of the page.
                    .clearCacheConfirmation(isPresented: $confirmClear, cache: cache)
                    #endif
                    .monoRow()
                } header: {
                    sectionTitle("Cache d'écoute")
                } footer: {
                    SettingsFooter(Self.cacheFooter)
                }
                .settingsHelp(Self.cacheFooter)
                Section {
                    LabeledContent("Utilisé") {
                        Text(downloadsUsage)
                            .monospacedDigit()
                            .settingsValue()
                    }
                    .monoRow()
                } header: {
                    sectionTitle("Téléchargements")
                } footer: {
                    SettingsFooter(Self.downloadsFooter)
                }
                .settingsHelp(Self.downloadsFooter)
                Section {
                    LabeledContent("Utilisé") {
                        Text("\(Format.bytes(analyses.usage.bytes)) · \(Format.titles(analyses.usage.count))")
                            .monospacedDigit()
                            .settingsValue()
                    }
                    .monoRow()
                    SettingsPicker("Nombre gardé", selection: $analyses.limit, choices: DJAnalyses.choices) {
                        $0 == 0 ? "Toutes" : Format.titles($0)
                    }
                    .monoRow()
                    Button(role: .destructive) { confirmForget = true } label: {
                        Text("Effacer les analyses").destructiveRowLabel()
                    }
                    .disabled(analyses.usage.count == 0)
                    #if os(iOS)
                    .clearAnalysesConfirmation(isPresented: $confirmForget)
                    #endif
                    .monoRow()
                } header: {
                    sectionTitle("Analyses du DJ")
                } footer: {
                    SettingsFooter(Self.analysesFooter)
                }
                .settingsHelp(Self.analysesFooter)
                Section {
                    SettingsPicker("Cible", selection: $quality.target, choices: ReleaseMatching.QualityTarget.allCases) {
                        $0.label
                    }
                    .monoRow()
                    Toggle("Sans perte uniquement", isOn: $quality.losslessOnly)
                        .monoRow()
                    NavigationLink(value: SettingsRoute.sources) {
                        LabeledContent("Sources") {
                            Text(sourcesSummary).settingsValue()
                        }
                    }
                    .monoRow()
                } header: {
                    sectionTitle("Qualité audio")
                } footer: {
                    SettingsFooter(qualityFooter)
                }
                .settingsHelp(qualityFooter)
                .onChange(of: quality) { _, new in
                    new.save()
                    Task { await SourceResolver.shared.setPreferences(new) }
                }
                Section {
                    SettingsPicker("Transitions", selection: Bindable(player).transitionMode, choices: TransitionMode.allCases) {
                        switch $0 {
                        case .fade: "Fondu"
                        case .automix: "AutoMix"
                        case .dj: "AutoMix DJ"
                        }
                    }
                    .monoRow()
                    SettingsPicker(player.transitionMode == .fade ? "Durée du fondu" : "Sinon, fondu enchaîné",
                                   selection: Bindable(player).crossfade, choices: TransitionPolicy.crossfadeChoices) { seconds in
                        seconds == 0 ? "Désactivé" : "\(Int(seconds)) s"
                    }
                    .monoRow()
                    Toggle("Lecture automatique", isOn: Bindable(player).autoplay)
                        .monoRow()
                    // By value, as the artist pages it opens: a page pushed by a
                    // view stays above the pages pushed by value, which would
                    // open hidden under it.
                    NavigationLink(value: TasteRoute.profile) {
                        LabeledContent("Vos goûts") {
                            Text(tasteSummary).settingsValue()
                        }
                    }
                    .monoRow()
                    NavigationLink(value: SettingsRoute.scrobbling) {
                        LabeledContent("Scrobbling") {
                            Text(scrobbleSummary).settingsValue()
                        }
                    }
                    .monoRow()
                    NavigationLink(value: SettingsRoute.equalizer) {
                        LabeledContent("Égaliseur") {
                            Text(equalizerSummary).settingsValue()
                        }
                    }
                    .monoRow()
                } header: {
                    sectionTitle("Lecture")
                } footer: {
                    SettingsFooter(Self.playbackFooter)
                }
                .settingsHelp(Self.playbackFooter)
                Section {
                    SettingsPicker("Normalisation", selection: $audio.effects.replayGain,
                                   choices: [.off, .track, .album]) { mode in
                        switch mode {
                        case .off: "Désactivée"
                        case .track: "Par titre"
                        case .album: "Par album"
                        }
                    }
                    .monoRow()
                    if audio.effects.replayGain != .off {
                        SettingsPicker("Préampli", selection: $audio.effects.replayGainPreamp, choices: [-6.0, -3, 0, 3, 6, 9]) { db in
                            db == 0 ? "0 dB" : String(format: "%+.0f dB", db)
                        }
                        .monoRow()
                    }
                    Toggle("Mono", isOn: $audio.effects.mono)
                        .monoRow()
                    SettingsPicker("Crossfeed (casque)", selection: $audio.effects.crossfeed,
                                   choices: [.off, .light, .medium, .strong]) { amount in
                        switch amount {
                        case .off: "Désactivé"
                        case .light: "Léger"
                        case .medium: "Moyen"
                        case .strong: "Fort"
                        }
                    }
                    .disabled(audio.effects.mono)
                    .monoRow()
                    NavigationLink(value: SettingsRoute.headphones) {
                        LabeledContent("Correction casque") {
                            Text(audio.effects.headphone?.name ?? "Désactivée").settingsValue()
                        }
                    }
                    .monoRow()
                } header: {
                    sectionTitle("Sortie audio")
                } footer: {
                    SettingsFooter(Self.outputFooter)
                }
                .settingsHelp(Self.outputFooter)
                Section {
                    Toggle("Partager avec les autres utilisateurs", isOn: $uploads.shares)
                        .monoRow()
                    if uploads.shares {
                        SettingsPicker("Envoi maximal", selection: $uploads.rateLimitKiB, choices: UploadPolicy.rateLimitChoices) { kib in
                            kib == 0 ? "Illimité" : "\(kib) Kio/s"
                        }
                        .monoRow()
                        #if os(iOS)
                        Toggle("Partager sur réseau mobile", isOn: $uploads.allowOnExpensive)
                            .monoRow()
                        #endif
                    }
                    LabeledContent("En ce moment") {
                        Text(uploadStatus).settingsValue()
                    }
                    .monoRow()
                } header: {
                    sectionTitle("Partage pendant la lecture")
                } footer: {
                    SettingsFooter(Self.sharingFooter)
                }
                .settingsHelp(Self.sharingFooter)
                Section {
                    NavigationLink(value: SettingsRoute.privacy) {
                        #if os(tvOS)
                        Label(PrivacyNotice.title, systemImage: "network.badge.shield.half.filled")
                        #else
                        // No symbol: the address rows below have none, and
                        // the card's rows start on one edge.
                        Text(PrivacyNotice.title)
                        #endif
                    }
                    .monoRow()
                    publicAddressRows
                } header: {
                    sectionTitle("Confidentialité")
                } footer: {
                    SettingsFooter(Self.privacyFooter)
                }
                .settingsHelp(Self.privacyFooter)
                #if !os(tvOS)
                // On Apple TV the version is in the side pane: nothing here could take the focus.
                Section {
                    HStack(spacing: 14 * Metrics.scale) {
                        EchoLogo(size: 28 * Metrics.scale)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "Echo").font(MonoFont.body.weight(.semibold))
                            Text("Version \(version)")
                                .font(MonoFont.secondary)
                                .foregroundStyle(Mono.mutedForeground)
                        }
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                    .monoRow()
                } header: {
                    sectionTitle("À propos")
                }
                #endif
            }
            .formStyle(.grouped)
            .settingsFormLayout()
            #if !os(tvOS)
            .scrollContentBackground(.hidden)
            #endif
            .background(Mono.background.ignoresSafeArea())
            .settingsPage("Réglages", symbol: "gearshape", intro: Self.intro, showsTitle: false) {
                #if os(tvOS)
                about
                #endif
            }
            .macPlayerBar()
            .onAppear {
                cache.refresh()
                analyses.refresh()
            }
            #if !os(tvOS)
            // Not the importer's own flag: the Bibliothèque presents its sheet with it.
            .sheet(isPresented: $importing, onDismiss: openImportedPlaylist) { ImportSheet() }
            // « Voir la playlist » after an import started here.
            .navigationDestination(for: LibraryRoute.self) { LibraryDestination(route: $0).macPlayerBar() }
            #endif
            // « Vos goûts », its artist pages, and what they open in turn
            // (the stack registers them itself, once: not in each page).
            .navigationDestination(for: SettingsRoute.self) { route in
                Group {
                    switch route {
                    case .sync: SyncView()
                    case .sources: SourcesView()
                    case .scrobbling: ScrobblingView()
                    case .equalizer: EqualizerView()
                    case .headphones: HeadphoneView()
                    case .privacy: PrivacyNoticeView()
                    }
                }
                .macPlayerBar()
            }
            .navigationDestination(for: TasteRoute.self) { _ in TasteView(opensArtists: false).macPlayerBar() }
            .navigationDestination(for: Release.self) { ReleaseView(releaseId: $0.id, preview: $0).macPlayerBar() }
            .navigationDestination(for: ArtistLink.self) { ArtistView(artistId: $0.id).macPlayerBar() }
            .navigationDestination(for: DiscographyLink.self) { DiscographyView(artist: $0.artist, filter: $0.filter).macPlayerBar() }
            .navigationDestination(for: Genre.self) { GenreView(genre: $0).macPlayerBar() }
            .navigationDestination(for: CatalogPlaylist.self) { CatalogPlaylistView(playlist: $0).macPlayerBar() }
            #if !os(iOS)
            .clearCacheConfirmation(isPresented: $confirmClear, cache: cache)
            .clearAnalysesConfirmation(isPresented: $confirmForget)
            #endif
        }
    }

    #if !os(tvOS)
    /// « Voir la playlist »: the playlist opens here, in Réglages; the
    /// finished import is cleared for the next time.
    private func openImportedPlaylist() {
        importer.reset()
        guard let id = importer.playlistToOpen else { return }
        importer.playlistToOpen = nil
        (outerPath ?? $ownPath).wrappedValue.append(LibraryRoute.playlist(id))
    }
    #endif

    #if os(tvOS)
    private static let intro = "Sélectionnez un réglage : son explication s'affiche ici."
    #else
    private static let intro = ""
    #endif

    private static let downloadsFooter = "Les albums et titres gardés se suppriment dans Bibliothèque › Téléchargés."
    private static let cacheFooter = "Les albums écoutés restent sur l'appareil et redémarrent sans réseau. Les titres lus depuis YouTube y sont gardés aussi (au plus un dixième de la taille maximale) : réécoutés, ils repartent sans nouveau téléchargement. Au-delà, les moins récemment écoutés sont supprimés. Rien n'est partagé en dehors de la lecture."
    #if os(tvOS)
    private static let analysesFooter = "Au-delà de ce nombre, les moins utilisées sont effacées ; l'Apple TV peut aussi les effacer si elle manque de place. Celles de vos autres appareils arrivent par la synchronisation Wi-Fi."
    #else
    private static let analysesFooter = "Au-delà de ce nombre, les moins utilisées sont effacées. Celles de vos autres appareils arrivent par la synchronisation Wi-Fi."
    #endif
    private static let playbackFooter = "Avec la lecture automatique, des titres proches de ceux écoutés suivent quand la file se termine. AutoMix enchaîne les titres comme un DJ : tempo calé, entrée sur un temps fort, échange des basses ; entre deux titres sans rythme commun, un fondu saute les silences. AutoMix DJ ajoute boucles, filtres et drops, pour la techno. Sans AutoMix ni fondu, les titres s'enchaînent sans blanc. Le titre suivant démarre depuis l'appareil une fois téléchargé en entier, ce qui arrive presque toujours pendant le titre en cours."
    private static let outputFooter = "La normalisation lit les valeurs ReplayGain des fichiers (FLAC, MP3, M4A ; pour un titre lu depuis YouTube, d'après le volume mesuré par YouTube) pour lisser le volume d'un titre à l'autre, sans jamais saturer ; un fichier sans ces valeurs est lu tel quel. Le crossfeed mélange un peu chaque canal dans l'autre oreille pour une écoute au casque moins fatigante."
    private static let sharingFooter = "Par défaut, l'app n'envoie rien aux autres pairs : les seeders servent quand même, seuls les autres téléchargeurs peuvent la ralentir. Avec le partage, elle renvoie une partie de ce qu'elle reçoit, dans la limite choisie ; jamais en mode données réduites, ni sur réseau mobile sauf si vous l'autorisez. Un torrent terminé n'est jamais partagé."
    private static let privacyFooter = "L'adresse IP publique est celle que voient les autres pairs pendant la lecture et les téléchargements : avec un VPN actif, l'opérateur affiché doit être celui du VPN, pas votre fournisseur d'accès. Le Relais privé iCloud ne couvre pas les connexions BitTorrent : seul un VPN masque votre adresse IP aux autres pairs."

    #if os(tvOS)
    /// The logo and the version, at the bottom of the side pane.
    private var about: some View {
        HStack(spacing: 20) {
            EchoLogo(size: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "Echo").font(MonoFont.body.weight(.semibold))
                Text("Version \(version)")
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
            }
        }
        .accessibilityElement(children: .combine)
    }
    #endif

    #if os(tvOS)
    private static let libraryFooter = "Retrouvez votre bibliothèque, vos playlists et votre historique sur tous vos appareils, sans compte."
    #else
    private static let libraryFooter = "Retrouvez votre bibliothèque, vos playlists et votre historique sur tous vos appareils, sans compte. L'import reprend vos playlists, albums et titres aimés de Spotify, Apple Music, YouTube Music ou Deezer."
    #endif

    /// "1,2 Go · 123 titres": what the downloads hold.
    private var downloadsUsage: String {
        let library = downloads.library
        return "\(Format.bytes(library.totalBytes)) · \(Format.titles(library.releases.reduce(0) { $0 + $1.tracks.count }))"
    }

    /// "1,2 Go · 5 torrents · 3 titres YouTube": what the cache holds.
    private var cacheUsage: String {
        var text = "\(Format.bytes(cache.totalBytes)) · \(cache.torrentCount) torrent\(cache.torrentCount > 1 ? "s" : "")"
        if cache.youtubeCount > 0 { text += " · \(cache.youtubeCount) titre\(cache.youtubeCount > 1 ? "s" : "") YouTube" }
        return text
    }

    /// "4 intégrées · YouTube · SoundCloud": the sources that can play a track.
    private var sourcesSummary: String {
        var parts = ["4 intégrées"]
        if sources.youtubeFallback { parts.append("YouTube") }
        if sources.soundCloud { parts.append("SoundCloud") }
        return parts.joined(separator: " · ")
    }

    /// "Rap, Électro" (the favourite genres), or nothing yet.
    private var tasteSummary: String {
        let names = TasteStore.shared.profile.topGenres(2).compactMap { id in HomeModel.shared.genres.first { $0.id == id }?.name }
        return names.isEmpty ? "À définir" : names.joined(separator: ", ")
    }

    @ViewBuilder
    private var publicAddressRows: some View {
        switch address.state {
        case .idle, .loading:
            #if !os(tvOS)
            if let shownAddress {
                addressRows(shownAddress, checking: true)
            } else {
                addressPlaceholder
            }
            #else
            addressPlaceholder
            #endif
        case .failed:
            LabeledContent("Adresse IP publique") {
                Text("Introuvable (hors ligne ?)").foregroundStyle(Mono.mutedForeground)
            }
            .monoRow()
        case .loaded(let info):
            addressRows(info)
        }
        Button {
            address.refresh()
        } label: {
            #if os(tvOS)
            Label("Vérifier à nouveau", systemImage: "arrow.clockwise")
            #else
            Text("Vérifier à nouveau")
            #endif
        }
        .disabled(address.state == .loading)
        .monoRow()
        .onAppear { if address.state == .idle { address.refresh() } }
        .onChange(of: address.state, initial: true) { _, state in
            if case .loaded(let info) = state { shownAddress = info }
        }
    }

    private var addressPlaceholder: some View {
        HStack {
            Text("Adresse IP publique")
            Spacer()
            ProgressView().controlSize(.small)
        }
        .monoRow()
    }

    @ViewBuilder
    private func addressRows(_ info: PublicAddress.Info, checking: Bool = false) -> some View {
        if let ip = info.ipv4 { addressRow("Adresse IPv4", ip, checking: checking) }
        if let ip = info.ipv6 { addressRow("Adresse IPv6", ip, checking: checking) }
        if let org = info.organization {
            // « AS3215 Orange »: the name alone, without the network's number.
            addressRow("Opérateur", org.replacingOccurrences(of: #"^AS\d+\s+"#, with: "", options: .regularExpression),
                       checking: checking)
        }
        if let place = info.place { addressRow("Localisation", place, checking: checking) }
    }

    /// `checking`: the value is being checked again, shown as a placeholder.
    private func addressRow(_ title: String, _ value: String, checking: Bool = false) -> some View {
        LabeledContent(title) {
            Text(value)
                .redacted(reason: checking ? .placeholder : [])
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
                #if !os(tvOS)
                .textSelection(.enabled)
                #endif
        }
        .monoRow()
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(MonoFont.eyebrow)
            .textCase(.uppercase)
            .foregroundStyle(Mono.mutedForeground)
    }

    private var scrobbleSummary: String {
        let names = ScrobbleCenter.Kind.allCases.filter { ScrobbleCenter.shared.users[$0] != nil }.map(\.name)
        return names.isEmpty ? "Désactivé" : names.joined(separator: ", ")
    }

    private var equalizerSummary: String {
        let s = EqualizerStore.shared.settings
        guard s.enabled else { return "Désactivé" }
        return EqualizerPreset.named(s.preset)?.name ?? "Personnalisé"
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    private var uploadStatus: String {
        guard let decision = uploads.decision else { return "—" }
        if !uploads.shares { return "Coupé" }
        if !decision.uploadsAllowed {
            return uploads.network.isConstrained ? "Coupé (données réduites)" : "Coupé (réseau mobile)"
        }
        return decision.rateLimit == 0 ? "Actif, sans limite" : "Actif, \(decision.rateLimit / 1024) Kio/s max"
    }
}

#if os(macOS)
private let clearCacheTitleVisibility = Visibility.automatic
#else
private let clearCacheTitleVisibility = Visibility.visible
#endif

extension View {
    /// « Vider le cache ? », with its question shown: on iPhone the popover
    /// showed only the message, and Apple TV only the buttons.
    func clearCacheConfirmation(isPresented: Binding<Bool>, cache: StreamCache) -> some View {
        confirmationDialog("Supprimer les albums et les titres YouTube gardés sur l'appareil ?", isPresented: isPresented,
                           titleVisibility: clearCacheTitleVisibility) {
            Button("Vider le cache", role: .destructive) { cache.clear() }
        } message: {
            Text("Le titre en cours de lecture est conservé.")
        }
    }

    func clearAnalysesConfirmation(isPresented: Binding<Bool>) -> some View {
        confirmationDialog("Effacer toutes les analyses ?", isPresented: isPresented, titleVisibility: clearCacheTitleVisibility) {
            Button("Effacer les analyses", role: .destructive) { DJPreparation.shared.removeAll() }
        } message: {
            Text("Elles seront refaites au besoin.")
        }
    }

    /// A row's value: muted grey, or on Apple TV the system's secondary
    /// style, which turns dark on the white platter of the focused row.
    @ViewBuilder
    func settingsValue() -> some View {
        #if os(tvOS)
        foregroundStyle(.secondary)
        #else
        foregroundStyle(Mono.mutedForeground)
        #endif
    }

    /// Rows on --card (iOS / macOS; tvOS keeps its focusable system rows).
    @ViewBuilder
    func monoRow() -> some View {
        #if os(tvOS)
        self
        #else
        listRowBackground(Mono.card)
        #endif
    }
}

private extension SettingsView {
    var qualityFooter: String {
        let target: String
        switch quality.target {
        case .hiRes: target = "Les sources 24 bits passent en premier : fichiers environ trois fois plus lourds que le CD, il faut un bon débit et des seeders."
        case .lossless: target = "Les sources FLAC 16 bits (qualité CD) passent en premier."
        case .high: target = "Les MP3 320 kbit/s et AAC passent en premier : environ quatre fois moins de données que le CD."
        }
        let fallback = quality.losslessOnly
            ? " Les MP3 et AAC ne sont jamais lus : un titre sans source sans perte est passé."
            : " Si rien ne correspond, la meilleure autre source est lue."
        return target + fallback + " S'applique aux prochains titres chargés."
    }
}

extension ReleaseMatching.QualityTarget {
    var label: String {
        switch self {
        case .hiRes: "Hi-Res (24 bits)"
        case .lossless: "Sans perte (CD)"
        case .high: "Haute (MP3 320)"
        }
    }
}

/// The pages under Réglages, pushed by value: one path for the whole stack,
/// so pages pushed from them (an artist in Vos goûts) land on top.
enum SettingsRoute: Hashable {
    case sync, sources, scrobbling, equalizer, headphones, privacy
}
