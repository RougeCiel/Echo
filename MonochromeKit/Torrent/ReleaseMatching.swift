import Foundation

/// Ranks the torrents of a search against the catalog release we want to play
/// (the music counterpart of PopcornKit's `ReleaseMatching`).
public enum ReleaseMatching {
    public struct Preferences: Sendable, Hashable {
        /// Prefer 24-bit releases when they have enough seeders (bigger files).
        public var preferHiRes = false
        /// Allow lossy releases (MP3 / AAC) at all.
        public var allowLossy = true
        public init(preferHiRes: Bool = false, allowLossy: Bool = true) {
            self.preferHiRes = preferHiRes
            self.allowLossy = allowLossy
        }
    }

    public struct Ranked: Sendable, Hashable {
        public let candidate: TorrentCandidate
        public let score: Double
    }

    /// Below this a candidate is not tried at all.
    public static let threshold: Double = 60

    public static func rank(_ candidates: [TorrentCandidate], for release: Release,
                            preferences: Preferences = .init()) -> [Ranked] {
        var seen = Set<String>()
        return candidates
            .filter { seen.insert($0.infoHash).inserted }
            .map { Ranked(candidate: $0, score: score($0, for: release, preferences: preferences)) }
            .filter { $0.score >= threshold }
            .sorted { $0.score > $1.score }
    }

    public static func score(_ c: TorrentCandidate, for release: Release, preferences: Preferences = .init()) -> Double {
        guard c.seeders > 0 else { return -.infinity }
        let parsed = c.parsed
        let name = TextNormalizer.normalize(c.name)
        var score: Double = 0

        // Artist: required unless the release is a various-artists compilation.
        // Any credited artist counts (a classical release credits the composer
        // first, torrents name the performer); whole words only ("Jul" is not
        // "July"), in any order ("Hikaru Utada" = "Utada Hikaru").
        let credited = release.artists.map { TextNormalizer.normalize($0.name) }.filter { !$0.isEmpty }
        let isVariousArtists = release.kind == .compilation || (credited.first ?? "various").contains("various")
        var tokens = name.split(separator: " ").map(String.init)
        let matched = credited.filter { TextNormalizer.containsName($0, in: tokens) }
        let leadArtist = matched.first
        if let artist = leadArtist {
            score += 50
            if matched.count > 1 { score += 10 }
            tokens = TextNormalizer.removingName(artist, from: tokens) // the title is looked for in the rest
        } else if !isVariousArtists {
            return -.infinity
        }

        // Title: share of its distinctive words found in the torrent name
        // ("Currents B-Sides & Remixes" is not "The Slow Rush B-Sides & Remixes");
        // whole title +30.
        let title = TextNormalizer.normalize(TextNormalizer.matchingTitle(release.title, artists: release.artists.map(\.name)))
        let allTitleWords = TextNormalizer.words(title)
        let distinctive = allTitleWords.filter { !TextNormalizer.genericTitleWords.contains($0) }
        let titleWords = distinctive.isEmpty ? allTitleWords : distinctive
        if !titleWords.isEmpty {
            let found = titleWords.filter { tokens.contains($0) }.count
            let share = Double(found) / Double(titleWords.count)
            if share < 0.5 {
                // Only a pack of the artist may lack the title, and it must be
                // named after them ("Ghost" is not "Ghost in the Shell … Collection").
                guard parsed.isCollection,
                      leadArtist.map({ TextNormalizer.startsWithName($0, c.name) }) ?? false else { return -.infinity }
            }
            score += 80 * share
            if (" " + tokens.joined(separator: " ") + " ").contains(" " + title + " ") { score += 30 }
        }

        if let y = release.year, let ty = parsed.year {
            if y == ty { score += 10 } else if !parsed.isCollection { score -= 15 }
        }

        // Format.
        guard parsed.format.isNativelyPlayable else { return -.infinity }
        switch parsed.format {
        case .flac, .alac:
            score += 30
            if parsed.bitDepth == 24 { score += preferences.preferHiRes ? 10 : -10 }
        case .mp3:
            guard preferences.allowLossy else { return -.infinity }
            score += (parsed.bitrate ?? 0) >= 245 ? 20 : 5
        case .aac:
            guard preferences.allowLossy else { return -.infinity }
            score += 12
        case .wav: score += 5
        default: break
        }

        if parsed.isMultichannel { return -.infinity } // another mix, often DTS/AC3 in WAV
        if parsed.isVinyl { score -= 15 }
        // Played through its CUE sheet (a time range of the image): fine, but per-track
        // files switch faster and need no sheet.
        if parsed.isSingleImage { score -= 5 }
        if parsed.isCollection { score -= 20 }  // bigger, slower metadata, file match required

        // Size sanity: a stereo album is rarely over 2.5 GB unless hi-res or a collection.
        if c.size > 2_500_000_000, !parsed.isCollection, parsed.bitDepth != 24 { score -= 30 }

        // Health.
        score += min(40, log2(Double(c.seeders) + 1) * 8)
        return score
    }
}

