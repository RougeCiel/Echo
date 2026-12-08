import Foundation

/// A CUE sheet: the track layout of a disc ripped as one audio image
/// ("Album.flac" + "Album.cue"). Only what playback needs: per file, the
/// tracks with their number, title, performer and start time (INDEX 01).
public struct CueSheet: Sendable, Hashable {
    public struct Track: Sendable, Hashable {
        public let number: Int
        public let title: String?
        public let performer: String?
        /// Seconds from the start of its file (INDEX 01).
        public let start: TimeInterval
    }

    public struct File: Sendable, Hashable {
        /// As written in the sheet ("Album.wav" often names a FLAC since re-encoded).
        public let name: String
        public let tracks: [Track]
    }

    public let performer: String?
    public let title: String?
    public let files: [File]

    /// Decodes a sheet's bytes: UTF-8 (with or without BOM), else Windows-1252,
    /// the usual encoding of older rips.
    public static func decode(_ data: Data) -> CueSheet? {
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(data: data, encoding: .isoLatin1)
        return text.flatMap(parse)
    }

    public static func parse(_ text: String) -> CueSheet? {
        var performer: String?
        var title: String?
        var files: [File] = []
        var fileName: String?
        var tracks: [Track] = []
        // The track being read.
        var number: Int?
        var trackTitle: String?
        var trackPerformer: String?
        var start: TimeInterval?

        func closeTrack() {
            if let n = number, let s = start {
                tracks.append(Track(number: n, title: trackTitle, performer: trackPerformer, start: s))
            }
            number = nil; trackTitle = nil; trackPerformer = nil; start = nil
        }
        func closeFile() {
            closeTrack()
            if let name = fileName, !tracks.isEmpty { files.append(File(name: name, tracks: tracks)) }
            fileName = nil; tracks = []
        }

        for raw in text.replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let space = line.firstIndex(of: " ") else { continue }
            let keyword = line[..<space].uppercased()
            let rest = String(line[line.index(after: space)...]).trimmingCharacters(in: .whitespaces)
            switch keyword {
            case "FILE":
                closeFile()
                fileName = quoted(rest) ?? rest
            case "TRACK":
                closeTrack()
                number = Int(rest.split(separator: " ").first ?? "")
            case "TITLE":
                if number != nil { trackTitle = quoted(rest) ?? rest } else { title = quoted(rest) ?? rest }
            case "PERFORMER":
                if number != nil { trackPerformer = quoted(rest) ?? rest } else { performer = quoted(rest) ?? rest }
            case "INDEX":
                let parts = rest.split(separator: " ")
                if parts.count == 2, Int(parts[0]) == 1, number != nil { start = time(String(parts[1])) }
            default:
                continue
            }
        }
        closeFile()
        return files.isEmpty ? nil : CueSheet(performer: performer, title: title, files: files)
    }

    /// The time range of track `number` inside its file: from its INDEX 01 to
    /// the next track's (nil end: to the end of the file).
    public func range(ofTrack number: Int) -> (file: File, start: TimeInterval, end: TimeInterval?)? {
        for file in files {
            guard let i = file.tracks.firstIndex(where: { $0.number == number }) else { continue }
            let end = file.tracks.indices.contains(i + 1) ? file.tracks[i + 1].start : nil
            return (file, file.tracks[i].start, end)
        }
        return nil
    }

    /// The track whose title best matches `title`, for sheets numbered
    /// differently from the catalog.
    public func trackNumber(matching title: String) -> Int? {
        let wanted = TextNormalizer.normalize(TextNormalizer.strippingEditionNoise(title))
        guard !wanted.isEmpty else { return nil }
        let all = files.flatMap(\.tracks)
        return all.first { TextNormalizer.normalize($0.title ?? "") == wanted }?.number
            ?? all.first { ($0.title.map(TextNormalizer.normalize) ?? "").contains(wanted) }?.number
    }

    /// "mm:ss:ff", 75 frames per second.
    static func time(_ s: String) -> TimeInterval? {
        let p = s.split(separator: ":").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return TimeInterval(p[0] * 60 + p[1]) + TimeInterval(p[2]) / 75
    }

    private static func quoted(_ s: String) -> String? {
        guard let first = s.firstIndex(of: "\""), let last = s.lastIndex(of: "\""), first < last else { return nil }
        return String(s[s.index(after: first)..<last])
    }
}
