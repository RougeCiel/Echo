import Foundation

/// apibay.org (The Pirate Bay's JSON API), audio categories:
/// 101 Music, 102 Audio books, 104 FLAC, 199 Other. Category 100 = all audio.
public struct ApibayProvider: MusicTorrentProvider {
    public let name = "apibay"
    private let baseURL: URL
    private let transport: HTTPTransport

    static let musicCategories: Set<String> = ["101", "104", "199"]
    /// What apibay returns when nothing matches.
    static let emptyHash = "0000000000000000000000000000000000000000"

    public init(baseURL: URL = URL(string: "https://apibay.org")!, transport: HTTPTransport = URLSessionTransport()) {
        self.baseURL = baseURL
        self.transport = transport
    }

    public func search(_ query: String) async throws -> [TorrentCandidate] {
        var comps = URLComponents(url: baseURL.appendingPathComponent("q.php"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "cat", value: "100")]
        let (data, status) = try await transport.get(comps.url!, headers: [:])
        guard (200..<300).contains(status) else { throw CatalogError.http(status) }
        return try Self.parse(data)
    }

    static func parse(_ data: Data) throws -> [TorrentCandidate] {
        let rows = try JSONDecoder().decode([Row].self, from: data)
        return rows.compactMap { row in
            guard row.info_hash.count == 40, row.info_hash != emptyHash,
                  musicCategories.contains(row.category) else { return nil }
            return TorrentCandidate(name: TorrentNameCleaner.clean(row.name), infoHash: row.info_hash,
                                    size: Int64(row.size) ?? 0, seeders: Int(row.seeders) ?? 0,
                                    leechers: Int(row.leechers) ?? 0, fileCount: Int(row.num_files ?? ""),
                                    provider: "apibay")
        }
    }

    private struct Row: Decodable {
        let name: String
        let info_hash: String
        let seeders: String
        let leechers: String
        let size: String
        let num_files: String?
        let category: String
    }
}
