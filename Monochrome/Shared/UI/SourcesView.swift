import MonochromeKit
import SwiftUI

/// Réglages › Sources: the built-in torrent indexes, and the user's own
/// Torznab endpoint (Jackett, Prowlarr) for their trackers.
struct SourcesView: View {
    @State private var settings = SourceSettings.shared

    var body: some View {
        Form {
            Section {
                ForEach(Self.builtIn, id: \.0) { name, detail in
                    LabeledContent(name) { Text(detail).foregroundStyle(Mono.mutedForeground) }
                        .monoRow()
                }
            } header: {
                Text("Intégrées").font(MonoFont.eyebrow).textCase(.uppercase).foregroundStyle(Mono.mutedForeground)
            } footer: {
                Text("Elles sont interrogées ensemble pour chaque album. Quand aucune n'a l'album d'un titre, l'app cherche le même morceau sur un autre disque de l'artiste (l'album d'un single, une compilation).")
                    .foregroundStyle(Mono.mutedForeground)
            }
            Section {
                Toggle("Activé", isOn: $settings.torznabEnabled)
                    .monoRow()
                TextField("Adresse", text: $settings.torznabURL, prompt: Text("http://192.168.1.10:9117/api/v2.0/indexers/all/results/torznab/"))
                    .textContentType(.URL)
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .monoRow()
                SecureField("Clé d'API", text: $settings.torznabKey)
                    .monoRow()
                Button("Tester") { settings.runTest() }
                    .disabled(settings.provider == nil || settings.test == .running)
                    .monoRow()
                if let test = settings.test {
                    testRow(test).monoRow()
                }
            } header: {
                Text("Torznab (Jackett, Prowlarr)").font(MonoFont.eyebrow).textCase(.uppercase).foregroundStyle(Mono.mutedForeground)
            } footer: {
                Text("Ajoute vos propres indexeurs, y compris des trackers privés, via un serveur Jackett ou Prowlarr. Collez l'adresse Torznab du serveur et sa clé d'API. La clé reste dans le trousseau de cet appareil.")
                    .foregroundStyle(Mono.mutedForeground)
            }
        }
        .formStyle(.grouped)
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
        .background(Mono.background.ignoresSafeArea())
        .navigationTitle("Sources")
        .onChange(of: settings.torznabEnabled) { settings.apply() }
        .onChange(of: settings.torznabURL) { settings.apply() }
        .onChange(of: settings.torznabKey) { settings.apply() }
    }

    @ViewBuilder
    private func testRow(_ test: SourceSettings.TestResult) -> some View {
        switch test {
        case .running:
            HStack { ProgressView(); Text("Recherche…").foregroundStyle(Mono.mutedForeground) }
        case .ok(let n):
            Label(n == 0 ? "Connecté, mais aucun résultat pour « daft punk »." : "Connecté : \(n) résultats pour « daft punk ».", systemImage: "checkmark.circle")
                .foregroundStyle(Mono.foreground)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(Mono.warning)
        }
    }

    static let builtIn: [(String, String)] = [
        ("The Pirate Bay", "apibay"),
        ("Knaben", "agrégateur"),
        ("Torrents-CSV", "index"),
        ("Bitsearch", "index DHT"),
    ]
}
