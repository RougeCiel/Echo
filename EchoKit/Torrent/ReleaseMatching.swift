import Foundation

/// Ranks the torrents of a search against the catalog release we want to play
/// (the music counterpart of PopcornKit's `ReleaseMatching`).
public enum ReleaseMatching {
    /// The audio quality the user asks for. Sources of the target rank first;
    /// the others stay as fallbacks unless `losslessOnly` rules out lossy ones.
    public enum QualityTarget: String, Sendable, Hashable, CaseIterable, Codable {
        /// 24-bit FLAC / ALAC (bigger files, needs more seeders to stream).
        case hiRes
        /// 16-bit FLAC / ALAC, CD quality.
        case lossless
        /// MP3 320 / V0 or AAC: about a quarter of the data.
        case high
    }

    public struct Preferences: Sendable, Hashable {
        public var target: QualityTarget
        /// Never play an MP3 / AAC release, even when nothing else is found.
        public var losslessOnly: Bool
        public init(target: QualityTarget = .lossless, losslessOnly: Bool = false) {
            self.target = target
            self.losslessOnly = losslessOnly
        }

        static let targetKey = "playback.qualityTarget"
        static let losslessOnlyKey = "playback.losslessOnly"

        /// As saved by `save(to:)`; the defaults when nothing is.
        public static func stored(in defaults: UserDefaults = .standard) -> Preferences {
            Preferences(target: defaults.string(forKey: targetKey).flatMap(QualityTarget.init(rawValue:)) ?? .lossless,
                        losslessOnly: defaults.bool(forKey: losslessOnlyKey))
        }

        public func save(to defaults: UserDefaults = .standard) {
            defaults.set(target.rawValue, forKey: Self.targetKey)
            defaults.set(losslessOnly, forKey: Self.losslessOnlyKey)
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
        // "Lone Justice - Viva Lone Justice" is not by Justice: in "Artist - Album" the artist
        // part may not have other words before the name ("The" aside).
        if let artist = leadArtist, TextNormalizer.artistPartHasOtherName(artist, rawName: c.name) { return -.infinity }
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
        // A pack made before a single or EP came out cannot hold it ("Discography (2002-2011)"
        // for a 2026 single): tried, it only delays the track. Only when it names its span and
        // ends more than a year before (the catalog may date a single by a later re-release);
        // a pack dated by one year ("2023 - EP's Collection") is only tried after the others.
        // Not for an album, whose catalog year may be a reissue's.
        if parsed.isCollection, release.kind == .single || release.kind == .ep, let y = release.year {
            if let end = yearRangeEnd(in: c.name) {
                if y > end + 1 { return -.infinity }
            } else if let year = latestYear(in: c.name), y > year + 1 {
                score -= 30
            }
        }

        // Format.
        guard parsed.format.isNativelyPlayable else { return -.infinity }
        let isLossy = parsed.format == .mp3 || parsed.format == .aac
        if isLossy, preferences.losslessOnly { return -.infinity }
        score += formatScore(parsed, target: preferences.target)

        if parsed.isMultichannel { return -.infinity } // another mix, often DTS/AC3 in WAV
        if parsed.isVinyl { score -= 15 }
        // Played through its CUE sheet (a time range of the image): fine, but per-track
        // files switch faster and need no sheet.
        if parsed.isSingleImage { score -= 5 }
        if parsed.isCollection { score -= 20 }  // bigger, slower metadata, file match required

        // Size sanity: a stereo album is rarely over 2.5 GB unless hi-res or a collection.
        if c.size > 2_500_000_000, !parsed.isCollection, parsed.bitDepth != 24 { score -= 30 }

        // Health.
        score += health(c.seeders)
        return score
    }

    /// The points for a torrent's seeders: up to 40, from about 180 seeders.
    static func health(_ seeders: Int) -> Double { min(40, log2(Double(max(0, seeders)) + 1) * 8) }

    /// Seeders enough to download the next track's file in the minutes before it plays.
    public static let prefetchSeeders = 5