/// Text normalization shared by release and file matching.
public enum TextNormalizer {
    /// Lowercase, no diacritics, "&" → "and", every non-alphanumeric run → one space.
    public static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: .init(identifier: "en"))
            .lowercased()
            .replacingOccurrences(of: "&", with: " and ")
        var out = ""
        var lastWasSpace = true
        for ch in folded {
            if ch.isLetter || ch.isNumber {
                out.append(ch)
                lastWasSpace = false
            } else if !lastWasSpace {
                out.append(" ")
                lastWasSpace = true
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    static let stopWords: Set<String> = ["the", "a", "an", "of", "and", "feat", "ft", "featuring", "le", "la", "les", "de"]

    /// `name` (normalized) is in `tokens` as consecutive whole words, or, for
    /// a name of several words, as all of its significant words in any order.
    public static func containsName(_ name: String, in tokens: [String]) -> Bool {
        let parts = name.split(separator: " ").map(String.init)
        guard !parts.isEmpty else { return false }
        if phraseRange(parts, in: tokens) != nil { return true }
        let significant = words(name)
        return parts.count > 1 && !significant.isEmpty && significant.allSatisfy(tokens.contains)
    }

    /// `tokens` without one occurrence of `name` (as matched by `containsName`).
    public static func removingName(_ name: String, from tokens: [String]) -> [String] {
        let parts = name.split(separator: " ").map(String.init)
        var out = tokens
        if let r = phraseRange(parts, in: tokens) {
            out.removeSubrange(r)
        } else {
            for w in words(name) { if let i = out.firstIndex(of: w) { out.remove(at: i) } }
        }
        return out
    }

    private static func phraseRange(_ parts: [String], in tokens: [String]) -> Range<Int>? {
        guard !parts.isEmpty, tokens.count >= parts.count else { return nil }
        for i in 0...(tokens.count - parts.count) where Array(tokens[i..<(i + parts.count)]) == parts {
            return i..<(i + parts.count)
        }
        return nil
    }

    /// Title words that say nothing about which release it is.
    static let genericTitleWords: Set<String> = [
        "b", "side", "sides", "remix", "remixes", "remixed", "mix", "mixes", "edit", "live", "acoustic",
        "version", "versions", "edition", "deluxe", "remaster", "remastered", "vol", "volume", "part", "pt",
        "ep", "single", "lp", "instrumental", "instrumentals", "original", "soundtrack", "ost", "music",
        "songs", "session", "sessions", "demo", "demos", "radio", "extended", "complete", "best", "hits",
        "greatest", "collection", "in", "on", "to", "for", "my", "is", "i", "you", "me",
    ]

    /// `rawName` begins with `artist` (normalized), once leading tags such as
    /// "[ambient, classical] (2018)" or "[ Torrent911.cc ]" are skipped.
    static func startsWithName(_ artist: String, _ rawName: String) -> Bool {
        let stripped = rawName.replacingOccurrences(of: #"^(\s*[\[\(\{][^\]\)\}]*[\]\)\}])+"#, with: "", options: .regularExpression)
        let tokens = normalize(stripped).split(separator: " ").map(String.init)
        let parts = artist.split(separator: " ").map(String.init)
        if tokens.starts(with: parts) { return true }
        // "Utada Hikaru - Discography" for "Hikaru Utada".
        return parts.count > 1 && Set(tokens.prefix(parts.count)) == Set(parts)
    }

    public static func words(_ normalized: String) -> [String] {
        normalized.split(separator: " ").map(String.init).filter { !stopWords.contains($0) }
    }

    /// The part of a release title torrents actually carry: no edition noise,
    /// no "Composer:" prefix when the composer is credited, no catalog numbers
    /// ("Bach: Goldberg Variations, BWV 988" → "Goldberg Variations").
    public static func matchingTitle(_ title: String, artists: [String]) -> String {
        var t = strippingEditionNoise(title)
        if let colon = t.firstIndex(of: ":") {
            let prefix = normalize(String(t[..<colon]))
            let credited = artists.map(normalize)
            if !prefix.isEmpty, prefix.split(separator: " ").count <= 3,
               credited.contains(where: { $0 == prefix || $0.hasSuffix(" " + prefix) }) {
                t = String(t[t.index(after: colon)...])
            }
        }
        let catalogNumber = #"(?i)[,;]?\s*\b(bwv|hwv|kv|hob|rv|wwv|op\.?|opus|k\.|d\.)\s*[\d:]+[a-z]?(\s*,?\s*(no\.?|nr\.?)\s*\d+)?"#
        t = t.replacingOccurrences(of: catalogNumber, with: " ", options: .regularExpression)
        let cleaned = t.trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? title : cleaned
    }

    /// Drops "(Deluxe Edition)", "[Remastered 2011]", "(feat. X)", "- Single"… for matching.
    public static func strippingEditionNoise(_ s: String) -> String {
        var t = s
        let patterns = [
            #"\s*[\(\[][^\)\]]*(deluxe|edition|remaster|expanded|anniversary|bonus|version|feat\.?|featuring|with )[^\)\]]*[\)\]]"#,
            #"\s+-\s+(single|ep)$"#,
        ]
        for p in patterns {
            t = t.replacingOccurrences(of: p, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return t
    }
}
