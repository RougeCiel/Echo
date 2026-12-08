import MonochromeKit
import SwiftUI

struct SettingsView: View {
    @State private var cache = StreamCache.shared
    @State private var confirmClear = false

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
}
