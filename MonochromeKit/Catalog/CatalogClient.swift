import Foundation

public enum CatalogError: Error, LocalizedError, Sendable {
    case http(Int)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .http(let code): return "Le catalogue a répondu \(code)."
        case .decoding(let what): return "Réponse du catalogue illisible (\(what))."
        }
    }
}

/// Metadata client for the Monochrome catalog (tracks.monochrome.st), the
/// equivalent of TMDB for PopcornTime: search, releases, artists. Its
/// `/track/:id` audio stream is deliberately NOT used: audio comes from torrents.
///
/// Port of `TracksStreamerAPI` (js/tracks-api.js): retries 502/503/504 and
/// network errors twice (200 ms × attempt), caches responses in memory and
/// merges identical in-flight requests.
public actor CatalogClient {
    public static let defaultBaseURL = URL(string: "https://tracks.monochrome.st")!
    public static let shared = CatalogClient()

    private let baseURL: URL
    private let transport: HTTPTransport
    private var cache: [URL: (date: Date, data: Data)] = [:]
    private var inFlight: [URL: Task<Data, Error>] = [:]
    private let cacheTTL: TimeInterval

    public init(baseURL: URL = CatalogClient.defaultBaseURL,
                transport: HTTPTransport = URLSessionTransport(),
                cacheTTL: TimeInterval = 30 * 60) {
        self.baseURL = baseURL
        self.transport = transport
        self.cacheTTL = cacheTTL
    }

    // MARK: Endpoints

    /// Unified search (`/search`, about ten of each kind), with the releases
    /// completed from `/search/releases` like the web app's Albums tab.
    public func search(_ query: String) async throws -> SearchResults {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return .empty }
        async let more = try? searchReleases(q, limit: 25)
        var results: SearchResults = try await get("search", query: ["q": q])
        results.releases = Self.mergingReleases(results.releases, await more ?? [])
        return results
    }

    public func searchTracks(_ query: String, limit: Int = 20) async throws -> [Track] {
        let wrapper: TracksWrapper = try await get("search/tracks", query: ["q": query, "limit": String(limit)])
        return wrapper.tracks
    }

    /// `GET /search/releases`; the catalog serves at most 100 per page.
    public func searchReleases(_ query: String, limit: Int = 20, offset: Int = 0) async throws -> [Release] {
        var params = ["q": query, "limit": String(min(limit, Self.maxPageSize))]
        if offset > 0 { params["offset"] = String(offset) }
        let wrapper: ReleasesWrapper = try await get("search/releases", query: params)
        return wrapper.releases
    }

    /// `GET /search/artists`.
    public func searchArtists(_ query: String, limit: Int = 20) async throws -> [ArtistSummary] {
        let wrapper: ArtistsWrapper = try await get("search/artists", query: ["q": query, "limit": String(min(limit, Self.maxPageSize))])
        return wrapper.artists
    }

    public func release(id: String) async throws -> Release {
        try await get("releases/\(id)")
    }

    /// The artist page. The catalog's `/artists/:id` lists at most ten albums
    /// and ten singles, so the discography is completed with the releases
    /// `/search/releases` credits to this artist (Radiohead: 20 → 47).
    public func artist(id: String) async throws -> Artist {
        var artist: Artist = try await get("artists/\(id)")
        guard !artist.name.isEmpty else { return artist }
        artist.addReleases(await releases(byArtist: id, name: artist.name))
        return artist
    }

    /// Releases crediting `artistId`, found by searching its name (two pages at most).
    func releases(byArtist artistId: String, name: String) async -> [Release] {
        var found: [Release] = []
        for page in 0..<2 {
            guard let list = try? await searchReleases(name, limit: Self.maxPageSize, offset: page * Self.maxPageSize) else { break }
            found += list.filter { $0.artists.contains { $0.id == artistId } }
            if list.count < Self.maxPageSize { break }
        }
        return found
    }

    static let maxPageSize = 100

    static func mergingReleases(_ first: [Release], _ more: [Release]) -> [Release] {
        var seen = Set(first.map(\.id))
        return first + more.filter { seen.insert($0.id).inserted }
    }

    // MARK: Plumbing

    private func get<T: Decodable>(_ path: String, query: [String: String] = [:]) async throws -> T {
        var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            comps.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        let url = comps.url!
        let data = try await data(for: url)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw CatalogError.decoding("\(T.self)")
        }
    }

    private func data(for url: URL) async throws -> Data {
        if let hit = cache[url], Date().timeIntervalSince(hit.date) < cacheTTL { return hit.data }
        if let running = inFlight[url] { return try await running.value }
        let transport = self.transport
        let task = Task { try await Self.fetchWithRetry(url, transport: transport) }
        inFlight[url] = task
        defer { inFlight[url] = nil }
        let data = try await task.value
        cache[url] = (Date(), data)
        return data
    }

    static func fetchWithRetry(_ url: URL, transport: HTTPTransport, retries: Int = 2) async throws -> Data {
        var attempt = 0
        while true {
            do {
                let (data, status) = try await transport.get(url, headers: ["Accept": "application/json"])
                if (200..<300).contains(status) { return data }
                if [502, 503, 504].contains(status), attempt < retries {
                    attempt += 1
                    try await Task.sleep(nanoseconds: UInt64(200_000_000 * attempt))
                    continue
                }
                throw CatalogError.http(status)
            } catch let error as CatalogError {
                throw error
            } catch {
                if error is CancellationError || attempt >= retries { throw error }
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(200_000_000 * attempt))
            }
        }
    }

    private struct ReleasesWrapper: Decodable {
        let releases: [Release]
        init(from decoder: Decoder) throws {
            if let list = try? decoder.singleValueContainer().decode(LossyArray<Release>.self) {
                releases = list.elements
            } else {
                let c = try decoder.container(keyedBy: Key.self)
                releases = (try c.decodeIfPresent(LossyArray<Release>.self, forKey: .releases))?.elements ?? []
            }
        }
        enum Key: String, CodingKey { case releases }
    }

    private struct ArtistsWrapper: Decodable {
        let artists: [ArtistSummary]
        init(from decoder: Decoder) throws {
            if let list = try? decoder.singleValueContainer().decode(LossyArray<ArtistSummary>.self) {
                artists = list.elements
            } else {
                let c = try decoder.container(keyedBy: Key.self)
                artists = (try c.decodeIfPresent(LossyArray<ArtistSummary>.self, forKey: .artists))?.elements ?? []
            }
        }
        enum Key: String, CodingKey { case artists }
    }

    private struct TracksWrapper: Decodable {
        let tracks: [Track]
        init(from decoder: Decoder) throws {
            if let list = try? decoder.singleValueContainer().decode(LossyArray<Track>.self) {
                tracks = list.elements
            } else {
                let c = try decoder.container(keyedBy: Key.self)
                tracks = (try c.decodeIfPresent(LossyArray<Track>.self, forKey: .tracks))?.elements ?? []
            }
        }
        enum Key: String, CodingKey { case tracks }
    }
}
