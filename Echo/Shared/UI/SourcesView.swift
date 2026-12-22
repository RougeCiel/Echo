import EchoKit
import SwiftUI

/// Réglages › Sources: the built-in torrent indexes, YouTube (on or off, how it
/// races the torrents), SoundCloud and the user's keys for Audiomack.
struct SourcesView: View {
    @State private var settings = SourceSettings.shared
    #if os(tvOS)
    @State private var missingKeys = false
    #endif

    var body: some View {
        Form {
            Section {
                ForEach(Self.builtIn, id: \.0) { name, detail in
                    #if os(tvOS)
                    // Focusable, so that the list can scroll back up to them.
                    Button {} label: { LabeledContent(name) { Text(detail) } }
                    #else
                    LabeledContent(name) { Text(detail).foregroundStyle(Mono.mutedForeground) }
                        .monoRow()
                    #endif
                }
            } header: {
                header("Intégrées")
            } footer: {
                SettingsFooter(Self.builtInFooter)
            }
            .settingsHelp(Self.builtInFooter)
            Section {
                Toggle("Lecture depuis YouTube", isOn: $settings.youtubeFallback)
                    .monoRow()
                if settings.youtubeFallback {
                    SettingsPicker(Self.startModeTitle, selection: $settings.startMode, choices: SourceStartMode.allCases) {
                        $0.label
                    }
                    .monoRow()
                }
            } header: {
                header("YouTube")
            } footer: {
                SettingsFooter(youtubeFooter)
            }
            .settingsHelp(youtubeFooter)
            Section {
                Toggle("SoundCloud", isOn: $settings.soundCloud)
                    .monoRow()
            } header: {
                // On Apple TV the switch alone: its label already says it.
                #if !os(tvOS)
                header("SoundCloud")
                #endif
            } footer: {
                SettingsFooter(Self.soundCloudFooter)
            }
            .settingsHelp(Self.soundCloudFooter)
            Section {
                #if os(tvOS)
                SettingsTextRow("Consumer Key", text: $settings.audiomackKey)
                SettingsTextRow("Consumer Secret", text: $settings.audiomackSecret, secure: true)
                // The result above the button, and the button never disabled:
                // nothing after the last row that takes the focus can be seen,
                // and a button disabled under the focus throws it away. Dimmed
                // and doing nothing while a test runs.
                if let test = settings.audiomackTest {
                    testRow(test)
                }
                Button("Tester") {
                    guard settings.audiomackTest != .running else { return }
                    if settings.audiomackKey.isEmpty || settings.audiomackSecret.isEmpty {
                        missingKeys = true
                    } else {
                        settings.runAudiomackTest()
                    }
                }
                .opacity(settings.audiomackTest == .running ? 0.5 : 1)
                #else
                TextField("Clé (consumer key)", text: $settings.audiomackKey,
                          prompt: settingsPrompt("Clé (consumer key)", mac: "Facultatif"))
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .monoRow()
                SecureField("Secret (consumer secret)", text: $settings.audiomackSecret,
                            prompt: settingsPrompt("Secret (consumer secret)", mac: "Facultatif"))
                    .monoRow()
                Button("Tester") { settings.runAudiomackTest() }
                    // Told from the empty fields above while it is disabled.
                    .font(MonoFont.body.weight(.semibold))
                    .disabled(settings.audiomackKey.isEmpty || settings.audiomackSecret.isEmpty || settings.audiomackTest == .running)
                    .monoRow()
                if let test = settings.audiomackTest {
                    testRow(test).monoRow()
                }
                #endif
            } header: {
                header("Audiomack")
            } footer: {
                SettingsFooter(Self.audiomackFooter)
            }
            .settingsHelp(Self.audiomackFooter)
        }
        .formStyle(.grouped)
        .settingsFormLayout()
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
        .background(Mono.background.ignoresSafeArea())
        .settingsPage("Sources", symbol: "antenna.radiowaves.left.and.right",
                      intro: "Où Echo trouve la musique : les index de torrents intégrés, puis YouTube, SoundCloud et Audiomack si vous les activez.")
        #if os(tvOS)
        .alert("Saisissez d'abord la clé et le secret", isPresented: $missingKeys) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Audiomack les donne avec votre clé d'API.")
        }
        #endif
        .onChange(of: settings.audiomackKey) { settings.apply() }
        .onChange(of: settings.audiomackSecret) { settings.apply() }
        // The next track is prepared again for the new setting (its YouTube backup, its torrent).
        // Not for the start mode: the next load reads it, nothing prepared depends on it.
        .onChange(of: settings.youtubeFallback) { PlayerController.shared.sourceSettingsChanged() }
    }

    private func header(_ text: String) -> some View {
        Text(text).font(MonoFont.eyebrow).textCase(.uppercase).foregroundStyle(Mono.mutedForeground)
    }

    #if os(tvOS)
    private static let startModeTitle = "Démarrage d'un titre"
    #else
    /// Short: with a longer title, the value dropped to a second line on iPhone.
    private static let startModeTitle = "Démarrage"
    #endif

    private static let builtInFooter = "Elles sont interrogées ensemble pour chaque album. Quand aucune n'a l'album d'un titre, l'app cherche le même morceau sur un autre disque de l'artiste (l'album d'un single, une compilation)."
    private static let soundCloudFooter = "Remixes, edits, mixtapes, artistes indépendants : les titres de SoundCloud apparaissent dans la recherche, et un titre du catalogue sans torrent est lu depuis SoundCloud quand son artiste l'y a publié. Sans compte. Les titres de label réservés aux abonnés SoundCloud Go (extraits de 30 s ou protégés) sont ignorés. Écoute seulement, pas de téléchargement dans la bibliothèque."
    private static let audiomackIntro = "Rap, afro, dancehall, électro indépendante : les titres d'Audiomack apparaissent dans la recherche, et un titre du catalogue sans torrent est lu depuis Audiomack quand son artiste l'y a publié. Écoute seulement, jamais de téléchargement dans la bibliothèque. "
    #if os(tvOS)
    /// No pasting on Apple TV; an iPhone nearby offers its keyboard instead.
    private static let audiomackFooter = audiomackIntro + "Demandez une clé d'API à Audiomack (audiomack.com/data-api/docs, page Contact), puis saisissez ici sa clé et son secret (le clavier de votre iPhone peut servir) ; ils restent dans le trousseau de cet appareil."
    #else
    private static let audiomackFooter = audiomackIntro + "Demandez une clé d'API à Audiomack (audiomack.com/data-api/docs, page Contact) et collez ici sa clé et son secret ; ils restent dans le trousseau de cet appareil."
    #endif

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
        ("Bitsearch", "index"),
    ]
}

extension SourceStartMode {
    /// The choice in Réglages › Sources.
    var label: String {
        #if os(tvOS)
        switch self {
        case .firstReadyKeepTorrent: return "Le premier prêt, torrent gardé en cache"
        case .firstReadyThenSwitch: return "Le premier prêt, puis passage au torrent"
        case .firstReadyOnly: return "Le premier prêt uniquement"
        }
        #else
        // Short enough for the iPhone's menu picker, which cut the longer
        // ones in the middle; the footer explains each.
        switch self {
        case .firstReadyKeepTorrent: return "Premier prêt, torrent gardé"
        case .firstReadyThenSwitch: return "Premier prêt, puis torrent"
        case .firstReadyOnly: return "Premier prêt uniquement"
        }
        #endif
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
