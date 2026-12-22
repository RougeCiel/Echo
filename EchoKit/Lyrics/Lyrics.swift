import Foundation

/// A track's lyrics: timed lines when synced, else plain text.
public struct Lyrics: Codable, Equatable, Sendable {
    public struct Line: Codable, Equatable, Sendable {
        /// Seconds from the start of the track.
        public var time: TimeInterval
        public var text: String

        public init(time: TimeInterval, text: String) {
            self.time = time
            self.text = text
        }
    }

    /// Sorted by time; empty when not synced.
    public var lines: [Line]
    public var plain: String?
    public var instrumental: Bool

    public init(lines: [Line] = [], plain: String? = nil, instrumental: Bool = false) {
        self.lines = lines
        self.plain = plain
        self.instrumental = instrumental
    }

    public var isSynced: Bool { !lines.isEmpty }
    public var isEmpty: Bool { lines.isEmpty && (plain?.isEmpty ?? true) && !instrumental }

    /// The line being sung at `time`: the last one started, nil before the first.
    public func lineIndex(at time: TimeInterval) -> Int? {
        var low = 0, high = lines.count - 1, found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].time <= time { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        return found
    }

    // MARK: LRC

    /// Parses LRC: `[mm:ss.xx]text`, several stamps on one line, `[offset:±ms]`.
    /// Metadata tags (`[ar:…]`) and lines without a stamp are ignored.
    public static func parseLRC(_ text: String) -> [Line] {
        var offset: TimeInterval = 0
        var lines: [Line] = []
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var rest = Substring(raw).trimmingCharacters(in: .whitespaces)[...]
            var stamps: [TimeInterval] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                if let t = timestamp(tag) {
                    stamps.append(t)
                } else if tag.lowercased().hasPrefix("offset:"), let ms = Double(tag.dropFirst(7).trimmingCharacters(in: .whitespaces)) {
                    // A positive offset shows lyrics sooner.
                    offset = ms / 1000
                }
                rest = rest[rest.index(after: close)...]
            }
            let words = rest.trimmingCharacters(in: .whitespaces)
            for t in stamps { lines.append(Line(time: t, text: words)) }
        }
        return lines
            .map { Line(time: max(0, $0.time - offset), text: $0.text) }
            .sorted { $0.time < $1.time }
    }

    /// `mm:ss`, `mm:ss.xx` or `mm:ss:xx`.
    static func timestamp(_ tag: Substring) -> TimeInterval? {
        let parts = tag.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let minutes = Int(parts[0]), minutes >= 0 else { return nil }
        let secondsPart = parts[1].replacingOccurrences(of: ":", with: ".")
        guard let seconds = Double(secondsPart), seconds >= 0, seconds < 60 else { return nil }
        return Double(minutes) * 60 + seconds
    }
}

