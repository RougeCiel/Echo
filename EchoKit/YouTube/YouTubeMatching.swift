import Foundation

/// Which search result is the catalog track. A result is rejected unless its
/// title is the track's (accents, case, "feat." and bracketed parts such as
/// "(Official Video)" ignored), one of the track's artists is credited (artists,
/// channel or title), it is not another recording (lyrics, live, cover, remix…
/// unless the catalog title says so too) and its length fits: within
/// max(4 s, 3 %) of the catalog's, or up to 45 s longer for an official video
/// (intros, outros), scored lower. Pure logic.
enum YouTubeMatching {
    /// Words of another recording or of a lyrics/loop upload (normalized).
    static let otherRecordingWords = [
        "lyrics", "lyric", "letra", "paroles", "karaoke", "live", "cover", "remix", "sped up", "speed up", "slowed",
        "reverb", "8d", "nightcore", "instrumental", "1 hour", "hours", "loop", "acoustic", "reaction", "tutorial",
        "mashup", "bass boosted", "tour", "concert", "unplugged", "session", "sessions", "first take",
        // Tribute and karaoke acts' art tracks.
        "made famous", "in the style of", "originally performed", "as performed by", "tribute",
    ]
    /// Presentation words of video titles, dropped before comparing titles.
    static let presentationWords: Set<String> = [
        "official", "officiel", "officielle", "video", "music", "audio", "clip", "visualizer", "visualiser",
        "hd", "hq", "4k", "mv", "remastered", "remaster",
    ]
    /// Extra length an official video may have.
    static let videoOverrun: TimeInterval = 45
    static let minimumTitleSimilarity = 0.7

    static func tolerance(for duration: TimeInterval) -> TimeInterval { max(4, 0.03 * duration) }

    /// The best acceptable result; earlier results win ties.
    static func best(_ results: [YouTubeSearch.Result], for track: Track) -> YouTubeMatch? { ranked(results, for: track).first }

    /// The acceptable results, best first; earlier results win ties.
    static func ranked(_ results: [YouTubeSearch.Result], for track: Track) -> [YouTubeMatch] {
        let accepted = results.compactMap { result in
            score(result, for: track).map {
                YouTubeMatch(videoId: result.videoId, title: result.title, channel: result.channel,
                             duration: result.duration, kind: result.kind, score: $0)
            }
        }
        // Stable: sorted by score, then by position.
        return accepted.enumerated().sorted { ($0.element.score, -$0.offset) > ($1.element.score, -$1.offset) }.map(\.element)
    }

    /// 0–100, nil when rejected.
    static func score(_ result: YouTubeSearch.Result, for track: Track) -> Double? {
        let artists = track.artists.map { TextNormalizer.normalize($0.name) }.filter { !$0.isEmpty }
        guard let lengthScore = lengthScore(result, catalog: track.duration),
              !isOtherRecording(result.title, catalogTitle: track.title, artists: artists) else { return nil }
        let similarity = titleSimilarity(result.title, catalogTitle: track.title, artists: artists)
        guard similarity >= minimumTitleSimilarity else { return nil }
        let credits = TextNormalizer.normalize((result.artists + [YouTubeSearch.artistName(ofChannel: result.channel)])
            .joined(separator: " "))
        let credited = artists.contains { credits.contains(name: $0) }
        // An art track is the credited artist's: in its title only, a tribute act's ("Made Famous by…").
        let inTitle = result.kind != .artTrack && artists.contains { TextNormalizer.normalize(result.title).contains(name: $0) }
        guard credited || inTitle else { return nil }
        let base: Double
        switch result.kind {
        case .artTrack: base = 40
        case .officialVideo: base = 30
        case .upload: base = 15
        }
        return base + 30 * similarity + lengthScore + (credited ? 10 : 0)
    }

