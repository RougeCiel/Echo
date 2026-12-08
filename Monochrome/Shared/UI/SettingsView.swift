import MonochromeKit
import SwiftUI

struct SettingsView: View {
    @State private var cache = StreamCache.shared
    @State private var confirmClear = false
    @State private var uploads = UploadControl.shared

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Utilisé") {
                        Text("\(ByteCountFormatter.string(fromByteCount: cache.totalBytes, countStyle: .file)) · \(cache.torrentCount) torrent\(cache.torrentCount > 1 ? "s" : "")")
                            .monospacedDigit()
                    }
                    Picker("Taille maximale", selection: $cache.quota) {
                        ForEach(StreamCachePolicy.quotaChoices, id: \.self) { bytes in
                            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).tag(bytes)
                        }
                    }
                    Button("Vider le cache", role: .destructive) { confirmClear = true }
                } header: {
                    Text("Cache des torrents")
                } footer: {
                    Text("Les albums écoutés restent sur l'appareil et redémarrent sans réseau. Au-delà de la taille maximale, les moins récemment écoutés sont supprimés. Rien n'est partagé en dehors de la lecture.")
                }
                Section {
                    Picker("Envoi maximal", selection: $uploads.rateLimitKiB) {
                        ForEach(UploadPolicy.rateLimitChoices, id: \.self) { kib in
                            Text(kib == 0 ? "Illimité" : "\(kib) Kio/s").tag(kib)
                        }
                    }
                    #if os(iOS)
                    Toggle("Partager sur réseau mobile", isOn: $uploads.allowOnExpensive)
                    #endif
                    LabeledContent("En ce moment", value: uploadStatus)
                } header: {
                    Text("Partage pendant la lecture")
                } footer: {
                    Text("Pendant la lecture, l'app renvoie une partie de ce qu'elle reçoit aux autres pairs, dans cette limite. Rien n'est envoyé en mode données réduites, ni sur réseau mobile sauf si vous l'autorisez.")
                }
            }
            .navigationTitle("Réglages")
            .onAppear { cache.refresh() }
            .confirmationDialog("Supprimer les albums gardés sur l'appareil ?", isPresented: $confirmClear) {
                Button("Vider le cache", role: .destructive) { cache.clear() }
            } message: {
                Text("Le titre en cours de lecture est conservé.")
            }
        }
    }

    private var uploadStatus: String {
        guard let decision = uploads.decision else { return "—" }
        if !decision.uploadsAllowed {
            return uploads.network.isConstrained ? "Coupé (données réduites)" : "Coupé (réseau mobile)"
        }
        return decision.rateLimit == 0 ? "Actif, sans limite" : "Actif, \(decision.rateLimit / 1024) Kio/s max"
    }
}