/// Lyrics from LRCLIB (lrclib.net): exact lookup by title, artist, album and
/// duration, then a search for the closest duration. Synced lyrics win.
public actor LyricsClient {
    public static let shared = LyricsClient()

    private let transport: HTTPTransport
    private let base = URL(string: "https://lrclib.net/api")!
    private let cacheDirectory: URL?
    /// nil value: looked up, none found.
    private var memory: [String: Lyrics?] = [:]
    private var inFlight: [String: Task<Lyrics?, Error>] = [:]

    public init(transport: HTTPTransport = URLSessionTransport(), cacheDirectory: URL? = LyricsClient.defaultCacheDirectory) {
        self.transport = transport
        self.cacheDirectory = cacheDirectory
        if let cacheDirectory { try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true) }
    }

    public static var defaultCacheDirectory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Monochrome/Lyrics", isDirectory: true)
    }

    /// nil when LRCLIB has nothing for the track. Throws on network errors
    /// (not cached, so a later try can succeed).
    public func lyrics(for track: Track) async throws -> Lyrics? {
        if let cached = memory[track.id] { return cached }
        if let disk = readDisk(track.id) { memory[track.id] = disk.lyrics; return disk.lyrics }
        if let task = inFlight[track.id] { return try await task.value }
        let task = Task { try await self.fetch(track) }
        inFlight[track.id] = task
        defer { inFlight[track.id] = nil }
        let result = try await task.value
        memory[track.id] = result
        writeDisk(track.id, result)
        return result
    }

    private func fetch(_ track: Track) async throws -> Lyrics? {
        if let named = Self.nameInTitle(of: track),
           let lyrics = try await fetch(track, title: named.title, artist: named.artist) { return lyrics }
        return try await fetch(track, title: Self.cleanTitle(track.title), artist: track.primaryArtist)
    }

    /// A site's track often holds both names in its title (« Stromae -
    /// Papaoutai »), its artist being whoever put it online.
    static func nameInTitle(of track: Track) -> (artist: String, title: String)? {
        guard track.isFromSite, let dash = track.title.range(of: #"\s+[-–—]\s+"#, options: .regularExpression) else { return nil }
        let artist = track.title[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
        let title = cleanTitle(String(track.title[dash.upperBound...]))
        return artist.isEmpty || title.isEmpty ? nil : (artist, title)
    }

    private func fetch(_ track: Track, title: String, artist: String) async throws -> Lyrics? {
        var get = URLComponents(url: base.appendingPathComponent("get"), resolvingAgainstBaseURL: false)!
        get.queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist),
            URLQueryItem(name: "album_name", value: track.releaseTitle.map(Self.cleanTitle) ?? ""),
            URLQueryItem(name: "duration", value: String(Int(track.duration.rounded()))),
        ]
        let (data, status) = try await transport.get(get.url!, headers: [:])
        if status == 200, let record = try? JSONDecoder().decode(Record.self, from: data), let lyrics = record.lyrics {
            if lyrics.isSynced || lyrics.instrumental { return lyrics }
            // Plain only: a search may find a synced version.
            return try await search(title: title, artist: artist, duration: track.duration) ?? lyrics
        }
        guard status == 200 || status == 404 else { throw URLError(.badServerResponse) }
        return try await search(title: title, artist: artist, duration: track.duration)
    }

    private func search(title: String, artist: String, duration: TimeInterval) async throws -> Lyrics? {
        var search = URLComponents(url: base.appendingPathComponent("search"), resolvingAgainstBaseURL: false)!
        search.queryItems = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
        let (data, status) = try await transport.get(search.url!, headers: [:])
        guard status == 200 else {
            if status == 404 { return nil }
            throw URLError(.badServerResponse)
        }
        let records = (try? JSONDecoder().decode([Record].self, from: data)) ?? []
        return Self.best(records, duration: duration)?.lyrics
    }

    /// Within 5 s of the track (any length when it is unknown); synced first,
    /// then the closest duration.
    static func best(_ records: [Record], duration: TimeInterval) -> Record? {
        let close = records.filter { r in
            guard r.lyrics != nil else { return false }
            guard duration > 0, let d = r.duration else { return true }
            return abs(d - duration) <= 5
        }
        return close.min { a, b in
            let sa = a.syncedLyrics?.isEmpty == false, sb = b.syncedLyrics?.isEmpty == false
            if sa != sb { return sa }
            return abs((a.duration ?? duration) - duration) < abs((b.duration ?? duration) - duration)
        }
    }

    /// Without "(feat. …)", edition and soundtrack notes, which LRCLIB titles lack.
    static func cleanTitle(_ title: String) -> String {
        TextNormalizer.strippingEditionNoise(title)
            .replacingOccurrences(of: #"\s+(feat\.?|ft\.?|featuring)\s+.*$"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
    }

    struct Record: Decodable {
        var duration: Double?
        var instrumental: Bool?
        var plainLyrics: String?
        var syncedLyrics: String?

        var lyrics: Lyrics? {
            let lines = syncedLyrics.map(Lyrics.parseLRC) ?? []
            let plain = plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines)
            let result = Lyrics(lines: lines, plain: plain?.isEmpty == false ? plain : nil, instrumental: instrumental ?? false)
            return result.isEmpty ? nil : result
        }
    }

    // MARK: Disk cache

    private struct Stored: Codable {
        var lyrics: Lyrics?
        var savedAt: Date
        /// The lookup that wrote it; nil before the names in a title counted.
        var lookup: Int?
    }
    private static let lookup = 2
    /// "Not found" is looked up again after a week (lyrics get added).
    private static let missRetry: TimeInterval = 7 * 24 * 3600

    private func fileURL(_ id: String) -> URL? {
        cacheDirectory?.appendingPathComponent(id.replacingOccurrences(of: "/", with: "_") + ".json")
    }

    private func readDisk(_ id: String) -> Stored? {
        guard let url = fileURL(id), let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
        // A miss of an older lookup says nothing of this one's.
        if stored.lyrics == nil,
           stored.lookup != Self.lookup || Date().timeIntervalSince(stored.savedAt) > Self.missRetry { return nil }
        return stored
    }

    private func writeDisk(_ id: String, _ lyrics: Lyrics?) {
        guard let url = fileURL(id), let data = try? JSONEncoder().encode(Stored(lyrics: lyrics, savedAt: Date(), lookup: Self.lookup)) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
