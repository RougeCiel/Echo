import Foundation

/// The Internet Archive (archive.org): every item has a torrent, seeded by the
/// Archive itself and with its servers as web seeds, so it downloads over HTTP
/// even with no peer. Holds eTree's Live Music Archive (concerts of bands that
/// allow taping, lossless) and netlabel releases, plus albums uploaded by users.
///
/// `GET /advancedsearch.php?q=…&fl[]=…&output=json` → `{"response": {"docs": [{identifier, title, creator, btih, item_size}]}}`.
/// An item's torrent: `/download/<id>/<id>_archive.torrent`.
public struct InternetArchiveProvider: MusicTorrentProvider {
    public let name = "archive.org"
    private let baseURL: URL
    private let transport: HTTPTransport

    /// Always available through the web seeds: ranked like a well-seeded torrent.
    static let assumedSeeders = 20
    static let trackers = ["http://bt1.archive.org:6969/announce", "http://bt2.archive.org:6969/announce"]

    public init(baseURL: URL = URL(string: "https://archive.org")!, transport: HTTPTransport = URLSessionTransport()) {
        self.baseURL = baseURL
        self.transport = transport
    }

    public func search(_ query: String) async throws -> [TorrentCandidate] {
        var comps = URLComponents(url: baseURL.appendingPathComponent("advancedsearch.php"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [
            URLQueryItem(name: "q", value: Self.query(query)),
            URLQueryItem(name: "rows", value: "50"),
            URLQueryItem(name: "sort[]", value: "downloads desc"),
            URLQueryItem(name: "output", value: "json"),
        ] + ["identifier", "title", "creator", "btih", "item_size"].map { URLQueryItem(name: "fl[]", value: $0) }
        let (data, status) = try await transport.get(comps.url!, headers: ["Accept": "application/json"])
        guard (200..<300).contains(status) else { throw CatalogError.http(status) }
        return try Self.parse(data, baseURL: baseURL)
    }

    /// Every word in the title or the creator, audio items only.
    static func query(_ text: String) -> String {
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { !$0.isEmpty }
        let terms = words.map { "(title:\($0) OR creator:\($0))" }.joined(separator: " AND ")
        return (terms.isEmpty ? "" : terms + " AND ") + "mediatype:audio"
    }

    static func parse(_ data: Data, baseURL: URL = URL(string: "https://archive.org")!) throws -> [TorrentCandidate] {
        let docs = try JSONDecoder().decode(Response.self, from: data).response.docs
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+?#"))
        let extras = trackers.map { "&tr=" + ($0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0) }.joined()
            + "&ws=" + (baseURL.appendingPathComponent("download").absoluteString + "/").addingPercentEncoding(withAllowedCharacters: allowed)!
        return docs.compactMap { doc in
            guard let btih = doc.btih, let hash = InfoHash.hex(btih), let title = doc.title?.value, !title.isEmpty else { return nil }
            let creator = doc.creator?.value
            let name = creator.map { title.localizedCaseInsensitiveContains($0) ? title : "\($0) - \(title)" } ?? title
            let torrent = baseURL.appendingPathComponent("download/\(doc.identifier)/\(doc.identifier)_archive.torrent")
            return TorrentCandidate(name: TorrentNameCleaner.clean(name), infoHash: hash, size: doc.item_size ?? 0,
                                    seeders: assumedSeeders, leechers: 0, provider: "archive.org",
                                    torrentURL: torrent, magnetExtras: extras)
        }
    }

    private struct Response: Decodable {
        struct Inner: Decodable { let docs: [Doc] }
        let response: Inner
    }

    private struct Doc: Decodable {
        let identifier: String
        let title: OneOrMany?
        let creator: OneOrMany?
        let btih: String?
        let item_size: Int64?
    }

    /// A field the Archive gives as a string or a list of strings (the first then: the main creator).
    private struct OneOrMany: Decodable {
        let value: String
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) { value = s } else { value = (try c.decode([String].self)).first ?? "" }
        }
    }
}