    /// 0–20 by how close the length is; nil when it does not fit. An unknown
    /// catalog length accepts any (10).
    static func lengthScore(_ result: YouTubeSearch.Result, catalog: TimeInterval) -> Double? {
        guard let duration = result.duration, duration > 0 else { return nil }
        guard catalog > 0 else { return 10 }
        let tolerance = tolerance(for: catalog)
        let diff = duration - catalog
        if abs(diff) <= tolerance { return 20 - 10 * abs(diff) / tolerance }
        guard result.kind == .officialVideo, diff > 0, diff <= tolerance + videoOverrun else { return nil }
        return 10 * (1 - (diff - tolerance) / videoOverrun)
    }

    /// The title has a word of another recording the catalog title does not
    /// have, or misses one the catalog title has ("Jealous (Bakermat Remix)").
    static func isOtherRecording(_ title: String, catalogTitle: String, artists: [String]) -> Bool {
        let found = " \(TextNormalizer.normalize(title)) "
        let catalog = " \(TextNormalizer.normalize(catalogTitle)) "
        let names = " \(artists.joined(separator: " ")) "
        return otherRecordingWords.contains { word in
            let w = " \(word) "
            let inCatalog = catalog.contains(w)
            return found.contains(w) != inCatalog && !names.contains(w)
        }
    }

    /// Dice coefficient of the significant words of both titles, once cleaned;
    /// the result's title is compared with and without the artists' names
    /// ("Labrinth - Jealous", but "Stromae - Stromae").
    static func titleSimilarity(_ title: String, catalogTitle: String, artists: [String]) -> Double {
        let wanted = words(of: catalogTitle, presentation: [], artists: [])
        let kept = presentationWords.subtracting(wanted)
        return max(dice(wanted, words(of: title, presentation: kept, artists: artists)),
                   dice(wanted, words(of: title, presentation: kept, artists: [])))
    }

    private static func dice(_ a: [String], _ b: [String]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return a == b ? 1 : 0 }
        var remaining = b
        var common = 0
        for w in a { if let i = remaining.firstIndex(of: w) { remaining.remove(at: i); common += 1 } }
        return 2 * Double(common) / Double(a.count + b.count)
    }

    /// Without bracketed parts, "feat. X" / "ft. X" up to a " - " or the end, and an
    /// edition suffix after a " - " ("Help! - Remastered 2009", "Jealous - Radio Edit").
    static func cleaned(_ title: String) -> String {
        var t = title.replacingOccurrences(of: #"\s*[\(\[\{【][^\)\]\}】]*[\)\]\}】]"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)\s+(feat\.?|ft\.?|featuring)\s+.*?(?=\s+[-–|]\s+|$)"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)\s+[-–]\s+(radio edit|edit|single version|album version|original version|mono|stereo|(\d{4}\s+)?(digital(ly)?\s+)?remaster(ed)?(\s+\d{4})?(\s+version)?)\s*$"#,
                                   with: "", options: .regularExpression)
        return t
    }

    private static func words(of title: String, presentation: Set<String>, artists: [String]) -> [String] {
        func tokenized(_ s: String) -> [String] { TextNormalizer.normalize(s).split(separator: " ").map(String.init) }
        var tokens = tokenized(cleaned(title))
        if tokens.isEmpty { tokens = tokenized(title) }
        for name in artists where TextNormalizer.containsName(name, in: tokens) {
            let rest = TextNormalizer.removingName(name, from: tokens)
            if !rest.isEmpty { tokens = rest }
        }
        tokens.removeAll { presentation.contains($0) }
        let significant = tokens.filter { !TextNormalizer.stopWords.contains($0) }
        return significant.isEmpty ? tokens : significant
    }
}

private extension String {
    /// `name` (normalized) is in this normalized text as whole words.
    func contains(name: String) -> Bool {
        guard !name.isEmpty else { return false }
        let tokens = split(separator: " ").map(String.init)
        if TextNormalizer.containsName(name, in: tokens) { return true }
        // "DaftPunk", "labrinthvevo": the name without spaces, glued.
        let glued = name.replacingOccurrences(of: " ", with: "")
        return glued.count >= 4 && tokens.contains { $0 == glued || $0.hasPrefix(glued) && $0.count <= glued.count + 4 }
    }
}
