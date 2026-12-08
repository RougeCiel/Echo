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

    public func search(_ query: String) async throws -> SearchResults {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return .empty }
        return try await get("search", query: ["q": q])
    }

    public func searchTracks(_ query: String, limit: Int = 20) async throws -> [Track] {
        let wrapper: TracksWrapper = try await get("search/tracks", query: ["q": query, "limit": String(limit)])
        return wrapper.tracks
    }

    public func release(id: String) async throws -> Release {
        try await get("releases/\(id)")
    }

    public func artist(id: String) async throws -> Artist {
        try await get("artists/\(id)")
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
