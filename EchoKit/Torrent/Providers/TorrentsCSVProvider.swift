import Foundation

/// torrents-csv.com: an open index of torrents scraped from the DHT, with a
/// public JSON search. It has many music releases the public trackers lack
/// (French and niche albums especially), but no categories: video, software
/// and books are dropped here by name.
///
/// `GET /service/search?q=…&size=…` → `{"torrents": [{infohash, name, size_bytes, seeders, leechers}]}`.
public struct TorrentsCSVProvider: MusicTorrentProvider {
    public let name = "torrents-csv"
    private let baseURL: URL
    private let transport: HTTPTransport

    public init(baseURL: URL = URL(string: "https://torrents-csv.com")!, transport: HTTPTransport = URLSessionTransport()) {
        self.baseURL = baseURL
        self.transport = transport
    }

    public func search(_ query: String) async throws -> [TorrentCandidate] {
        var comps = URLComponents(url: baseURL.appendingPathComponent("service/search"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "size", value: "100")]
        let (data, status) = try await transport.get(comps.url!, headers: ["Accept": "application/json"])
        guard (200..<300).contains(status) else { throw CatalogError.http(status) }
        return try Self.parse(data)
    }

    static func parse(_ data: Data) throws -> [TorrentCandidate] {
        let rows = try JSONDecoder().decode(Response.self, from: data).torrents
        return rows.compactMap { row in
            guard let hash = InfoHash.hex(row.infohash) else { return nil }
            let name = TorrentNameCleaner.clean(row.name)
            guard !isNotMusic(name) else { return nil }
            return TorrentCandidate(name: name, infoHash: hash, size: row.size_bytes ?? 0,
                                    seeders: row.seeders ?? 0, leechers: row.leechers ?? 0,
                                    provider: "torrents-csv")
        }
    }

    /// Video releases, software and books, recognised by their usual name tags.
    static func isNotMusic(_ name: String) -> Bool {
        let pattern = #"\b(480p|576p|720p|1080p|2160p|4k|uhd|x264|x265|h\.?264|h\.?265|hevc|xvid|divx|bluray|blu-ray|bdrip|brrip|dvd|dvdrip|dvd5|dvd9|webrip|web-dl|hdtv|hdrip|mkv|avi|mp4|s\d{2}e\d{2}|epub|mobi|pdf|azw3|audiobook|exe|iso|apk|dmg)\b"#
        return name.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private struct Response: Decodable {
        let torrents: [Row]
    }

    private struct Row: Decodable {
        let infohash: String
        let name: String
        let size_bytes: Int64?
        let seeders: Int?
        let leechers: Int?
    }
}
