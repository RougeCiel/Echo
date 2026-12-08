import Foundation

/// bitsearch.eu (formerly bitsearch.to / solidtorrents): a DHT-fed index with
/// its own music category, strong on singles and recent releases the other
/// providers miss. HTML only: one `torrent-result-card` per result.
public struct BitsearchProvider: MusicTorrentProvider {
    public let name = "bitsearch"
    private let baseURL: URL
    private let transport: HTTPTransport

    /// Music (lossless and lossy).
    static let musicCategory = "7"

    public init(baseURL: URL = URL(string: "https://bitsearch.eu")!, transport: HTTPTransport = URLSessionTransport()) {
        self.baseURL = baseURL
        self.transport = transport
    }

    public func search(_ query: String) async throws -> [TorrentCandidate] {
        var comps = URLComponents(url: baseURL.appendingPathComponent("search"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "category", value: Self.musicCategory)]
        let (data, status) = try await transport.get(comps.url!, headers: ["User-Agent": "Mozilla/5.0", "Accept": "text/html"])
        guard (200..<300).contains(status) else { throw CatalogError.http(status) }
        return Self.parse(String(decoding: data, as: UTF8.self))
    }

    static func parse(_ html: String) -> [TorrentCandidate] {
        html.components(separatedBy: "class=\"torrent-result-card").dropFirst().compactMap { card in
            guard let title = first(#"data-listed-torrent="[^"]+"[^>]*>\s*([^<]+?)\s*</a>"#, in: card),
                  let hash = first(#"btih:([A-Fa-f0-9]{40})"#, in: card) else { return nil }
            let seeders = first(#"data-swarm-field="seeders">(\d+)"#, in: card).flatMap { Int($0) } ?? 0
            let leechers = first(#"data-swarm-field="leechers">(\d+)"#, in: card).flatMap { Int($0) } ?? 0
            let size = first(#"<span>([\d.,]+\s*[KMGT]?B)</span>"#, in: card).map(parseSize) ?? 0
            return TorrentCandidate(name: TorrentNameCleaner.clean(decodeEntities(title)), infoHash: hash,
                                    size: size, seeders: seeders, leechers: leechers, provider: "bitsearch")
        }
    }

    /// "409.93 MB" → bytes.
    static func parseSize(_ s: String) -> Int64 {
        let parts = s.replacingOccurrences(of: ",", with: "").split(separator: " ")
        guard let value = parts.first.flatMap({ Double($0) }) else { return 0 }
        let unit = parts.count > 1 ? String(parts[1]) : "B"
        let powers: [String: Double] = ["B": 0, "KB": 1, "MB": 2, "GB": 3, "TB": 4]
        let power = powers[unit] ?? 0
        return Int64(value * pow(1024, power))
    }

    private static func first(_ pattern: String, in s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    static func decodeEntities(_ s: String) -> String {
        var out = s
        for (entity, char) in [("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&#x3D;", "="), ("&lt;", "<"), ("&gt;", ">")] {
            out = out.replacingOccurrences(of: entity, with: char)
        }
        return out
    }
}
