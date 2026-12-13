#if os(iOS) || os(macOS)
import AppIntents
import EchoKit

/// One of the library's playlists, for Shortcuts and Siri.
struct PlaylistEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Playlist"
    static let defaultQuery = PlaylistQuery()

    let id: UUID
    let name: String
    let count: Int

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(count) titres")
    }
}

struct PlaylistQuery: EntityStringQuery {
    @MainActor
    private var all: [PlaylistEntity] {
        LibraryStore.shared.library.playlists.map { PlaylistEntity(id: $0.id, name: $0.name, count: $0.tracks.count) }
    }

    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [PlaylistEntity] {
        all.filter { identifiers.contains($0.id) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [PlaylistEntity] {
        all.filter { $0.name.localizedCaseInsensitiveContains(string) }
    }

    @MainActor
    func suggestedEntities() async throws -> [PlaylistEntity] { all }
}

enum IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    case empty(String)
    var localizedStringResource: LocalizedStringResource {
        switch self { case .empty(let what): "\(what)" }
    }
}

struct PlayPlaylistIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Lire une playlist"
    static let description = IntentDescription("Lit une playlist de la bibliothèque.")

    @Parameter(title: "Playlist") var playlist: PlaylistEntity
    @Parameter(title: "Aléatoire", default: false) var shuffled: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Lire \(\.$playlist)") { \.$shuffled }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let tracks = LibraryStore.shared.library.playlists.first(where: { $0.id == playlist.id })?.tracks,
              !tracks.isEmpty else { throw IntentFailure.empty("Cette playlist est vide.") }
        shuffled ? PlayerController.shared.playShuffled(tracks) : PlayerController.shared.play(tracks)
        return .result()
    }
}

struct PlayLikedIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Lire les titres aimés"

    @MainActor
    func perform() async throws -> some IntentResult {
        let tracks = LibraryStore.shared.library.likedTracks.map(\.item)
        guard !tracks.isEmpty else { throw IntentFailure.empty("Aucun titre aimé.") }
        PlayerController.shared.playShuffled(tracks)
        return .result()
    }
}

struct PlayDownloadsIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Lire les téléchargements"
    static let description = IntentDescription("Lit en aléatoire les albums téléchargés, sans réseau.")

    @MainActor
    func perform() async throws -> some IntentResult {
        let tracks = DownloadManager.shared.library.releases.flatMap(\.playableTracks)
        guard !tracks.isEmpty else { throw IntentFailure.empty("Aucun téléchargement.") }
        PlayerController.shared.playShuffled(tracks)
        return .result()
    }
}

struct EchoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayLikedIntent(),
                    phrases: ["Lis mes titres aimés dans \(.applicationName)", "Mets mes favoris sur \(.applicationName)"],
                    shortTitle: "Titres aimés", systemImageName: "heart.fill")
        AppShortcut(intent: PlayPlaylistIntent(),
                    phrases: ["Lis \(\.$playlist) dans \(.applicationName)", "Mets la playlist \(\.$playlist) sur \(.applicationName)"],
                    shortTitle: "Lire une playlist", systemImageName: "music.note.list")
        AppShortcut(intent: PlayMixIntent(),
                    phrases: ["Lance un mix dans \(.applicationName)", "Lance \(\.$mix) dans \(.applicationName)"],
                    shortTitle: "Lancer un mix", systemImageName: "sparkles")
        AppShortcut(intent: PlayDownloadsIntent(),
                    phrases: ["Lis mes téléchargements dans \(.applicationName)"],
                    shortTitle: "Téléchargements", systemImageName: "arrow.down.circle")
        AppShortcut(intent: TogglePlaybackIntent(),
                    phrases: ["Pause dans \(.applicationName)", "Reprends \(.applicationName)"],
                    shortTitle: "Lecture / Pause", systemImageName: "playpause.fill")
        AppShortcut(intent: NextTrackIntent(),
                    phrases: ["Titre suivant dans \(.applicationName)"],
                    shortTitle: "Titre suivant", systemImageName: "forward.fill")
    }
}
#endif
