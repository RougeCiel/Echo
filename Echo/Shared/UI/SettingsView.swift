import EchoKit
import SwiftUI

/// Settings (#page-settings): grouped sections on the dark background, cards
/// in --card, muted explanations under each group.
struct SettingsView: View {
    @State private var cache = StreamCache.shared
    @State private var confirmClear = false
    @State private var uploads = UploadControl.shared
    @State private var quality = ReleaseMatching.Preferences.stored()
    @State private var audio = EqualizerStore.shared
    @State private var address = PublicAddress.shared
    @State private var sources = SourceSettings.shared
    @State private var sync = SyncCenter.shared
    @State private var importing = false
    @Environment(PlayerController.self) private var player

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        SyncView()
                    } label: {
                        LabeledContent {
                            Text(sync.summary).foregroundStyle(Mono.mutedForeground)
                        } label: {
                            Label("Synchronisation", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .monoRow()
                    #if !os(tvOS)
                    Button {
                        importing = true
                    } label: {
                        Label("Importer depuis un autre service", systemImage: "square.and.arrow.down")
                    }
                    .monoRow()
                    #endif
                } header: {
                    sectionTitle("Bibliothèque")
                } footer: {
                    Text(Self.libraryFooter)
                        .foregroundStyle(Mono.mutedForeground)
                }
                Section {
                    LabeledContent("Utilisé") {
                        Text(cacheUsage)
                            .monospacedDigit()
                            .foregroundStyle(Mono.mutedForeground)
                    }
                    .monoRow()
                    Picker("Taille maximale", selection: $cache.quota) {
                        ForEach(StreamCachePolicy.quotaChoices, id: \.self) { bytes in
                            Text(Format.binaryBytes(bytes)).tag(bytes)
                        }
                    }
                    .monoRow()
                    Button("Vider le cache", role: .destructive) { confirmClear = true }
                        .monoRow()
                } header: {
                    sectionTitle("Cache d'écoute")
                } footer: {
                    Text("Les albums écoutés restent sur l'appareil et redémarrent sans réseau. Les titres lus depuis YouTube y sont gardés aussi (au plus un dixième de la taille maximale) : réécoutés, ils repartent sans nouveau téléchargement. Au-delà, les moins récemment écoutés sont supprimés. Rien n'est partagé en dehors de la lecture.")
                        .foregroundStyle(Mono.mutedForeground)
                }
                Section {
                    Picker("Cible", selection: $quality.target) {
                        ForEach(ReleaseMatching.QualityTarget.allCases, id: \.self) { target in
                            Text(target.label).tag(target)
                        }
                    }
                    .monoRow()
                    Toggle("Sans perte uniquement", isOn: $quality.losslessOnly)
                        .monoRow()
                    NavigationLink {
                        SourcesView()
                    } label: {
                        LabeledContent("Sources") {
                            Text(sources.youtubeFallback ? "4 intégrées · YouTube" : "4 intégrées").foregroundStyle(Mono.mutedForeground)
                        }
                    }
                    .monoRow()
                } header: {
                    sectionTitle("Qualité audio")
                } footer: {
                    Text(qualityFooter)
                        .foregroundStyle(Mono.mutedForeground)
                }
                .onChange(of: quality) { _, new in
                    new.save()
                    Task { await SourceResolver.shared.setPreferences(new) }
                }
                Section {
                    Toggle("AutoMix", isOn: Bindable(player).automix)
                        .monoRow()
                    Picker(player.automix ? "Sinon, fondu enchaîné" : "Fondu enchaîné", selection: Bindable(player).crossfade) {
                        ForEach(TransitionPolicy.crossfadeChoices, id: \.self) { seconds in
                            Text(seconds == 0 ? "Désactivé" : "\(Int(seconds)) s").tag(seconds)
                        }
                    }
                    .monoRow()
                    Toggle("Lecture automatique", isOn: Bindable(player).autoplay)
                        .monoRow()
                    NavigationLink {
                        TasteView()
                    } label: {
                        LabeledContent("Vos goûts") {
                            Text(tasteSummary).foregroundStyle(Mono.mutedForeground)
                        }
                    }
                    .monoRow()
                    NavigationLink {
                        ScrobblingView()
                    } label: {
                        LabeledContent("Scrobbling") {
                            Text(scrobbleSummary).foregroundStyle(Mono.mutedForeground)
                        }
                    }
                    .monoRow()
                    NavigationLink {
                        EqualizerView()
                    } label: {
                        LabeledContent("Égaliseur") {
                            Text(equalizerSummary).foregroundStyle(Mono.mutedForeground)
                        }
                    }
                    .monoRow()
                } header: {
                    sectionTitle("Lecture")
                } footer: {
                    Text("Avec la lecture automatique, des titres proches de ceux écoutés suivent quand la file se termine. AutoMix enchaîne les titres comme un DJ : tempo calé, entrée sur un temps fort, échange des basses ; entre deux titres sans rythme commun, un fondu saute les silences. Sans AutoMix ni fondu, les titres s'enchaînent sans blanc. Le titre suivant démarre depuis l'appareil une fois téléchargé en entier, ce qui arrive presque toujours pendant le titre en cours.")
                        .foregroundStyle(Mono.mutedForeground)
                }
                Section {
                    Picker("Normalisation", selection: $audio.effects.replayGain) {
                        Text("Désactivée").tag(AudioEffects.ReplayGainMode.off)
                        Text("Par titre").tag(AudioEffects.ReplayGainMode.track)
                        Text("Par album").tag(AudioEffects.ReplayGainMode.album)
                    }
                    .monoRow()
                    if audio.effects.replayGain != .off {
                        Picker("Préampli", selection: $audio.effects.replayGainPreamp) {
                            ForEach([-6.0, -3, 0, 3, 6, 9], id: \.self) { db in
                                Text(db == 0 ? "0 dB" : String(format: "%+.0f dB", db)).tag(db)
                            }
                        }
                        .monoRow()
                    }
                    Toggle("Mono", isOn: $audio.effects.mono)
                        .monoRow()
                    Picker("Crossfeed (casque)", selection: $audio.effects.crossfeed) {
                        Text("Désactivé").tag(AudioEffects.Crossfeed.off)
                        Text("Léger").tag(AudioEffects.Crossfeed.light)
                        Text("Moyen").tag(AudioEffects.Crossfeed.medium)
                        Text("Fort").tag(AudioEffects.Crossfeed.strong)
                    }
                    .disabled(audio.effects.mono)
                    .monoRow()
                    NavigationLink {
                        HeadphoneView()
                    } label: {
                        LabeledContent("Correction casque") {
                            Text(audio.effects.headphone?.name ?? "Désactivée").foregroundStyle(Mono.mutedForeground)
                        }
                    }
                    .monoRow()
                } header: {
                    sectionTitle("Sortie audio")
                } footer: {
                    Text("La normalisation lit les valeurs ReplayGain des fichiers (FLAC, MP3, M4A ; pour un titre lu depuis YouTube, d'après le volume mesuré par YouTube) pour lisser le volume d'un titre à l'autre, sans jamais saturer ; un fichier sans ces valeurs est lu tel quel. Le crossfeed mélange un peu chaque canal dans l'autre oreille pour une écoute au casque moins fatigante.")
                        .foregroundStyle(Mono.mutedForeground)
                }
                Section {
                    Toggle("Partager avec les autres pairs", isOn: $uploads.shares)
                        .monoRow()
                    if uploads.shares {
                        Picker("Envoi maximal", selection: $uploads.rateLimitKiB) {
                            ForEach(UploadPolicy.rateLimitChoices, id: \.self) { kib in
                                Text(kib == 0 ? "Illimité" : "\(kib) Kio/s").tag(kib)
                            }
                        }
                        .monoRow()
                        #if os(iOS)
                        Toggle("Partager sur réseau mobile", isOn: $uploads.allowOnExpensive)
                            .monoRow()
                        #endif
                    }
                    LabeledContent("En ce moment") {
                        Text(uploadStatus).foregroundStyle(Mono.mutedForeground)
                    }
                    .monoRow()
                } header: {
                    sectionTitle("Partage pendant la lecture")
                } footer: {
                    Text("Par défaut, l'app n'envoie rien aux autres pairs : les seeders servent quand même, seuls les autres téléchargeurs peuvent la ralentir. Avec le partage, elle renvoie une partie de ce qu'elle reçoit, dans la limite choisie ; jamais en mode données réduites, ni sur réseau mobile sauf si vous l'autorisez. Un torrent terminé n'est jamais partagé.")
                        .foregroundStyle(Mono.mutedForeground)
                }
                Section {
                    NavigationLink {
                        PrivacyNoticeView()
                    } label: {
                        Label(PrivacyNotice.title, systemImage: "network.badge.shield.half.filled")
                    }
                    .monoRow()
                    publicAddressRows
                } header: {
                    sectionTitle("Confidentialité")
                } footer: {
                    Text("L'adresse IP publique est celle que voient les autres pairs pendant la lecture et les téléchargements : avec un VPN actif, l'opérateur affiché doit être celui du VPN, pas votre fournisseur d'accès. Le Relais privé iCloud ne couvre pas les connexions BitTorrent : seul un VPN masque votre adresse IP aux autres pairs.")
                        .foregroundStyle(Mono.mutedForeground)
                }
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
            }
            .formStyle(.grouped)
            #if !os(tvOS)
            .scrollContentBackground(.hidden)
            #endif
            .background(Mono.background.ignoresSafeArea())
            .navigationTitle("Réglages")
            .onAppear { cache.refresh() }
            #if !os(tvOS)
            .sheet(isPresented: $importing) { ImportSheet() }
            #endif
            .confirmationDialog("Supprimer les albums et les titres YouTube gardés sur l'appareil ?", isPresented: $confirmClear) {
                Button("Vider le cache", role: .destructive) { cache.clear() }
            } message: {
                Text("Le titre en cours de lecture est conservé.")
            }
        }
    }

    #if os(tvOS)
    private static let libraryFooter = "Retrouvez votre bibliothèque, vos playlists et votre historique sur tous vos appareils, sans compte."
    #else
    private static let libraryFooter = "Retrouvez votre bibliothèque, vos playlists et votre historique sur tous vos appareils, sans compte. L'import reprend vos playlists, albums et titres aimés de Spotify, Apple Music, YouTube Music ou Deezer."
    #endif

    /// "1,2 Go · 5 torrents · 3 titres YouTube": what the cache holds.
    private var cacheUsage: String {
        var text = "\(Format.bytes(cache.totalBytes)) · \(cache.torrentCount) torrent\(cache.torrentCount > 1 ? "s" : "")"
        if cache.youtubeCount > 0 { text += " · \(cache.youtubeCount) titre\(cache.youtubeCount > 1 ? "s" : "") YouTube" }
        return text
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
            HStack {
                Text("Adresse IP publique")
                Spacer()
                ProgressView().controlSize(.small)
            }
            .monoRow()
        case .failed:
            LabeledContent("Adresse IP publique") {
                Text("Introuvable (hors ligne ?)").foregroundStyle(Mono.mutedForeground)
            }
            .monoRow()
        case .loaded(let info):
            if let ip = info.ipv4 { addressRow("Adresse IPv4", ip) }
            if let ip = info.ipv6 { addressRow("Adresse IPv6", ip) }
            if let org = info.organization { addressRow("Opérateur", org) }
            if let place = info.place { addressRow("Localisation", place) }
        }
        Button {
            address.refresh()
        } label: {
            Label("Vérifier à nouveau", systemImage: "arrow.clockwise")
        }
        .disabled(address.state == .loading)
        .monoRow()
        .onAppear { if address.state == .idle { address.refresh() } }
    }

    private func addressRow(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            Text(value)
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

extension View {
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
