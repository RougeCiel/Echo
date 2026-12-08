import Foundation

/// Finds the file of a track inside an album torrent. Pure and `Sendable`: it
/// runs inside PopcornTorrent's selection block, on libtorrent's alerts thread.
public struct TrackFileMatcher: Sendable {
    /// Extensions AVPlayer streams from the local HTTP server.
    public static let playableExtensions: Set<String> = ["flac", "mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "alac"]
    public static let audioExtensions: Set<String> = playableExtensions.union(["ogg", "opus", "ape", "wv", "dsf", "dff", "wma"])

    /// What the matcher needs of a track (a value copy, safe off the main thread).
    public struct Wanted: Sendable, Hashable {
        public let title: String
        public let trackNumber: Int?
        public let discNumber: Int?
        public let duration: TimeInterval
        public init(title: String, trackNumber: Int?, discNumber: Int?, duration: TimeInterval) {
            self.title = title
            self.trackNumber = trackNumber
            self.discNumber = discNumber
            self.duration = duration
        }
        public init(_ track: Track) {
            self.init(title: track.title, trackNumber: track.trackNumber, discNumber: track.discNumber, duration: track.duration)
        }
    }

    /// A file of the torrent, parsed.
    struct FileInfo {
        let index: Int
        let path: String
        let ext: String
        let disc: Int?
        let number: Int?
        let normalizedName: String
    }

    public let wanted: Wanted
    /// How many discs the release has (folder / prefix disambiguation).
    public let discCount: Int

    public init(wanted: Wanted, discCount: Int = 1) {
        self.wanted = wanted
        self.discCount = max(1, discCount)
    }

    /// The index of the track's file in `fileNames` (paths inside the torrent),
    /// or nil when the torrent does not hold it in a playable format.
    public func fileIndex(fileNames: [String], fileSizes: [Int64]) -> Int? {
        let files = fileNames.enumerated().compactMap { Self.parse(path: $0.element, index: $0.offset) }
            .filter { Self.playableExtensions.contains($0.ext) }
        guard !files.isEmpty else { return nil }

        let title = TextNormalizer.normalize(TextNormalizer.strippingEditionNoise(wanted.title))
        let titleWords = TextNormalizer.words(title)
        let wantedDisc = wanted.discNumber ?? 1

        var best: (index: Int, score: Double)?
        for f in files {
            var score: Double = 0
            // Title.
            if !title.isEmpty, f.normalizedName.contains(title) {
                score += 100
            } else if !titleWords.isEmpty {
                let found = titleWords.filter { f.normalizedName.contains($0) }.count
                score += 60 * Double(found) / Double(titleWords.count)
            }
            // Track number (and disc when the release has several).
            if let n = wanted.trackNumber, let fn = f.number, n == fn {
                if discCount > 1 {
                    if let fd = f.disc { score += fd == wantedDisc ? 45 : -60 } else { score += 15 }
                } else {
                    score += 40
                }
            } else if wanted.trackNumber != nil, f.number != nil {
                score -= 30
            }
            if best == nil || score > best!.score { best = (f.index, score) }
        }
        guard let best, best.score >= 60 else { return nil }
        return best.index
    }

    // MARK: Parsing

    static func parse(path: String, index: Int) -> FileInfo? {
        let components = path.split(separator: "/").map(String.init)
        guard let last = components.last else { return nil }
        let ext = (last as NSString).pathExtension.lowercased()
        guard audioExtensions.contains(ext) else { return nil }
        let base = (last as NSString).deletingPathExtension

        var disc: Int?
        var number: Int?
        // "1-01 Title", "1.01", "101 Title" (with several discs), "01 - Title", "01. Title", "Artist - 01 - Title"
        if let m = match(#"^\s*(\d)[-.](\d{1,2})\b"#, base) {
            disc = Int(m[1]); number = Int(m[2])
        } else if let m = match(#"^\s*(\d{1,3})(?=[\s._\-)\]])"#, base) {
            let n = Int(m[1]) ?? 0
            if m[1].count == 3, n >= 100 { disc = n / 100; number = n % 100 } else { number = n }
        } else if let m = match(#"\s-\s(\d{1,2})\s-\s"#, base) {
            number = Int(m[1])
        }
        // Disc folder: "CD1", "CD 2", "Disc 2", "Disk2".
        for folder in components.dropLast().reversed() {
            if let m = match(#"(?i)\b(?:cd|disc|disk)\s?(\d{1,2})\b"#, folder) {
                disc = disc ?? Int(m[1])
                break
            }
        }
        return FileInfo(index: index, path: path, ext: ext, disc: disc, number: number,
                        normalizedName: TextNormalizer.normalize(base))
    }

    private static func match(_ pattern: String, _ s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }
}
