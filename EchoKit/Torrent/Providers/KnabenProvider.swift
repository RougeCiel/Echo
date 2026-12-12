import Foundation

/// Knaben (api.knaben.org), a public torrent search aggregator. For music it
/// indexes The Pirate Bay and Nyaa.si (Japanese releases apibay does not have)
/// and matches words more loosely than apibay.
///
/// `POST /v1` with a JSON query; hits carry a hex or base32 info-hash.
public struct KnabenProvider: MusicTorrentProvider {
    public let name = "knaben"
    private let baseURL: URL
    private let transport: HTTPTransport

    /// Audio (1000000) and its music sub-categories: MP3, Lossless, Other.
    static let audioCategories = [1_000_000, 1_001_000, 1_002_000, 1_006_000]
    /// Audio / Audiobook, Audio / Video.
    static let excludedCategories: Set<Int> = [1_003_000, 1_004_000]

    public init(baseURL: URL = URL(string: "https://api.knaben.org/v1")!, transport: HTTPTransport = URLSessionTransport()) {
        self.baseURL = baseURL
        self.transport = transport
    }

    public func search(_ query: String) async throws -> [TorrentCandidate] {
        let body: [String: Any] = [
            "search_type": "100%",
            "search_field": "title",
            "query": query,
            "order_by": "seeders",
            "order_direction": "desc",
            "categories": Self.audioCategories,
            "size": 100,
            "hide_unsafe": true,
            "hide_xxx": true,
        ]
        let data = try JSONSerialization.data(withJSONObject: body)
        let (response, status) = try await transport.post(baseURL, body: data, headers: [
            "Content-Type": "application/json", "Accept": "application/json",
        ])
        guard (200..<300).contains(status) else { throw CatalogError.http(status) }
        return try Self.parse(response)
    }

    static func parse(_ data: Data) throws -> [TorrentCandidate] {
        let hits = try JSONDecoder().decode(Response.self, from: data).hits
        return hits.compactMap { hit in
            guard let title = hit.title, let raw = hit.hash, let hash = InfoHash.hex(raw) else { return nil }
            let categories = Set(hit.categoryId ?? [])
            guard categories.isDisjoint(with: excludedCategories) else { return nil }
            return TorrentCandidate(name: TorrentNameCleaner.clean(title), infoHash: hash,
                                    size: hit.bytes ?? 0, seeders: hit.seeders ?? 0,
                                    leechers: max(0, (hit.peers ?? 0) - (hit.seeders ?? 0)),
                                    provider: "knaben")
        }
    }

    private struct Response: Decodable {
        let hits: [Hit]
    }

    private struct Hit: Decodable {
        let title: String?
        let hash: String?
        let bytes: Int64?
        let seeders: Int?
        let peers: Int?
        let categoryId: [Int]?
    }
}

/// BitTorrent v1 info-hashes come as 40 hex chars or 32 base32 chars.
enum InfoHash {
    /// Uppercase hex, or nil when `raw` is neither form.
    static func hex(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.count == 40, s.allSatisfy(\.isHexDigit) { return s.uppercased() }
        guard s.count == 32 else { return nil }
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var bits: UInt64 = 0, bitCount = 0
        var bytes: [UInt8] = []
        for ch in s.uppercased() {
            guard let v = alphabet.firstIndex(of: ch) else { return nil }
            bits = (bits << 5) | UInt64(v)
            bitCount += 5
            if bitCount >= 8 {
                bitCount -= 8
                bytes.append(UInt8((bits >> UInt64(bitCount)) & 0xFF))
            }
        }
        guard bytes.count == 20 else { return nil }
        return bytes.map { String(format: "%02X", $0) }.joined()
    }
}
