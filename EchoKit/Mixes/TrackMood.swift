import Foundation

/// How intense a track is likely to be, from cheap clues only: its genre, a
/// mood radio it came from, words of its title, the names of the
/// listener's playlists holding it. Each clue is unsure, so the estimate is
/// pulled toward neutral (0.5) unless several agree: Pop alone must not pass
/// for energetic, nor Jazz for calm.
public enum TrackMood {
    /// One clue: `e` from 0 (calm) to 1 (intense), trusted `c` (0…1).
    public struct Evidence: Equatable, Sendable {
        public var e: Double
        public var c: Double

        public init(e: Double, c: Double) {
            self.e = e
            self.c = c
        }
    }

    public struct Estimate: Equatable, Sendable {
        public var energy: Double
        public var confidence: Double
        /// A strong calm clue: never in energy, party or good mood.
        public var vetoUp: Bool
        /// A strong intense clue: never in chill, focus or melancholy.
        public var vetoDown: Bool

        public init(energy: Double, confidence: Double, vetoUp: Bool, vetoDown: Bool) {
            self.energy = energy
            self.confidence = confidence
            self.vetoUp = vetoUp
            self.vetoDown = vetoDown
        }
    }

    /// C = 1 − Π(1 − cᵢ), e = Σcᵢeᵢ / Σcᵢ (0.5 without clues), ê = 0.5 + (e − 0.5)·C.
    public static func estimate(_ ev: [Evidence]) -> Estimate {
        var miss = 1.0, weighted = 0.0, total = 0.0
        var up = false, down = false
        for x in ev where x.e.isFinite && x.c.isFinite {
            let c = min(max(x.c, 0), 1), e = min(max(x.e, 0), 1)
            miss *= 1 - c
            weighted += c * e
            total += c
            if c >= 0.4 && e <= 0.35 { up = true }
            if c >= 0.4 && e >= 0.65 { down = true }
        }
        let confidence = 1 - miss
        let e = total > 0 ? weighted / total : 0.5
        return Estimate(energy: 0.5 + (e - 0.5) * confidence, confidence: confidence, vetoUp: up, vetoDown: down)
    }

    /// The clues about one track. `genre` is its catalog genre if known,
    /// `mood` the mood radio it came from, `playlistHint` from `playlistHints`.
    public static func evidence(for t: Track, genre: String?, mood: MoodHint?, playlistHint: Evidence?) -> [Evidence] {
        var out: [Evidence] = []
        if let genre, let prior = genrePriors[genre] { out.append(prior) }
        if let mood { out.append(Evidence(e: mood.energy, c: mood.confidence)) }
        let text = " " + TextNormalizer.normalize(t.title + " " + (t.releaseTitle ?? "")) + " "
        if calmWords.contains(where: { text.contains(" \($0) ") }) { out.append(Evidence(e: 0.15, c: 0.55)) }
        if text.contains(" slowed ") || text.contains(" reverb ") { out.append(Evidence(e: 0.25, c: 0.40)) }
        if intenseWords.contains(where: { text.contains(" \($0) ") }) { out.append(Evidence(e: 0.82, c: 0.35)) }
        if let playlistHint { out.append(playlistHint) }
        return out
    }

    /// Track id → what the names of the listener's own playlists say
    /// ("Sport", "Soirée", "Chill"…). Big playlists say less about each
    /// track; when a track is in several, the surest clue wins.
    public static func playlistHints(_ library: UserLibrary) -> [String: Evidence] {
        var hints: [String: Evidence] = [:]
        for p in library.playlists where p.isHandMade && !p.tracks.isEmpty {
            let words = TextNormalizer.normalize(p.name).split(separator: " ").map(String.init)
            func says(_ list: [String]) -> Bool {
                words.contains { w in list.contains { w == $0 || ($0.count >= 4 && w.hasPrefix($0)) } }
            }
            let intense = says(intenseNames), calm = says(calmNames)
            guard intense != calm else { continue }
            let hint = Evidence(e: intense ? 0.8 : 0.2, c: 0.30 * min(1, 25 / Double(p.tracks.count)))
            for t in p.tracks where hint.c > (hints[t.id]?.c ?? 0) { hints[t.id] = hint }
        }
        return hints
    }

