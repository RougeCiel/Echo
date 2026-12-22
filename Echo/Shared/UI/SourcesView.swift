import EchoKit
import SwiftUI

/// Réglages › Sources: the built-in torrent indexes, YouTube (on or off, how it
/// races the torrents) and SoundCloud.
struct SourcesView: View {
    @State private var settings = SourceSettings.shared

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
        }
        .formStyle(.grouped)
        .settingsFormLayout()
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
        .background(Mono.background.ignoresSafeArea())
        .settingsPage("Sources", symbol: "antenna.radiowaves.left.and.right",
                      intro: "Où Echo trouve la musique : les index de torrents intégrés, puis YouTube et SoundCloud si vous les activez.")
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

    private var youtubeFooter: String {
        guard settings.youtubeFallback else {
            return "Désactivé : seuls les torrents et les sources directes lisent les titres."
        }
        let file = "Un titre lu depuis YouTube est enregistré en fichier M4A sur l'appareil, sans réencodage : égaliseur, normalisation, fondu enchaîné et AutoMix s'y appliquent, et il se télécharge quand aucun torrent ne l'a."
        return "Au lancement d'un titre, les torrents et YouTube se chargent en parallèle : le premier prêt est lu. YouTube est en AAC, environ 128 kbit/s ; un torrent est souvent sans perte (FLAC). "
            + settings.startMode.detail + " Le titre suivant est préparé pendant l'écoute, avec si besoin son fichier YouTube en secours. " + file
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
