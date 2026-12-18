import EchoKit
import SwiftUI

/// Réglages › Sources: the built-in torrent indexes, YouTube (on or off, how it
/// races the torrents), SoundCloud and the user's keys for Audiomack.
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
                Toggle("Lecture depuis YouTube", isOn: $settings.youtubeFallback)
                    .monoRow()
                if settings.youtubeFallback {
                    Picker("Démarrage d'un titre", selection: $settings.startMode) {
                        ForEach(SourceStartMode.allCases, id: \.self) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .monoRow()
                }
            } header: {
                Text("YouTube").font(MonoFont.eyebrow).textCase(.uppercase).foregroundStyle(Mono.mutedForeground)
            } footer: {
                Text(youtubeFooter)
                    .foregroundStyle(Mono.mutedForeground)
            }
            Section {
                Toggle("SoundCloud", isOn: $settings.soundCloud)
                    .monoRow()
            } header: {
                Text("SoundCloud").font(MonoFont.eyebrow).textCase(.uppercase).foregroundStyle(Mono.mutedForeground)
            } footer: {
                Text("Remixes, edits, mixtapes, artistes indépendants : les titres de SoundCloud apparaissent dans la recherche, et un titre du catalogue sans torrent est lu depuis SoundCloud quand son artiste l'y a publié. Sans compte. Les titres de label réservés aux abonnés SoundCloud Go (extraits de 30 s ou protégés) sont ignorés. Écoute seulement, pas de téléchargement dans la bibliothèque.")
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
        // The next track is prepared again for the new setting (its YouTube backup, its torrent).
        // Not for the start mode: the next load reads it, nothing prepared depends on it.
        .onChange(of: settings.youtubeFallback) { PlayerController.shared.sourceSettingsChanged() }
    }

    private var youtubeFooter: String {
        guard settings.youtubeFallback else {
            return "Désactivé : seuls les torrents et les sources directes lisent les titres."
        }
        let file = "Un titre lu depuis YouTube est enregistré en fichier M4A sur l'appareil, sans réencodage : égaliseur, normalisation, fondu enchaîné et AutoMix s'y appliquent, et il se télécharge quand aucun torrent ne l'a."
        return "Au lancement d'un titre, les torrents et YouTube se chargent en parallèle : le premier prêt est lu. YouTube est en AAC, environ 128 kbit/s ; un torrent est souvent sans perte (FLAC). "
            + settings.startMode.detail + " Le titre suivant est préparé pendant l'écoute, avec si besoin son fichier YouTube en secours. " + file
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

extension SourceStartMode {
    /// The choice in Réglages › Sources.
    var label: String {
        switch self {
        case .firstReadyKeepTorrent: return "Le premier prêt, torrent gardé en cache"
        case .firstReadyThenSwitch: return "Le premier prêt, puis passage au torrent"
        case .firstReadyOnly: return "Le premier prêt uniquement"
        }
    }

    /// What it does when YouTube starts first, for the footer.
    var detail: String {
        switch self {
        case .firstReadyKeepTorrent:
            return "Si YouTube démarre le premier, le torrent continue de se télécharger pendant l'écoute : la prochaine fois, le titre sera lu depuis le torrent."
        case .firstReadyThenSwitch:
            return "Si YouTube démarre le premier, la lecture passe au torrent par un court fondu, à la même position, dès que son fichier est complet (seulement si les deux versions ont la même durée)."
        case .firstReadyOnly:
            return "La source prête la première lit tout le titre ; l'autre est arrêtée."
        }
    }
}
