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
            Section {
                TextField("Client ID", text: $settings.soundCloudClientId)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .monoRow()
                SecureField("Client Secret", text: $settings.soundCloudSecret)
                    .monoRow()
                Button("Tester") { settings.runSoundCloudTest() }
                    .disabled(settings.soundCloudClientId.isEmpty || settings.soundCloudSecret.isEmpty || settings.soundCloudTest == .running)
                    .monoRow()
                if let test = settings.soundCloudTest {
                    testRow(test).monoRow()
                }
            } header: {
                Text("SoundCloud").font(MonoFont.eyebrow).textCase(.uppercase).foregroundStyle(Mono.mutedForeground)
            } footer: {
                Text("Pour les titres sans torrent ni page Bandcamp (électro, sorties indépendantes) : l'app cherche le titre chez l'artiste sur SoundCloud et lit son flux complet (MP3 128 kbit/s), jamais un extrait. Créez une app sur soundcloud.com/you/apps et collez ici son Client ID et son Client Secret ; ils restent dans le trousseau de cet appareil.")
                    .foregroundStyle(Mono.mutedForeground)
            }
            Section {
                TextField("Consumer Key", text: $settings.audiomackKey)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .monoRow()
                SecureField("Consumer Secret", text: $settings.audiomackSecret)
                    .monoRow()
                Button("Tester") { settings.runAudiomackTest() }
                    .disabled(settings.audiomackKey.isEmpty || settings.audiomackSecret.isEmpty || settings.audiomackTest == .running)
                    .monoRow()
                if let test = settings.audiomackTest {
                    testRow(test).monoRow()
                }
            } header: {
                Text("Audiomack").font(MonoFont.eyebrow).textCase(.uppercase).foregroundStyle(Mono.mutedForeground)
            } footer: {
                Text("Rap, afro, dancehall, électro indépendante : les titres d'Audiomack apparaissent dans la recherche, et un titre du catalogue sans torrent est lu depuis Audiomack quand son artiste l'y a publié. Écoute seulement, jamais de téléchargement dans la bibliothèque. Demandez une clé d'API à Audiomack (audiomack.com/data-api/docs, page Contact) et collez ici sa clé et son secret ; ils restent dans le trousseau de cet appareil.")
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
        .onChange(of: settings.soundCloudClientId) { settings.apply() }
        .onChange(of: settings.soundCloudSecret) { settings.apply() }
        .onChange(of: settings.audiomackKey) { settings.apply() }
        .onChange(of: settings.audiomackSecret) { settings.apply() }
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
