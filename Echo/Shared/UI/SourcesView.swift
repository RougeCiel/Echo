import EchoKit
import SwiftUI

/// Réglages › Sources: the built-in torrent indexes, the YouTube fallback,
/// and the user's keys for Audiomack.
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
                Toggle("Repli YouTube", isOn: $settings.youtubeFallback)
                    .monoRow()
            } header: {
                Text("YouTube").font(MonoFont.eyebrow).textCase(.uppercase).foregroundStyle(Mono.mutedForeground)
            } footer: {
                Text("Quand aucun torrent ni aucune source directe ne lit un titre, il est lu depuis YouTube (AAC, environ 128 kbit/s). La recherche se fait en parallèle des torrents ; YouTube prend aussi le relais quand ils ne démarrent pas ou se bloquent en cours de lecture. Le titre est enregistré en fichier M4A sur l'appareil, sans réencodage : égaliseur, normalisation, fondu enchaîné et AutoMix s'y appliquent, et il se télécharge quand aucun torrent ne l'a.")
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
