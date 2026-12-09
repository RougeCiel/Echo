import Foundation

/// Bandcamp as a direct (HTTP) source: album and track pages stream every
/// playable track in MP3 128 kbps to anyone, the artist's own upload. Used when
/// no torrent plays a track.
///
/// - Search: `POST /api/bcsearch_public_api/1/autocomplete_elastic` (the site's
///   own search box) → albums (`a`) and tracks (`t`) with their page URL.
/// - Page: its `data-tralbum` attribute (HTML-escaped JSON) lists `trackinfo`
///   with `file["mp3-128"]`, a signed URL valid about a day.
public actor BandcampSource {
    public static let shared = BandcampSource()

    public struct Hit: Equatable, Sendable {
        public let kind: String
        public let name: String
        public let band: String
        public let url: URL
    }

    public struct Page: Equatable, Sendable {
        public struct Track: Equatable, Sendable {
            public let number: Int?
            public let title: String
            public let duration: TimeInterval
            public let stream: URL?
        }
        public let title: String
        public let artist: String
        public let tracks: [Track]
    }

    private let transport: HTTPTransport
    private let searchURL: URL
    /// Pages read, by URL, with when: their stream URLs expire.
    private var pages: [URL: (page: Page, at: Date)] = [:]
    /// The page and track number found per catalog track; nil: none.
    private var found: [String: (page: URL, index: Int)?] = [:]
    /// The page a release's tracks were found on: its other tracks are looked
    /// for there first, without searching again.
    private var releasePages: [String: URL] = [:]
    static let pageLifetime: TimeInterval = 6 * 3600

    public static let sourceName = "Bandcamp · MP3 128 kbit/s"

    public init(transport: HTTPTransport = URLSessionTransport(),
                searchURL: URL = URL(string: "https://bandcamp.com/api/bcsearch_public_api/1/autocomplete_elastic")!) {
        self.transport = transport
        self.searchURL = searchURL
    }

    /// A stream of `listed` (the track as `release` lists it), or nil when
    /// Bandcamp has it nowhere playable.
    public func stream(for listed: Track, in release: Release) async -> URL? {
        if let known = found[listed.id] {
            guard let known, let page = await page(known.page), page.tracks.indices.contains(known.index) else { return nil }
            return page.tracks[known.index].stream
        }
        if let url = releasePages[release.id], let page = await page(url), let i = Self.trackIndex(of: listed, in: page) {
            found[listed.id] = (url, i)
            return page.tracks[i].stream
        }
        let artists = (release.artists + listed.artists).map(\.name)
        var queries = ["\(artists.first ?? "") \(TextNormalizer.matchingTitle(release.title, artists: artists))"]
        queries.append("\(listed.artists.first?.name ?? artists.first ?? "") \(TextNormalizer.strippingEditionNoise(listed.title))")
        var tried: Set<URL> = []
        for query in queries {
            guard let hits = try? await search(query) else { continue }
            let pages = Self.plausible(hits, artists: artists, release: release, track: listed).filter { !tried.contains($0) }
            for url in pages.prefix(3) {
                tried.insert(url)
                guard let page = await page(url), let i = Self.trackIndex(of: listed, in: page) else { continue }
                found[listed.id] = (url, i)
                if page.tracks.count > 1 { releasePages[release.id] = url }
                return page.tracks[i].stream
            }
        }
        found[listed.id] = .some(nil)
        return nil
    }

    /// How many of the release's tracks Bandcamp streams.
    public func streamableCount(in release: Release) async -> Int {
        var count = 0
        for track in release.tracks where await stream(for: track, in: release) != nil { count += 1 }
        return count
    }

    // MARK: Matching

    /// Pages of the hits by one of the artists, titled like the release or the track.
    static func plausible(_ hits: [Hit], artists: [String], release: Release, track: Track) -> [URL] {
        let names = artists.map(TextNormalizer.normalize).filter { !$0.isEmpty }
        let releaseTitle = TextNormalizer.normalize(TextNormalizer.matchingTitle(release.title, artists: artists))
        let trackTitle = TextNormalizer.normalize(TextNormalizer.strippingEditionNoise(track.title))
        let byArtist = hits.filter { hit in
            let band = TextNormalizer.normalize(hit.band)
            return names.contains { $0 == band || TextNormalizer.containsName($0, in: band.split(separator: " ").map(String.init)) }
        }
        func title(_ h: Hit) -> String { TextNormalizer.normalize(TextNormalizer.strippingEditionNoise(h.name)) }
        let albums = byArtist.filter { $0.kind == "a" && title($0) == releaseTitle }
        let tracks = byArtist.filter { $0.kind == "t" && title($0) == trackTitle }
        let others = byArtist.filter { $0.kind == "a" && title($0) != releaseTitle }
        return (albums + tracks + others).map(\.url)
    }

    /// The page's track for `listed`: same title (without edition noise), else
    /// the same number with the same length.
    static func trackIndex(of listed: Track, in page: Page) -> Int? {
        let key = TextNormalizer.songKey(title: listed.title, artist: nil)
        func sameLength(_ t: Page.Track) -> Bool {
            t.duration <= 0 || listed.duration <= 0 || abs(t.duration - listed.duration) <= max(4, 0.03 * listed.duration)
        }
        if let i = page.tracks.firstIndex(where: {
            $0.stream != nil && TextNormalizer.songKey(title: $0.title, artist: nil) == key && sameLength($0)
        }) {
            return i
        }
        let wanted = TextNormalizer.normalize(TextNormalizer.strippingEditionNoise(listed.title))
        if wanted.count >= 4, let i = page.tracks.firstIndex(where: {
            $0.stream != nil && abs($0.duration - listed.duration) < 5 && TextNormalizer.normalize($0.title).contains(wanted)
        }) { return i }
        if let n = listed.trackNumber, let i = page.tracks.firstIndex(where: {
            $0.stream != nil && $0.number == n && abs($0.duration - listed.duration) < 3
        }) { return i }
        return nil
    }

    // MARK: Network

    func search(_ text: String) async throws -> [Hit] {
        let body = try JSONSerialization.data(withJSONObject: ["search_text": text, "search_filter": "", "full_page": false, "fan_id": NSNull()])
        let (data, status) = try await transport.post(searchURL, body: body, headers: ["Content-Type": "application/json", "Accept": "application/json"])
        guard (200..<300).contains(status) else { throw CatalogError.http(status) }
        return try Self.parseSearch(data)
    }

    private func page(_ url: URL) async -> Page? {
        if let cached = pages[url], Date().timeIntervalSince(cached.at) < Self.pageLifetime { return cached.page }
        guard let (data, status) = try? await transport.get(url, headers: ["Accept": "text/html"]),
              (200..<300).contains(status), let html = String(data: data, encoding: .utf8),
              let page = Self.parsePage(html) else { return nil }
        pages[url] = (page, Date())
        return page
    }

    static func parseSearch(_ data: Data) throws -> [Hit] {
        struct Response: Decodable {
            struct Auto: Decodable { let results: [Result] }
            struct Result: Decodable { let type: String; let name: String?; let band_name: String?; let item_url_path: String? }
            let auto: Auto
        }
        return try JSONDecoder().decode(Response.self, from: data).auto.results.compactMap { r in
            guard ["a", "t"].contains(r.type), let name = r.name, let band = r.band_name,
                  let path = r.item_url_path, let url = URL(string: path), url.scheme == "https" else { return nil }
            return Hit(kind: r.type, name: name, band: band, url: url)
        }
    }

    static func parsePage(_ html: String) -> Page? {
        guard let start = html.range(of: "data-tralbum=\"") else { return nil }
        let rest = html[start.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        let json = unescapeHTML(String(rest[..<end]))
        struct Tralbum: Decodable {
            struct Current: Decodable { let title: String? }
            struct Info: Decodable {
                let track_num: Int?
                let title: String?
                let duration: Double?
                let file: [String: String]?
            }
            let current: Current?
            let artist: String?
            let trackinfo: [Info]
        }
        guard let t = try? JSONDecoder().decode(Tralbum.self, from: Data(json.utf8)) else { return nil }
        let tracks = t.trackinfo.map { info in
            Page.Track(number: info.track_num, title: info.title ?? "", duration: info.duration ?? 0,
                       stream: info.file?["mp3-128"].flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil })
        }
        return Page(title: t.current?.title ?? "", artist: t.artist ?? "", tracks: tracks)
    }

    static func unescapeHTML(_ s: String) -> String {
        var out = s
        for (entity, char) in [("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">")] {
            out = out.replacingOccurrences(of: entity, with: char)
        }
        // Numeric entities other than the above.
        while let r = out.range(of: #"&#(\d+);"#, options: .regularExpression) {
            let code = UInt32(out[r].dropFirst(2).dropLast()) ?? 63
            out.replaceSubrange(r, with: String(Character(Unicode.Scalar(code) ?? "?")))
        }
        return out.replacingOccurrences(of: "&amp;", with: "&")
    }
}
