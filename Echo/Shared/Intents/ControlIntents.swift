#if os(iOS) || os(macOS)
import AppIntents
#if !WIDGET_EXTENSION
import EchoKit
#endif

// Compiled into the app and the widget extension: the Control Center
// controls run these in the app's process (they are audio playback intents).

/// The mixes a control (or a shortcut) can start.
enum MixKind: String, AppEnum {
    case forYou, liked, discovery, genre

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mix"
    static let caseDisplayRepresentations: [MixKind: DisplayRepresentation] = [
        .forYou: DisplayRepresentation(title: "Mix pour vous", subtitle: "La radio de votre artiste favori",
                                       image: .init(systemName: "sparkles")),
        .liked: DisplayRepresentation(title: "Titres aimés", subtitle: "Dans un nouvel ordre",
                                      image: .init(systemName: "heart.fill")),
        .discovery: DisplayRepresentation(title: "Découvertes", subtitle: "Des artistes nouveaux pour vous",
                                          image: .init(systemName: "safari")),
        .genre: DisplayRepresentation(title: "Genre favori", subtitle: "Ses titres du moment",
                                      image: .init(systemName: "guitars.fill")),
    ]

    var title: String {
        switch self {
        case .forYou: return "Mix pour vous"
        case .liked: return "Titres aimés"
        case .discovery: return "Découvertes"
        case .genre: return "Genre favori"
        }
    }

    var symbol: String {
        switch self {
        case .forYou: return "sparkles"
        case .liked: return "heart.fill"
        case .discovery: return "safari"
        case .genre: return "guitars.fill"
        }
    }
}

enum MixFailure: Error, CustomLocalizedStringResourceConvertible {
    case nothing(String)
    var localizedStringResource: LocalizedStringResource {
        switch self { case .nothing(let message): return "\(message)" }
    }
}

/// Starts a mix made from the listener's tastes.
struct PlayMixIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Lancer un mix"
    static let description = IntentDescription("Lance un mix fait d'après vos goûts.")

    @Parameter(title: "Mix", default: .forYou)
    var mix: MixKind

    init() {}
    init(mix: MixKind) { self.mix = mix }

    static var parameterSummary: some ParameterSummary { Summary("Lancer \(\.$mix)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        let player = PlayerController.shared
        let library = LibraryStore.shared.library
        let profile = TasteStore.shared.profile
        let liked = library.likedTracks.map(\.item)
        switch mix {
        case .forYou:
            if let artist = profile.topArtists(1).first {
                player.startRadio(artist: artist)
            } else if !liked.isEmpty {
                player.playShuffled(liked)
            } else {
                throw MixFailure.nothing("Écoutez quelques titres d'abord : le mix part de vos goûts.")
            }
        case .liked:
            guard !liked.isEmpty else { throw MixFailure.nothing("Aucun titre aimé.") }
            player.playShuffled(liked)
        case .discovery:
            // An artist close to a favourite, new to the listener.
            let known = Recommender.known(library)
            var picks: [ArtistSummary] = []
            for seed in profile.topArtists(3) {
                let related = (try? await Catalog.shared.relatedArtists(of: seed.id)) ?? []
                picks += related.filter { !known.contains($0.id) }
                if picks.count >= 5 { break }
            }
            guard let pick = picks.prefix(5).randomElement() else {
                throw MixFailure.nothing("Pas encore assez d'écoutes pour proposer des découvertes.")
            }
            player.startRadio(artist: ArtistRef(id: pick.id, name: pick.name))
        case .genre:
            guard let genre = profile.genres.first?.item else {
                throw MixFailure.nothing("Pas encore de genre favori.")
            }
            let tracks = (try? await Catalog.shared.genreFeed(id: genre).tracks) ?? []
            guard !tracks.isEmpty else { throw MixFailure.nothing("Ce genre ne répond pas pour l'instant.") }
            player.playShuffled(tracks)
        }
        #endif
        return .result()
    }
}

#if os(iOS)
/// The control kinds, shared so the app can ask for a refresh.
enum ControlKinds {
    static let mix = "com.monochrome.ios.control.mix"
    static let playPause = "com.monochrome.ios.control.playpause"
}

/// The control's choice of mix, set when it is added.
@available(iOS 18.0, *)
struct MixControlConfiguration: ControlConfigurationIntent {
    static let title: LocalizedStringResource = "Mix"

    @Parameter(title: "Mix", default: .forYou)
    var mix: MixKind
}

/// Plays or pauses, to a state: the Control Center toggle.
@available(iOS 18.0, *)
struct SetPlaybackIntent: SetValueIntent, AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Lecture / Pause"
    static let isDiscoverable = false

    @Parameter(title: "En lecture")
    var value: Bool

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        let player = PlayerController.shared
        if value != player.isPlaying { player.togglePlayPause() }
        #endif
        return .result()
    }
}
#endif
#endif
