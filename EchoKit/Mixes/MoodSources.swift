import Foundation

/// The catalog's mood radios (Deezer `/radio/lists`, checked 2026-12-13),
/// each with the energy its tracks lean to. Radios only: editorial playlists
/// live in editors' accounts, whose ids change.
public enum MoodSources {
    /// Never 44784 "Energy Boost": an old web radio of little-known tracks.
    public static func radios(for mood: MixRequest.Mood) -> [(id: String, energy: Double)] {
        switch mood {
        case .energy: return [("36901", 0.88), ("38235", 0.85)]                    // Sport, Coup de boost
        case .goodMood: return [("39041", 0.70), ("37665", 0.65), ("37645", 0.60)] // Happy hour, Réveil ensoleillé, Après-midi d'été
        case .party: return [("36871", 0.82), ("37151", 0.70)]                     // Soirée, Hits
        case .chill: return [("37121", 0.25), ("38435", 0.20), ("37675", 0.30), ("38955", 0.12)] // Détente, Pause acoustique, Café lounge, Zen
        case .focus: return [("38225", 0.30), ("38955", 0.12)]                     // Concentration, Zen
        case .melancholy: return [("39051", 0.30), ("38385", 0.30)]                // Mélancolie, Jour de pluie
        }
    }
}
