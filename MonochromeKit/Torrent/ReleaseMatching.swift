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
        let artist = TextNormalizer.normalize(release.artists.first?.name ?? "")
        let isVariousArtists = release.kind == .compilation || artist.contains("various")
        if !artist.isEmpty, name.contains(artist) {
            score += 50
        } else if !isVariousArtists {
            return -.infinity
        }

        // Title: share of its words found in the torrent name; whole title +30.
        let title = TextNormalizer.normalize(TextNormalizer.strippingEditionNoise(release.title))
        let titleWords = TextNormalizer.words(title)
        if !titleWords.isEmpty {
            let found = titleWords.filter { name.contains($0) }.count
            let share = Double(found) / Double(titleWords.count)
            if share < 0.5, !parsed.isCollection { return -.infinity }
            score += 80 * share
            if name.contains(title) { score += 30 }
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

    public static func words(_ normalized: String) -> [String] {
        normalized.split(separator: " ").map(String.init).filter { !stopWords.contains($0) }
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
