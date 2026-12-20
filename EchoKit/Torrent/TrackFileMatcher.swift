import AVFoundation
import Foundation

/// Finds the file of a track inside an album torrent. Pure and `Sendable`: it
/// runs inside PopcornTorrent's selection block, on libtorrent's alerts thread.
public struct TrackFileMatcher: Sendable {
    /// Extensions AVPlayer streams from the local HTTP server.
    public static let playableExtensions = Set(["flac", "mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "alac"])
        .union(oggPlayable ? ["ogg", "opus", "oga"] : [])
    /// Whether this system's AVFoundation plays Ogg Opus and Vorbis (recent
    /// Apple systems do, over HTTP too): then no other player is needed.
    public static let oggPlayable = AVURLAsset.isPlayableExtendedMIMEType("audio/ogg; codecs=opus")
        && AVURLAsset.isPlayableExtendedMIMEType("audio/ogg; codecs=vorbis")
    public static let audioExtensions: Set<String> = playableExtensions.union(["ogg", "opus", "ape", "wv", "dsf", "dff", "wma"])
    /// The only files the app ever downloads from a torrent: audio, and the CUE
    /// sheets of disc images (plain text). Everything else a torrent carries
    /// (executables, archives, documents, images) stays on the swarm.
    public static let fetchableExtensions: Set<String> = audioExtensions.union(["cue"])

    /// Whether the file at `index` of a torrent may be downloaded.
    public static func isFetchable(_ index: Int, in fileNames: [String]) -> Bool {
        guard fileNames.indices.contains(index) else { return false }
        return fetchableExtensions.contains((fileNames[index] as NSString).pathExtension.lowercased())
    }

    /// What the matcher needs of a track (a value copy, safe off the main thread).
    public struct Wanted: Sendable, Hashable {
        public let title: String
        public let trackNumber: Int?
        public let discNumber: Int?
        public let duration: TimeInterval
        /// The release's title: in a discography pack, its folder holds the track.
        public let release: String?
        public init(title: String, trackNumber: Int?, discNumber: Int?, duration: TimeInterval, release: String? = nil) {
            self.title = title
            self.trackNumber = trackNumber
            self.discNumber = discNumber
            self.duration = duration
            self.release = release
        }
        public init(_ track: Track, release: String? = nil) {
            self.init(title: track.title, trackNumber: track.trackNumber, discNumber: track.discNumber,
                      duration: track.duration, release: release)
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

    /// Where a track is in a torrent: its own file, or a time range of a disc
    /// image described by a CUE sheet.
    public enum Location: Sendable, Hashable {
        case file(Int)
        /// The image to stream and the sheet to read for the track's range.
        case image(audio: Int, cue: Int)

        /// The file to stream.
        public var audioIndex: Int {
            switch self {
            case .file(let i): return i
            case .image(let audio, _): return audio
            }
        }

        /// Every file of the torrent the location needs.
        public var fileIndices: [Int] {
            switch self {
            case .file(let i): return [i]
            case .image(let audio, let cue): return [audio, cue]
            }
        }
    }

    /// The index of the file to stream for the track: its own, or its disc's
    /// image (see `locate`).
    public func fileIndex(fileNames: [String], fileSizes: [Int64]) -> Int? {
        locate(fileNames: fileNames, fileSizes: fileSizes)?.audioIndex
    }

    /// Where the track is in the torrent (`fileNames`: paths inside it), or nil
    /// when the torrent does not hold it in a playable format.
    ///
    /// Image layout: CUE sheets and no more playable files than sheets (one
    /// image per disc). A torrent of per-track files with a sheet is not one.
    public func locate(fileNames: [String], fileSizes: [Int64]) -> Location? {
        let cues = fileNames.enumerated().filter { ($0.element as NSString).pathExtension.lowercased() == "cue" }
        let audio = fileNames.enumerated().compactMap { Self.parse(path: $0.element, index: $0.offset) }
            .filter { Self.playableExtensions.contains($0.ext) }
        if !cues.isEmpty, !audio.isEmpty, audio.count <= cues.count {
            return imageLocation(audio: audio, cues: cues.map { ($0.offset, $0.element) }, fileSizes: fileSizes)
        }
        return trackFileIndex(fileNames: fileNames).map(Location.file)
    }

    private func imageLocation(audio: [FileInfo], cues: [(index: Int, path: String)], fileSizes: [Int64]) -> Location? {
        let wantedDisc = wanted.discNumber ?? 1
        func disc(of path: String) -> Int? {
            let components = path.split(separator: "/").map(String.init)
            for component in components.reversed() {
                let base = (component as NSString).deletingPathExtension
                if let m = Self.match(#"(?i)\b(?:cd|disc|disk)\s?(\d{1,2})\b"#, base) { return Int(m[1]) }
            }
            return nil
        }
        func size(_ i: Int) -> Int64 { fileSizes.indices.contains(i) ? fileSizes[i] : 0 }
        // The disc's image: by disc number when the release has several, else the largest.
        var images = audio
        if discCount > 1 {
            let onDisc = audio.filter { disc(of: $0.path) == wantedDisc }
            if !onDisc.isEmpty { images = onDisc } else if audio.count > 1 { return nil }
        }
        guard let image = images.max(by: { size($0.index) < size($1.index) }),
              let cue = Self.cue(for: image.path, cues: cues, disc: discCount > 1 ? wantedDisc : nil) else { return nil }
        return .image(audio: image.index, cue: cue)
    }

    /// Where the track is, once the engine streams file `index` (the one the
    /// selection chose): with its sheet when the torrent is in image layout.
    public func location(streaming index: Int, fileNames: [String]) -> Location {
        let cues = fileNames.enumerated().filter { ($0.element as NSString).pathExtension.lowercased() == "cue" }
        let audioCount = fileNames.filter { Self.playableExtensions.contains(($0 as NSString).pathExtension.lowercased()) }.count
        guard !cues.isEmpty, audioCount <= cues.count, fileNames.indices.contains(index),
              let cue = Self.cue(for: fileNames[index], cues: cues.map { ($0.offset, $0.element) },
                                 disc: discCount > 1 ? (wanted.discNumber ?? 1) : nil) else { return .file(index) }
        return .image(audio: index, cue: cue)
    }

    /// An image's sheet: same folder and name, else the only one of its folder,
    /// else its disc's, else the only one.
    static func cue(for imagePath: String, cues: [(index: Int, path: String)], disc wantedDisc: Int?) -> Int? {
        func disc(of path: String) -> Int? {
            for component in path.split(separator: "/").map(String.init).reversed() {
                let base = (component as NSString).deletingPathExtension
                if let m = match(#"(?i)\b(?:cd|disc|disk)\s?(\d{1,2})\b"#, base) { return Int(m[1]) }
            }
            return nil
        }
        let folder = (imagePath as NSString).deletingLastPathComponent
        let base = ((imagePath as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        let sameFolder = cues.filter { ($0.path as NSString).deletingLastPathComponent == folder }
        func name(_ path: String) -> String {
            ((path as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        }
        if let same = sameFolder.first(where: { name($0.path) == base }) { return same.index }
        if sameFolder.count == 1 { return sameFolder[0].index }
        if let d = wantedDisc, let onDisc = cues.first(where: { disc(of: $0.path) == d }) { return onDisc.index }
        if cues.count == 1 { return cues[0].index }
        return sameFolder.first?.index
    }

    private func trackFileIndex(fileNames: [String]) -> Int? {
        let files = fileNames.enumerated().compactMap { Self.parse(path: $0.element, index: $0.offset) }
            .filter { Self.playableExtensions.contains($0.ext) }
        guard !files.isEmpty else { return nil }

        // An acronym ("D.A.N.C.E." → "d a n c e") is one word: "dance".
        let namedTitle = Self.collapsingAcronyms(TextNormalizer.normalize(TextNormalizer.strippingEditionNoise(wanted.title)))
        // The version a song is known by ("Radio Edit", "Original Mix", "Remastered 2011") is
        // often left out of file names: a one-song torrent's file of "On The Floor (Radio Edit)"
        // is "On The Floor". Where it is named, it decides between versions (below).
        let defaultVersion = TextNormalizer.strippingDefaultVersion(namedTitle)
        let title = defaultVersion.isEmpty ? namedTitle : defaultVersion
        let titleWords = TextNormalizer.words(title)
        let wantedDisc = wanted.discNumber ?? 1
        let normalizedTitle = TextNormalizer.normalize(wanted.title)
        // Versions the track is not ("Song (Live)" for "Song", "Song (Extended Mix)" for
        // "Song (Radio Edit)"): the default version's own words are not the track's.
        let wantedWords = TextNormalizer.words(TextNormalizer.strippingDefaultVersion(normalizedTitle))
        let otherVersions = Self.versionWords.filter { !wantedWords.contains($0) }
        let wantedDefault = Self.defaultVersion(in: normalizedTitle)
        // The release's folder, when the torrent has several (a discography pack).
        let releaseWords = wanted.release.map {
            TextNormalizer.words(TextNormalizer.normalize(TextNormalizer.strippingEditionNoise($0)))
        } ?? []
        let folders = Set(files.map { ($0.path as NSString).deletingLastPathComponent })
        func inReleaseFolder(_ path: String) -> Bool {
            guard folders.count > 1, !releaseWords.isEmpty else { return false }
            let folder = TextNormalizer.normalize((path as NSString).deletingLastPathComponent)
            let tokens = Set(folder.split(separator: " ").map(String.init))
            return releaseWords.allSatisfy { $0.count < 4 ? tokens.contains($0) : folder.contains($0) }
        }

        var best: (index: Int, score: Double)?
        for f in files {
            var score: Double = 0
            let name = Self.collapsingAcronyms(f.normalizedName)
            let fileTokens = Set(name.split(separator: " ").map(String.init))
            // A short word only as a whole word ("a" is in every name).
            func has(_ word: String) -> Bool { word.count < 4 ? fileTokens.contains(word) : name.contains(word) }
            // Title.
            let padded = " " + name + " "
            let titleRange = title.isEmpty ? nil
                : padded.range(of: " " + title + " ") ?? (title.count >= 4 ? padded.range(of: title) : nil)
            if titleRange != nil {
                score += 100
            } else if !titleWords.isEmpty {
                let found = titleWords.filter(has).count
                score += 60 * Double(found) / Double(titleWords.count)
            }
            if title != namedTitle, padded.contains(" " + namedTitle + " ") { score += 10 }
            // The version is named after the title: "Club" in "Two Door Cinema Club - Song" is not one.
            let tail = titleRange.map { TextNormalizer.normalize(String(padded[$0.upperBound...])) } ?? name
            let tailTokens = Set(TextNormalizer.strippingDefaultVersion(tail).split(separator: " ").map(String.init))
            if otherVersions.contains(where: tailTokens.contains) { score -= 100 }
            // Default versions stand in for a title that names none, not for each other
            // ("Song (Radio Edit)" is not "Song (Original Mix)").
            if let wantedDefault, let fileDefault = Self.defaultVersion(in: tail), fileDefault != wantedDefault { score -= 100 }
            if inReleaseFolder(f.path) { score += 30 }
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

    /// Words naming another version of a song.
    static let versionWords: Set<String> = [
        "live", "remix", "remixed", "instrumental", "acoustic", "demo", "karaoke", "rehearsal", "unplugged", "acapella",
        "extended", "club", "dub", "vip", "mix", "edit", "rework", "bootleg", "mashup", "reprise",
    ]

    /// The default version a normalized name names, by kind ("radio edit" and "single version"
    /// are the short one), nil when none. A remaster is the same recording, not a version.
    static func defaultVersion(in normalized: String) -> String? {
        let padded = " " + normalized + " "
        if [" radio edit ", " radio version ", " single version "].contains(where: padded.contains) { return "short" }
        if padded.contains(" original mix ") { return "original" }
        if padded.contains(" album version ") { return "album" }
        return nil
    }

    /// Runs of three or more one-letter words joined ("d a n c e" → "dance").
    static func collapsingAcronyms(_ normalized: String) -> String {
        var out: [String] = []
        var run: [String] = []
        func flush() {
            if run.count >= 3 { out.append(run.joined()) } else { out += run }
            run = []
        }
        for token in normalized.split(separator: " ").map(String.init) {
            if token.count == 1, token.first?.isLetter == true { run.append(token) } else { flush(); out.append(token) }
        }
        flush()
        return out.joined(separator: " ")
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