    /// Not a song to put in a mix: a short interlude, a skit, a karaoke or
    /// tribute copy, or a very long piece (a DJ set) unless `allowLong`.
    /// A duration of 0 is unknown, not short.
    public static func isFiller(_ t: Track, allowLong: Bool) -> Bool {
        if t.duration > 0 && t.duration < 90 { return true }
        if !allowLong && t.duration > longPiece { return true }
        let text = " " + TextNormalizer.normalize(t.title) + " "
        return fillerWords.contains { text.contains(" \($0) ") }
    }

    /// Past this, a DJ set or a long piece (seconds).
    public static let longPiece: TimeInterval = 900

    /// A sped-up, nightcore or slowed copy of a song (title or release), as
    /// short-video apps spread them.
    public static func isEdit(_ t: Track) -> Bool {
        let text = " " + TextNormalizer.normalize(t.title + " " + (t.releaseTitle ?? "")) + " "
        return editWords.contains { text.contains(" \($0) ") }
    }

    /// The listener plays such copies themselves: 3 of their plays and a
    /// tenth of them at least.
    public static func playsEdits(_ library: UserLibrary) -> Bool {
        let edits = library.history.count { isEdit($0.track) }
        return edits >= 3 && Double(edits) >= 0.1 * Double(library.history.count)
    }

    /// A Christmas song (title or release).
    public static func isSeasonal(_ t: Track) -> Bool {
        let words = TextNormalizer.normalize(t.title + " " + (t.releaseTitle ?? "")).split(separator: " ").map(String.init)
        for (i, w) in words.enumerated() {
            if ["christmas", "xmas", "weihnacht", "navidad"].contains(where: { w.hasPrefix($0) }) { return true }
            if w == "noel" || w == "santa" { return true }
            let next = i + 1 < words.count ? words[i + 1] : ""
            if w == "jingle" && next.hasPrefix("bell") { return true }
            if w == "let" && next == "it" && i + 2 < words.count && words[i + 2] == "snow" { return true }
        }
        return false
    }

    // MARK: Tables

    /// Genre priors: what a genre alone says, and how little.
    static let genrePriors: [String: Evidence] = [
        "98": Evidence(e: 0.15, c: 0.40),  // Classique
        "129": Evidence(e: 0.30, c: 0.30), // Jazz
        "466": Evidence(e: 0.30, c: 0.30), // Folk
        "153": Evidence(e: 0.35, c: 0.25), // Blues
        "173": Evidence(e: 0.35, c: 0.20), // Films / jeux vidéo
        "52": Evidence(e: 0.40, c: 0.20),  // Chanson française
        "165": Evidence(e: 0.45, c: 0.20), // R&B
        "144": Evidence(e: 0.45, c: 0.20), // Reggae
        "84": Evidence(e: 0.50, c: 0.15),  // Country
        "85": Evidence(e: 0.50, c: 0.10),  // Alternative
        "169": Evidence(e: 0.50, c: 0.10), // Soul & Funk
        "75": Evidence(e: 0.55, c: 0.10),  // Brésil
        "132": Evidence(e: 0.58, c: 0.15), // Pop
        "106": Evidence(e: 0.62, c: 0.15), // Electro
        "2": Evidence(e: 0.65, c: 0.20),   // Afrique
        "116": Evidence(e: 0.68, c: 0.25), // Rap
        "197": Evidence(e: 0.70, c: 0.25), // Latino
        "152": Evidence(e: 0.72, c: 0.25), // Rock
        "113": Evidence(e: 0.80, c: 0.35), // Dance
        "464": Evidence(e: 0.88, c: 0.40), // Metal
    ]

    /// Normalized: "lo-fi" is "lo fi".
    static let calmWords = ["acoustic", "acoustique", "unplugged", "piano", "lullaby", "berceuse", "sleep", "sommeil",
                            "ambient", "lofi", "lo fi", "chill", "instrumental"]
    static let intenseWords = ["club mix", "extended mix", "vip", "workout", "bass boosted", "sped up", "hardstyle"]
    static let intenseNames = ["sport", "workout", "running", "gym", "muscu", "boost", "motivation", "soiree", "party",
                               "fete", "hype"]
    static let calmNames = ["chill", "detente", "relax", "calme", "dodo", "sleep", "zen", "lounge", "acoustique", "piano",
                            "pluie", "cafe"]
    static let editWords = ["sped up", "speed up", "spedup", "nightcore", "slowed", "tiktok"]
    static let fillerWords = ["intro", "interlude", "skit", "outro", "karaoke", "tribute", "originally performed",
                              "in the style of"]
}
