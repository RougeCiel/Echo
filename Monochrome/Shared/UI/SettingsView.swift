import MonochromeKit
import SwiftUI

/// Settings (#page-settings): grouped sections on the dark background, cards
/// in --card, muted explanations under each group.
struct SettingsView: View {
    @State private var cache = StreamCache.shared
    @State private var confirmClear = false
    @State private var uploads = UploadControl.shared
    @Environment(PlayerController.self) private var player

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Utilisé") {
                        Text("\(ByteCountFormatter.string(fromByteCount: cache.totalBytes, countStyle: .file)) · \(cache.torrentCount) torrent\(cache.torrentCount > 1 ? "s" : "")")
                            .monospacedDigit()
                            .foregroundStyle(Mono.mutedForeground)
                    }
                    .monoRow()
                    Picker("Taille maximale", selection: $cache.quota) {
                        ForEach(StreamCachePolicy.quotaChoices, id: \.self) { bytes in
                            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).tag(bytes)
                        }
                    }
                    .monoRow()
                    Button("Vider le cache", role: .destructive) { confirmClear = true }
                        .monoRow()
                } header: {
                    sectionTitle("Cache des torrents")
                } footer: {
                    Text("Les albums écoutés restent sur l'appareil et redémarrent sans réseau. Au-delà de la taille maximale, les moins récemment écoutés sont supprimés. Rien n'est partagé en dehors de la lecture.")
                        .foregroundStyle(Mono.mutedForeground)
                }
                Section {
                    Picker("Fondu enchaîné", selection: Bindable(player).crossfade) {
                        ForEach(TransitionPolicy.crossfadeChoices, id: \.self) { seconds in
                            Text(seconds == 0 ? "Désactivé" : "\(Int(seconds)) s").tag(seconds)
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
                    Text("Sans fondu, les titres s'enchaînent sans blanc. Le titre suivant démarre depuis l'appareil une fois téléchargé en entier, ce qui arrive presque toujours pendant le titre en cours.")
                        .foregroundStyle(Mono.mutedForeground)
                }
                Section {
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
                    LabeledContent("En ce moment") {
                        Text(uploadStatus).foregroundStyle(Mono.mutedForeground)
                    }
                    .monoRow()
                } header: {
                    sectionTitle("Partage pendant la lecture")
                } footer: {
                    Text("Pendant la lecture, l'app renvoie une partie de ce qu'elle reçoit aux autres pairs, dans cette limite. Rien n'est envoyé en mode données réduites, ni sur réseau mobile sauf si vous l'autorisez.")
                        .foregroundStyle(Mono.mutedForeground)
                }
                Section {
                    HStack(spacing: 14 * Metrics.scale) {
                        MonochromeLogo(size: 28 * Metrics.scale)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "Monochrome").font(MonoFont.body.weight(.semibold))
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
            .confirmationDialog("Supprimer les albums gardés sur l'appareil ?", isPresented: $confirmClear) {
                Button("Vider le cache", role: .destructive) { cache.clear() }
            } message: {
                Text("Le titre en cours de lecture est conservé.")
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(MonoFont.eyebrow)
            .textCase(.uppercase)
            .foregroundStyle(Mono.mutedForeground)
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
