import Foundation

/// SoundCloud through its official API, with the user's own app credentials
/// (soundcloud.com/you/apps): a track is searched by artist and title, kept
/// only when the uploader is the artist and the length matches, and played from
/// its full stream (MP3 128). Tracks SoundCloud only previews or blocks are
/// skipped. Metadata and stream URLs only, nothing protected.
public actor SoundCloudSource {
    public static let shared = SoundCloudSource()
    public static let sourceName = "SoundCloud · MP3 128 kbit/s"

    public struct Credentials: Sendable, Equatable {
        public let clientId: String
        public let clientSecret: String
        public init(clientId: String, clientSecret: String) {
            self.clientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
            self.clientSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var isComplete: Bool { !clientId.isEmpty && !clientSecret.isEmpty }
    }

    /// A track as the API lists it.
    struct APITrack: Decodable, Equatable {
        struct User: Decodable, Equatable { let username: String }
        let id: Int
        let title: String
        /// Milliseconds.
        let duration: Int
        let user: User
        /// "playable", "preview" or "blocked".
        let access: String?
        let streamable: Bool?
    }

    private struct Collection: Decodable { let collection: [APITrack] }
    private struct Token: Decodable { let access_token: String; let expires_in: Int? }
    private struct Streams: Decodable { let http_mp3_128_url: String? }

    private let transport: HTTPTransport
    private let api = URL(string: "https://api.soundcloud.com")!
    private let tokenURL = URL(string: "https://secure.soundcloud.com/oauth/token")!
    private var credentials: Credentials?
    private var token: (value: String, expires: Date)?
    /// The SoundCloud track found for a catalog track (nil: none).
    private var found: [String: Int?] = [:]

    public init(transport: HTTPTransport = URLSessionTransport()) {
        self.transport = transport
    }

    public func configure(_ credentials: Credentials?) {
        let usable = credentials?.isComplete == true ? credentials : nil
        guard usable != self.credentials else { return }
        self.credentials = usable
        token = nil
        found = [:]
    }

    public var isConfigured: Bool { credentials != nil }

    /// A playable URL of `listed`'s full stream, or nil.
    public func stream(for listed: Track, in release: Release) async -> URL? {
        guard credentials != nil else { return nil }
        let id: Int?
        if let known = found[listed.id] {
            id = known
        } else {
            id = await search(listed, release: release)
            found[listed.id] = id
        }
        guard let id else { return nil }
        return await streamURL(of: id)
    }

    /// Checks the credentials: a token and one search.
    public func test() async -> Result<Int, Error> {
        do {
            let tracks = try await searchTracks("daft punk")
            return .success(tracks.count)
        } catch {
            return .failure(error)
        }
    }

    // MARK: Matching

    private func search(_ listed: Track, release: Release) async -> Int? {
        let artists = (listed.artists + release.artists).map(\.name)
        let artist = artists.first ?? ""
        let title = TextNormalizer.strippingEditionNoise(listed.title)
        guard let tracks = try? await searchTracks("\(artist) \(title)") else { return nil }
        return Self.best(tracks, for: listed, artists: artists)?.id
    }

    /// The hit uploaded by one of the artists (or titled "Artist - Title"),
    /// with the track's title and length, fully playable.
    static func best(_ tracks: [APITrack], for listed: Track, artists: [String]) -> APITrack? {
        let names = artists.map(TextNormalizer.normalize).filter { !$0.isEmpty }
        let wanted = TextNormalizer.songKey(title: listed.title, artist: nil)
        func byArtist(_ t: APITrack) -> Bool {
            let user = TextNormalizer.normalize(t.user.username)
            let title = TextNormalizer.normalize(t.title)
            return names.contains { name in
                user == name || TextNormalizer.containsName(name, in: user.split(separator: " ").map(String.init))
                    || title.hasPrefix(name + " ")
            }
        }
        func sameTitle(_ t: APITrack) -> Bool {
            var title = t.title
            // "Artist - Title" uploads.
            if let dash = title.range(of: " - ") {
                let head = TextNormalizer.normalize(String(title[..<dash.lowerBound]))
                if names.contains(where: { head.contains($0) }) { title = String(title[dash.upperBound...]) }
            }
            return TextNormalizer.songKey(title: title, artist: nil) == wanted
        }
        func sameLength(_ t: APITrack) -> Bool {
            let seconds = Double(t.duration) / 1000
            return listed.duration <= 0 || abs(seconds - listed.duration) <= max(5, 0.04 * listed.duration)
        }
        return tracks.first { ($0.access ?? "playable") == "playable" && $0.streamable != false && byArtist($0) && sameTitle($0) && sameLength($0) }
    }

    // MARK: Network

    func searchTracks(_ query: String) async throws -> [APITrack] {
        var components = URLComponents(url: api.appendingPathComponent("tracks"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "access", value: "playable"),
            URLQueryItem(name: "limit", value: "20"),
            URLQueryItem(name: "linked_partitioning", value: "true"),
        ]
        let data = try await authorizedGet(components.url!)
        return try Self.parseTracks(data)
    }

    static func parseTracks(_ data: Data) throws -> [APITrack] {
        let decoder = JSONDecoder()
        if let page = try? decoder.decode(Collection.self, from: data) { return page.collection }
        return try decoder.decode([APITrack].self, from: data)
    }

    /// The signed CDN URL of a track's MP3 stream (the API's stream link
    /// redirects to it; AVPlayer cannot send the authorization header).
    private func streamURL(of id: Int) async -> URL? {
        guard let data = try? await authorizedGet(api.appendingPathComponent("tracks/\(id)/streams")),
              let streams = try? JSONDecoder().decode(Streams.self, from: data),
              let raw = streams.http_mp3_128_url, let url = URL(string: raw),
              let token = try? await accessToken()
        else { return nil }
        return await RedirectResolver.location(of: url, headers: ["Authorization": "OAuth \(token)"]) ?? url
    }

    private func authorizedGet(_ url: URL) async throws -> Data {
        let token = try await accessToken()
        let (data, status) = try await transport.get(url, headers: ["Authorization": "OAuth \(token)", "Accept": "application/json"])
        if status == 401 { self.token = nil }
        guard (200..<300).contains(status) else { throw CatalogError.http(status) }
        return data
    }

    private func accessToken() async throws -> String {
        if let token, token.expires > Date() { return token.value }
        guard let credentials else { throw CatalogError.http(401) }
        let basic = Data("\(credentials.clientId):\(credentials.clientSecret)".utf8).base64EncodedString()
        let (data, status) = try await transport.post(tokenURL, body: Data("grant_type=client_credentials".utf8), headers: [
            "Authorization": "Basic \(basic)",
            "Content-Type": "application/x-www-form-urlencoded",
            "Accept": "application/json",
        ])
        guard (200..<300).contains(status) else { throw CatalogError.http(status) }
        let decoded = try JSONDecoder().decode(Token.self, from: data)
        token = (decoded.access_token, Date().addingTimeInterval(TimeInterval(max(60, (decoded.expires_in ?? 3600) - 60))))
        return decoded.access_token
    }
}

/// Where a URL redirects, without downloading what it points to.
enum RedirectResolver {
    private final class Stop: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    static func location(of url: URL, headers: [String: String]) async -> URL? {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        guard let (_, response) = try? await URLSession.shared.data(for: request, delegate: Stop()),
              let http = response as? HTTPURLResponse, (300..<400).contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location")
        else { return nil }
        return URL(string: location, relativeTo: url)?.absoluteURL
    }
}

/// Direct HTTP sources tried when no torrent plays a track: Bandcamp, then
/// SoundCloud and Audiomack (when configured), then hearthis.at. Audiomack
/// answers a placeholder URL (`AudiomackSource.placeholder`), and only for
/// playback, never for a download.
public enum DirectSources {
    public static func stream(for listed: Track, in release: Release, forDownload: Bool = false) async -> (url: URL, source: String)? {
        if let url = await BandcampSource.shared.stream(for: listed, in: release) { return (url, BandcampSource.sourceName) }
        if let url = await SoundCloudSource.shared.stream(for: listed, in: release) { return (url, SoundCloudSource.sourceName) }
        if !forDownload, let id = await AudiomackSource.shared.match(for: listed, in: release) {
            return (AudiomackSource.placeholder(id: id), AudiomackSource.sourceName)
        }
        if let url = await HearthisSource.shared.stream(for: listed, in: release) { return (url, HearthisSource.sourceName) }
        return nil
    }

    /// How many of the release's tracks they stream, and from which sources.
    public static func streamable(in release: Release) async -> (count: Int, sources: [String]) {
        var count = 0
        var sources: [String] = []
        for track in release.tracks {
            guard let hit = await stream(for: track, in: release) else { continue }
            count += 1
            if !sources.contains(hit.source) { sources.append(hit.source) }
        }
        return (count, sources)
    }
}