    /// The ranking for the next track, prepared while the current one plays: with
    /// minutes ahead, seeders past `prefetchSeeders` no longer count, so the best
    /// encoding for the target comes first (a FLAC before a better-seeded MP3),
    /// while a torrent with fewer seeders still loses points. The current track
    /// keeps `rank`'s order (the first one ready plays). Ties keep that order.
    public static func prefetchOrder(_ ranked: [Ranked]) -> [Ranked] {
        let cap = health(prefetchSeeders)
        return ranked.enumerated()
            .map { (n: $0.offset, r: $0.element,
                    s: $0.element.score - health($0.element.candidate.seeders) + min(health($0.element.candidate.seeders), cap)) }
            .sorted { $0.s != $1.s ? $0.s > $1.s : $0.n < $1.n }
            .map(\.r)
    }
}

extension ReleaseMatching {
    /// A year: not part of a longer number, nor a decade ("2000s", "90's"), nor a "best of" ("Best of 2000").
    private static let yearPattern = try? NSRegularExpression(
        pattern: #"(?i)(?<!\d)(?<!\bof )(19[5-9]\d|20[0-4]\d)(?!\d|'?s\b)"#)
    /// A span of years: "(2002-2011)", "1997 – 2013".
    private static let yearRangePattern = try? NSRegularExpression(
        pattern: #"(?<!\d)(?:19[5-9]\d|20[0-4]\d)\s*[-–—]\s*(19[5-9]\d|20[0-4]\d)(?!\d)"#)

    /// The latest year a torrent name mentions, nil when none.
    static func latestYear(in name: String) -> Int? {
        years(yearPattern, in: name).max()
    }

    /// The end of the latest span of years a torrent name gives ("(2002-2011)" → 2011), nil when none.
    static func yearRangeEnd(in name: String) -> Int? {
        years(yearRangePattern, in: name).max()
    }

    private static func years(_ re: NSRegularExpression?, in name: String) -> [Int] {
        guard let re else { return [] }
        return re.matches(in: name, range: NSRange(name.startIndex..., in: name))
            .compactMap { Range($0.range(at: 1), in: name).flatMap { Int(name[$0]) } }
    }

    /// Points for the encoding, by how close it is to the target. The spread
    /// (up to 40) outweighs health differences between decent sources but not
    /// a dead torrent against a healthy one.
    static func formatScore(_ parsed: ParsedReleaseName, target: QualityTarget) -> Double {
        let highLossy = parsed.format == .aac || (parsed.bitrate ?? 0) >= 245
        switch (parsed.format, target) {
        case (.flac, _), (.alac, _):
            let hiRes = parsed.bitDepth == 24
            switch target {
            case .hiRes: return hiRes ? 40 : 25
            case .lossless: return hiRes ? 25 : 30
            case .high: return hiRes ? 0 : 15
            }
        case (.mp3, .high), (.aac, .high): return highLossy ? 40 : 15
        case (.mp3, _): return highLossy ? 20 : 5
        case (.aac, _): return 12
        case (.wav, _): return 5
        default: return 0
        }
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

    /// The part of `rawName` before its first " - " names another artist that ends with or
    /// contains `artist` after other words ("Lone Justice" for "Justice"). False when there is
    /// no such part, or it starts with the name (a collaboration, "Justice & Simian").
    static func artistPartHasOtherName(_ artist: String, rawName: String) -> Bool {
        let stripped = rawName.replacingOccurrences(of: #"^(\s*[\[\(\{][^\]\)\}]*[\]\)\}])+"#, with: "", options: .regularExpression)
        guard let dash = stripped.range(of: " - ") else { return false }
        let part = normalize(String(stripped[..<dash.lowerBound])).split(separator: " ").map(String.init)
        let parts = artist.split(separator: " ").map(String.init)
        guard let r = phraseRange(parts, in: part), r.lowerBound > 0 else { return false }
        return !part[..<r.lowerBound].allSatisfy { $0 == "the" }
    }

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
            // The whole credit at any length ("Grand Theft Auto VI: The Album" by Grand Theft
            // Auto VI), a composer's surname up to three words.
            if !prefix.isEmpty, credited.contains(prefix)
                || (prefix.split(separator: " ").count <= 3 && credited.contains(where: { $0.hasSuffix(" " + prefix) })) {
                t = String(t[t.index(after: colon)...])
            }
        }
        let catalogNumber = #"(?i)[,;]?\s*\b(bwv|hwv|kv|hob|rv|wwv|op\.?|opus|k\.|d\.)\s*[\d:]+[a-z]?(\s*,?\s*(no\.?|nr\.?)\s*\d+)?"#
        t = t.replacingOccurrences(of: catalogNumber, with: " ", options: .regularExpression)
        let cleaned = t.trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? title : cleaned
    }

    /// One song across its releases: artist and title without edition noise,
    /// "Radio Edit", "Original Mix" or "Remastered" ("Starlight (Radio Edit)"
    /// on the single = "Starlight" on the album).
    public static func songKey(title: String, artist: String?) -> String {
        let t = strippingDefaultVersion(normalize(strippingEditionNoise(title)))
        return "\(normalize(artist ?? ""))|\(t)"
    }

    /// `songKey` for a list to listen to: an extended mix is the same song
    /// again. (Not to match files: their lengths differ.)
    public static func listeningKey(title: String, artist: String?) -> String {
        songKey(title: title, artist: artist)
            .replacingOccurrences(of: #"(?<=\S) extended( mix| version| edit)?$"#, with: "", options: .regularExpression)
    }

    /// A normalized title without the words naming the version a song is known by
    /// ("radio edit", "original mix", "remastered 2011"): other releases and file
    /// names often leave them out.
    public static func strippingDefaultVersion(_ normalized: String) -> String {
        normalized
            .replacingOccurrences(of: #"\b(radio edit|radio version|original mix|single version|album version|remaster(ed)?( \d{4})?)\b"#,
                                  with: "", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
    }

    /// Drops "(Deluxe Edition)", "[Remastered 2011]", "(feat. X)", "- Single", "[From X]"… for matching.
    public static func strippingEditionNoise(_ s: String) -> String {
        var t = s
        let patterns = [
            #"\s*[\(\[][^\)\]]*(deluxe|edition|remaster|expanded|anniversary|bonus|version|feat\.?|featuring|with )[^\)\]]*[\)\]]"#,
            #"\s+-\s+(single|ep)$"#,
            // "Say My Name EP", "EGO DEATH (EP)": the kind, not the title.
            #"\s*[\(\[](single|ep)[\)\]]"#,
            #"\s+ep$"#,
            // Soundtrack attribution: "[From GTAVI: Original Score]", "(From \"Jaws\")".
            #"\s*[\(\[]\s*from\s+[^\)\]]+[\)\]]"#,
        ]
        for p in patterns {
            t = t.replacingOccurrences(of: p, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return t
    }
}
