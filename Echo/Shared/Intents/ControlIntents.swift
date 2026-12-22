#if os(iOS) || os(macOS)
import AppIntents
#if !WIDGET_EXTENSION
import EchoKit
#endif

// Compiled into the app and the widget extension: the Control Center
// controls run these in the app's process (they are audio playback intents).

/// The mixes a control (or a shortcut) can start. The raw values are stored
/// in the controls already added: never renamed. The made-for-you mixes use
/// `PersonalMix.Kind`'s raw values.
enum MixKind: String, AppEnum {
    case forYou, onRepeat, favorites, energy, chill, fresh, discovery, genre, liked

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mix"
    static let caseDisplayRepresentations: [MixKind: DisplayRepresentation] = [
        .forYou: DisplayRepresentation(title: "Mix pour vous", subtitle: "La radio de votre artiste favori",
                                       image: .init(systemName: "sparkles")),
        .onRepeat: DisplayRepresentation(title: "En boucle", subtitle: "Vos titres du moment",
                                         image: .init(systemName: "repeat")),
        .favorites: DisplayRepresentation(title: "Favoris", subtitle: "Vos titres préférés",
                                          image: .init(systemName: "star.fill")),
        .energy: DisplayRepresentation(title: "Énergie", subtitle: "Pour bouger",
                                       image: .init(systemName: "bolt.fill")),
        .chill: DisplayRepresentation(title: "Détente", subtitle: "Pour ralentir",
                                      image: .init(systemName: "leaf.fill")),
        .fresh: DisplayRepresentation(title: "Nouveautés", subtitle: "Les sorties de vos artistes",
                                      image: .init(systemName: "calendar.badge.plus")),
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
        case .onRepeat: return "En boucle"
        case .favorites: return "Favoris"
        case .energy: return "Énergie"
        case .chill: return "Détente"
        case .fresh: return "Nouveautés"
        case .liked: return "Titres aimés"
        case .discovery: return "Découvertes"
        case .genre: return "Genre favori"
        }
    }

    var symbol: String {
        switch self {
        case .forYou: return "sparkles"
        case .onRepeat: return "repeat"
        case .favorites: return "star.fill"
        case .energy: return "bolt.fill"
        case .chill: return "leaf.fill"
        case .fresh: return "calendar.badge.plus"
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
        case .onRepeat, .favorites, .energy, .chill, .fresh:
            // The latest « Faits pour vous » mix, as made in the app.
            guard let kind = PersonalMix.Kind(rawValue: mix.rawValue) else {
                throw MixFailure.nothing("Ce mix n'est pas encore prêt. Ouvrez Echo une fois pour le préparer.")
            }
            do {
                try await MixStore.shared.playForIntent(kind)
            } catch {
                throw MixFailure.nothing(error.localizedDescription)
            }
        case .liked:
            guard !liked.isEmpty else { throw MixFailure.nothing("Aucun titre aimé.") }
            player.playShuffled(liked)
        case .discovery:
            if MixStore.shared.ready(.discover) != nil {
                do { try await MixStore.shared.playForIntent(.discover) } catch { throw MixFailure.nothing(error.localizedDescription) }
                return .result()
            }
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
