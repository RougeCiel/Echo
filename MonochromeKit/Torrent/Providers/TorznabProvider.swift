import Foundation

/// A Torznab endpoint the user runs (Jackett, Prowlarr…): their own trackers,
/// private ones included, searched like the built-in providers. Audio
/// category 3000 (MP3, lossless, other).
public struct TorznabProvider: MusicTorrentProvider {
    public let name = "torznab"
    public let endpoint: URL
    private let apiKey: String
    private let transport: HTTPTransport

    public init(endpoint: URL, apiKey: String, transport: HTTPTransport = URLSessionTransport()) {
        self.endpoint = Self.apiURL(endpoint)
        self.apiKey = apiKey
        self.transport = transport
    }

    /// Jackett's `…/torznab/` and Prowlarr's `http://host:9696/1/` both answer at `…/api`.
    static func apiURL(_ url: URL) -> URL {
        url.lastPathComponent == "api" ? url : url.appendingPathComponent("api")
    }

    public func search(_ query: String) async throws -> [TorrentCandidate] {
        var comps = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        comps.queryItems = (comps.queryItems ?? []) + [
            URLQueryItem(name: "t", value: "search"),
            URLQueryItem(name: "cat", value: "3000"),
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "apikey", value: apiKey),
        ]
        let (data, status) = try await transport.get(comps.url!, headers: ["Accept": "application/rss+xml, application/xml"])
        guard (200..<300).contains(status) else { throw CatalogError.http(status) }
        return try Self.parse(data)
    }

    public enum TorznabError: Error, LocalizedError {
        case server(String)
        public var errorDescription: String? {
            if case .server(let m) = self { return m }
            return nil
        }
    }

    /// Items with an info-hash (the `infohash` attribute or a magnet link);
    /// items that only link a .torrent file are skipped.
    static func parse(_ data: Data) throws -> [TorrentCandidate] {
        let delegate = FeedParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.parse()
        if let error = delegate.error { throw TorznabError.server(error) }
        return delegate.items.compactMap { item in
            let hash = item.attrs["infohash"] ?? [item.attrs["magneturl"], item.link, item.guid]
                .compactMap { $0 }.lazy.compactMap(Self.btih).first
            guard let hash, hash.count == 40, let title = item.title else { return nil }
            let seeders = Int(item.attrs["seeders"] ?? "") ?? 0
            let peers = Int(item.attrs["peers"] ?? "") ?? seeders
            return TorrentCandidate(name: TorrentNameCleaner.clean(title), infoHash: hash,
                                    size: Int64(item.attrs["size"] ?? item.size ?? "") ?? 0,
                                    seeders: seeders, leechers: max(0, peers - seeders),
                                    fileCount: Int(item.attrs["files"] ?? ""), provider: "torznab")
        }
    }

    static func btih(_ s: String) -> String? {
        guard let r = s.range(of: #"btih:([A-Fa-f0-9]{40})"#, options: .regularExpression) else { return nil }
        return String(s[r].dropFirst(5))
    }

    private final class FeedParser: NSObject, XMLParserDelegate {
        struct Item { var title: String?; var link: String?; var guid: String?; var size: String?; var attrs: [String: String] = [:] }
        var items: [Item] = []
        var error: String?
        private var current: Item?
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            text = ""
            switch name {
            case "item": current = Item()
            case "torznab:attr", "newznab:attr":
                if let key = attributes["name"], let value = attributes["value"] { current?.attrs[key.lowercased()] = value }
            case "enclosure":
                if let url = attributes["url"], current?.link == nil { current?.link = url }
            case "error": error = attributes["description"] ?? "Erreur Torznab \(attributes["code"] ?? "")"
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "title": current?.title = value
            case "link": if !value.isEmpty { current?.link = value }
            case "guid": current?.guid = value
            case "size": current?.size = value
            case "item": if let current { items.append(current) }; current = nil
            default: break
            }
            text = ""
        }
    }
}
