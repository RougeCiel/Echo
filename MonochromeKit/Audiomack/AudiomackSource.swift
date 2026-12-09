import Foundation

/// A song on Audiomack, as found by a search.
public struct AudiomackSong: Hashable, Sendable, Identifiable, Codable {
    public let id: String
    public let title: String
    public let artist: String
    /// Seconds; 0: unknown.
    public let duration: TimeInterval
    public let artworkURL: URL?
    public let pageURL: URL?
    public let uploader: String

    public static let idPrefix = "audiomack:"

    /// The song as a track of the queue: played from Audiomack, never from a torrent.
    public var track: Track {
        Track(id: Self.idPrefix + id, title: title, artists: [ArtistRef(id: "", name: artist)],
              artworkURL: artworkURL, duration: duration, releaseTitle: "Audiomack")
    }

    /// The song's Audiomack id when `track` is one.
    public static func id(of track: Track) -> String? {
        track.id.hasPrefix(idPrefix) ? String(track.id.dropFirst(idPrefix.count)) : nil
    }
}

/// Audiomack through its official Data API (api.audiomack.com/v1), signed
/// with the user's own consumer key (OAuth 1.0a, app-only): songs to search
/// and play, and a direct source for catalog tracks the artist uploaded
/// there. Streams are the signed MP3 URLs the API hands out for playback,
/// valid a few seconds: fetched right before the player opens them. Never
/// used for downloads.
public actor AudiomackSource {
    public static let shared = AudiomackSource()
    public static let sourceName = "Audiomack · MP3"

    private let transport: HTTPTransport
    private let api = URL(string: "https://api.audiomack.com/v1")!
    private var consumer: OAuth1.Consumer?
    /// A random id per install, sent as the play session (for Audiomack's play counts).
    private let session: String
    /// The Audiomack song found for a catalog track (nil: none).
    private var found: [String: String?] = [:]

    public init(transport: HTTPTransport = URLSessionTransport(), session: String? = nil) {
        self.transport = transport
        if let session { self.session = session } else {
            let key = "audiomack.session"
            let saved = UserDefaults.standard.string(forKey: key) ?? UUID().uuidString
            UserDefaults.standard.set(saved, forKey: key)
            self.session = saved
        }
    }

    public func configure(_ consumer: OAuth1.Consumer?) {
        let usable = consumer?.isComplete == true ? consumer : nil
        guard usable != self.consumer else { return }
        self.consumer = usable
        found = [:]
    }

    public var isConfigured: Bool { consumer != nil }

    /// Songs matching `query` (empty when not configured or on failure).
    public func search(songs query: String, limit: Int = 20) async -> [AudiomackSong] {
        guard consumer != nil else { return [] }
        return (try? await searchSongs(query, limit: limit)) ?? []
    }

    /// Checks the key: one search.
    public func test() async -> Result<Int, Error> {
        do { return .success(try await searchSongs("daft punk", limit: 5).count) } catch { return .failure(error) }
    }

    /// The Audiomack song id of `listed` when its artist put it there
    /// (searched once, remembered). Does not count a play.
    public func match(for listed: Track, in release: Release) async -> String? {
        guard consumer != nil else { return nil }
        let id: String?
        if let known = found[listed.id] {
            id = known
        } else {
            let artists = (listed.artists + release.artists).map(\.name)
            let title = TextNormalizer.strippingEditionNoise(listed.title)
            let songs = (try? await searchSongs("\(artists.first ?? "") \(title)", limit: 20)) ?? []
            id = Self.best(songs, for: listed, artists: artists)?.id
            found[listed.id] = id
        }
        return id
    }

    /// The song as a local MP3, fetched in one request: the signed URL
    /// expires within seconds, too soon for a player's later range requests.
    /// Kept in the playback cache (the last 40 songs), never in the library.
    public func localFile(id: String) async -> URL? {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Monochrome/Audiomack", isDirectory: true)
        let file = dir.appendingPathComponent("\(id.replacingOccurrences(of: "/", with: "_")).mp3")
        if FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return file
        }
        guard let url = await stream(id: id),
              let (temp, response) = try? await URLSession.shared.download(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: file)
        guard (try? FileManager.default.moveItem(at: temp, to: file)) != nil else { return nil }
        Self.prune(dir, keeping: 40)
        return file
    }

    static func prune(_ dir: URL, keeping count: Int) {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast) }
        for (file, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(count) { try? FileManager.default.removeItem(at: file) }
    }

    /// A placeholder URL for a matched song (`audiomack:<id>`): the player
    /// fetches the file (`localFile`) only when it plays it.
    public static func placeholder(id: String) -> URL { URL(string: "audiomack:\(id)")! }
    public static func id(ofPlaceholder url: URL) -> String? {
        url.scheme == "audiomack" ? String(url.absoluteString.dropFirst("audiomack:".count)) : nil
    }

    /// The signed stream URL of a song, to open at once.
    public func stream(id: String) async -> URL? {
        guard let consumer else { return nil }
        let url = api.appendingPathComponent("music/\(id)/play")
        let form = [("session", session), ("hq", "true"), ("environment", "mobile")]
        let body = form.map { "\(OAuth1.encode($0.0))=\(OAuth1.encode($0.1))" }.joined(separator: "&")
        let auth = OAuth1.authorization(method: "POST", url: url, parameters: form, consumer: consumer)
        guard let (data, status) = try? await transport.post(url, body: Data(body.utf8), headers: [
            "Authorization": auth, "Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json",
        ]), (200..<300).contains(status) else { return nil }
        return Self.parseStream(data)
    }

    // MARK: Matching

    /// The song uploaded by one of the artists, with the track's title and
    /// (when Audiomack gives it) its length.
    static func best(_ songs: [AudiomackSong], for listed: Track, artists: [String]) -> AudiomackSong? {
        let names = artists.map(TextNormalizer.normalize).filter { !$0.isEmpty }
        let wanted = TextNormalizer.songKey(title: listed.title, artist: nil)
        return songs.first { song in
            let artist = TextNormalizer.normalize(song.artist)
            let uploader = TextNormalizer.normalize(song.uploader)
            let byArtist = names.contains { $0 == artist || $0 == uploader || artist.hasPrefix($0 + " ") }
            let sameTitle = TextNormalizer.songKey(title: song.title, artist: nil) == wanted
            let sameLength = song.duration <= 0 || listed.duration <= 0
                || abs(song.duration - listed.duration) <= max(5, 0.04 * listed.duration)
            return byArtist && sameTitle && sameLength
        }
    }

    // MARK: Network

    func searchSongs(_ query: String, limit: Int) async throws -> [AudiomackSong] {
        guard let consumer else { throw CatalogError.http(401) }
        let path = api.appendingPathComponent("search")
        let params = [("q", query), ("show", "songs"), ("limit", String(limit)), ("sort", "relevance")]
        var components = URLComponents(url: path, resolvingAgainstBaseURL: false)!
        components.percentEncodedQuery = params.map { "\(OAuth1.encode($0.0))=\(OAuth1.encode($0.1))" }.joined(separator: "&")
        let auth = OAuth1.authorization(method: "GET", url: path, parameters: params, consumer: consumer)
        let (data, status) = try await transport.get(components.url!, headers: ["Authorization": auth, "Accept": "application/json"])
        guard (200..<300).contains(status) else { throw CatalogError.http(status) }
        return Self.parseSongs(data)
    }

    /// `{"results": [...]}` of music items, lossy: ids and numbers come as
    /// strings or numbers, albums and unplayable items are skipped.
    static func parseSongs(_ data: Data) -> [AudiomackSong] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let items = (root["results"] as? [[String: Any]]) ?? (root["results"] as? [String: Any]).map { [$0] } ?? []
        func string(_ v: Any?) -> String? {
            switch v {
            case let s as String: return s.isEmpty ? nil : s
            case let n as NSNumber: return n.stringValue
            default: return nil
            }
        }
        return items.compactMap { item in
            guard let id = string(item["id"]), let title = string(item["title"]),
                  (string(item["type"]) ?? "song") == "song",
                  (string(item["status"]) ?? "complete") != "unplayable" else { return nil }
            let uploader = item["uploader"] as? [String: Any]
            let artistSlug = string(uploader?["url_slug"])
            let page = artistSlug.flatMap { a in string(item["url_slug"]).flatMap { URL(string: "https://audiomack.com/\(a)/song/\($0)") } }
            return AudiomackSong(id: id, title: title, artist: string(item["artist"]) ?? string(uploader?["name"]) ?? "",
                                 duration: string(item["duration"]).flatMap(Double.init) ?? 0,
                                 artworkURL: string(item["image"]).flatMap(URL.init(string:)), pageURL: page,
                                 uploader: string(uploader?["name"]) ?? "")
        }
    }

    /// The play endpoint answers a JSON string (the URL), or a bare URL.
    static func parseStream(_ data: Data) -> URL? {
        if let s = try? JSONDecoder().decode(String.self, from: data) { return URL(string: s) }
        if let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let s = o["url"] as? String ?? o["streaming_url"] as? String {
            return URL(string: s)
        }
        let raw = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
        return raw.hasPrefix("http") ? URL(string: raw.replacingOccurrences(of: "\\/", with: "/")) : nil
    }
}
