import CryptoKit
import Foundation

/// A service a shared link or a library export comes from.
public enum MusicService: String, CaseIterable, Sendable {
    case spotify, appleMusic, youTubeMusic, deezer

    public var name: String {
        switch self {
        case .spotify: "Spotify"
        case .appleMusic: "Apple Music"
        case .youTubeMusic: "YouTube Music"
        case .deezer: "Deezer"
        }
    }
}

/// A shared playlist or album link: `open.spotify.com/playlist/…`,
/// `music.apple.com/fr/album/…`, `music.youtube.com/playlist?list=…`,
/// `deezer.com/fr/playlist/…`. Read signed out: public pages only.
public struct ServiceLink: Hashable, Sendable {
    public enum Kind: String, Sendable { case playlist, album }

    public let service: MusicService
    public let kind: Kind
    public let id: String
    /// The link as given (Apple Music: its storefront is kept).
    public let url: URL

    /// The first link in `text`: a share sheet often adds words around it
    /// (« Écoute X sur Spotify : https://… »).
    public init?(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // spotify:playlist:ID
        let uri = trimmed.split(separator: ":")
        if uri.count == 3, uri[0] == "spotify", let kind = Kind(rawValue: String(uri[1])), Self.isSpotifyId(uri[2]) {
            self.init(service: .spotify, kind: kind, id: String(uri[2]), url: Self.spotifyURL(kind, String(uri[2])))
            return
        }
        for candidate in Self.links(in: trimmed) {
            if let link = ServiceLink(url: candidate) {
                self = link
                return
            }
        }
        return nil
    }

    public init?(url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased() else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        if host == "open.spotify.com" || host == "play.spotify.com" {
            // /intl-fr/playlist/ID, /embed/album/ID
            let rest = parts.drop { $0.hasPrefix("intl-") || $0 == "embed" || $0 == "user" }
            guard rest.count >= 2, let kind = Kind(rawValue: rest[rest.startIndex]),
                  Self.isSpotifyId(rest[rest.startIndex + 1]) else { return nil }
            let id = rest[rest.startIndex + 1]
            self.init(service: .spotify, kind: kind, id: id, url: Self.spotifyURL(kind, id))
        } else if host == "music.apple.com" || host == "itunes.apple.com" {
            // /fr/playlist/name/pl.xxx, /fr/album/name/617154241?i=…
            guard let k = parts.firstIndex(where: { $0 == "playlist" || $0 == "album" }),
                  let kind = Kind(rawValue: parts[k]), let id = parts.last, parts.count > k + 1 else { return nil }
            guard kind == .playlist ? id.hasPrefix("pl.") : Int64(id) != nil else { return nil }
            var clean = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            clean.scheme = "https"
            clean.host = "music.apple.com"
            clean.query = nil
            clean.fragment = nil
            self.init(service: .appleMusic, kind: kind, id: id, url: clean.url ?? url)
        } else if host == "music.youtube.com" || host == "www.youtube.com" || host == "youtube.com"
                    || host == "m.youtube.com" || host == "youtu.be" {
            if let list = query.first(where: { $0.name == "list" })?.value, Self.isYouTubeListId(list) {
                self.init(service: .youTubeMusic, kind: .playlist, id: list,
                          url: URL(string: "https://music.youtube.com/playlist?list=\(list)")!)
            } else if parts.count == 2, parts[0] == "browse", parts[1].hasPrefix("MPREb_") {
                // An album page on YouTube Music.
                self.init(service: .youTubeMusic, kind: .album, id: parts[1], url: url)
            } else {
                return nil
            }
        } else if host == "deezer.com" || host.hasSuffix(".deezer.com"), let link = DeepLink(url: url) {
            switch link {
            case .playlist(let id): self.init(service: .deezer, kind: .playlist, id: id, url: url)
            case .album(let id): self.init(service: .deezer, kind: .album, id: id, url: url)
            default: return nil
            }
        } else {
            return nil
        }
    }

    /// The same for every import of this link: importing it again updates
    /// the playlist instead of adding another.
    public var playlistId: UUID { UUID(stable: "link:\(service.rawValue):\(id)") }

    init(service: MusicService, kind: Kind, id: String, url: URL) {
        self.service = service
        self.kind = kind
        self.id = id
        self.url = url
    }

    /// Short links (`link.deezer.com/s/…`, `spotify.link/…`) lead to one of
    /// ours: they are opened, then the page they land on is read for it.
    public static func isShortLink(_ text: String) -> URL? {
        for url in links(in: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            let host = url.host?.lowercased() ?? ""
            if shortHosts.contains(host) { return url }
        }
        return nil
    }

    static let shortHosts: Set<String> = ["link.deezer.com", "deezer.page.link", "dzr.page.link", "spotify.link", "spotify.app.link"]

    static func links(in text: String) -> [URL] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return detector.matches(in: text, range: range).compactMap(\.url)
    }

    static func spotifyURL(_ kind: Kind, _ id: String) -> URL {
        URL(string: "https://open.spotify.com/embed/\(kind.rawValue)/\(id)")!
    }

    static func isSpotifyId<S: StringProtocol>(_ s: S) -> Bool {
        s.count == 22 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static func isYouTubeListId(_ s: String) -> Bool {
        s.count >= 10 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }
}

/// A song as another service lists it.
public struct ServiceTrack: Equatable, Sendable {
    public var title: String
    /// Credited artists, main one first.
    public var artists: [String]
    /// Seconds.
    public var duration: TimeInterval?
    /// YouTube's video, when the song comes from YouTube (Music).
    public var videoId: String?

    public init(title: String, artists: [String], duration: TimeInterval? = nil, videoId: String? = nil) {
        self.title = title
        self.artists = artists
        self.duration = duration
        self.videoId = videoId
    }
}

/// A playlist or an album read from a service's public page.
public struct ServicePlaylist: Equatable, Sendable {
    public var name: String
    /// The album's artist, the playlist's curator.
    public var author: String?
    public var tracks: [ServiceTrack]
    /// How many tracks the page says there are, when it says so.
    public var declaredCount: Int?

    public init(name: String, author: String? = nil, tracks: [ServiceTrack], declaredCount: Int? = nil) {
        self.name = name
        self.author = author
        self.tracks = tracks
        self.declaredCount = declaredCount
    }
}

public enum ServiceLinkError: Error, Equatable, Sendable {
    /// Not found, private, or a page we cannot read any more.
    case unreadable
    case offline
}

/// Reads the public page behind a `ServiceLink` (Deezer links are the
/// catalog's own: not read here).
public struct ServiceLinkReader: Sendable {
    private let transport: HTTPTransport
    static let browserUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    /// YouTube Music lists 100 tracks a page: 50 pages at most.
    static let maxYouTubePages = 50

    public init(transport: HTTPTransport = URLSessionTransport(timeout: 20)) {
        self.transport = transport
    }

    public func read(_ link: ServiceLink) async throws -> ServicePlaylist {
        switch link.service {
        case .spotify:
            return try parsed(await page(link.url), ServicePages.spotify)
        case .appleMusic:
            return try parsed(await page(link.url), ServicePages.appleMusic)
        case .youTubeMusic:
            return try await youTubeMusic(link)
        case .deezer:
            throw ServiceLinkError.unreadable
        }
    }

    /// The link a short link leads to, read from the page it lands on.
    public func resolve(short url: URL) async throws -> ServiceLink {
        let data = try await page(url)
        let text = String(decoding: data, as: UTF8.self)
        // Pages quote links with escaped slashes in their scripts.
        let unescaped = text.replacingOccurrences(of: "\\/", with: "/")
        for found in ServiceLink.links(in: unescaped) {
            if let link = ServiceLink(url: found) { return link }
        }
        throw ServiceLinkError.unreadable
    }

    private func parsed(_ data: Data, _ parse: (Data) -> ServicePlaylist?) throws -> ServicePlaylist {
        guard let playlist = parse(data), !playlist.tracks.isEmpty else { throw ServiceLinkError.unreadable }
        return playlist
    }

    private func page(_ url: URL) async throws -> Data {
        let (data, status): (Data, Int)
        do {
            (data, status) = try await transport.get(url, headers: ["User-Agent": Self.browserUserAgent, "Accept-Language": "fr-FR,fr;q=0.9,en;q=0.8"])
        } catch {
            throw ServiceLinkError.offline
        }
        guard (200..<300).contains(status) else { throw ServiceLinkError.unreadable }
        return data
    }

    private func youTubeMusic(_ link: ServiceLink) async throws -> ServicePlaylist {
        let client = YouTubeClient.webRemix
        let browseId = link.kind == .album ? link.id : "VL" + link.id
        var request = client.request("browse", fields: ["browseId": browseId], visitorData: nil)
        guard let first = ServicePages.youTubeMusic(try await post(request)) else { throw ServiceLinkError.unreadable }
        var (playlist, token) = first
        var pages = 1
        while let next = token, pages < Self.maxYouTubePages {
            request = client.request("browse", fields: ["continuation": next], visitorData: nil)
            guard let more = ServicePages.youTubeMusicContinuation(try await post(request)) else { break }
            playlist.tracks += more.0
            token = more.1
            pages += 1
        }
        guard !playlist.tracks.isEmpty else { throw ServiceLinkError.unreadable }
        return playlist
    }

    private func post(_ request: YouTubeClient.Request) async throws -> Data {
        let (data, status): (Data, Int)
        do {
            (data, status) = try await transport.post(request.url, body: request.body, headers: request.headers)
        } catch {
            throw ServiceLinkError.offline
        }
        guard (200..<300).contains(status) else { throw ServiceLinkError.unreadable }
        return data
    }
}

/// The data each service embeds in its public pages.
enum ServicePages {
    // MARK: Spotify

    /// The embed page's `__NEXT_DATA__`: name, artist or curator, and the
    /// tracks (100 at most, Spotify's limit for pages read signed out).
    static func spotify(_ data: Data) -> ServicePlaylist? {
        guard let json = script(in: data, opening: #"<script id="__NEXT_DATA__" type="application/json">"#),
              let root = InnerTubeJSON.object(json),
              let entity = InnerTubeJSON.first("entity", in: root) as? [String: Any],
              let list = entity["trackList"] as? [[String: Any]] else { return nil }
        let tracks = list.compactMap { t -> ServiceTrack? in
            guard let title = t["title"] as? String, !title.isEmpty else { return nil }
            let artists = splitArtists(t["subtitle"] as? String ?? "")
            let ms = (t["duration"] as? NSNumber)?.doubleValue
            return ServiceTrack(title: title, artists: artists, duration: ms.map { $0 / 1000 })
        }
        let name = entity["name"] as? String ?? entity["title"] as? String ?? ""
        let author = (entity["subtitle"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return ServicePlaylist(name: name, author: author, tracks: tracks)
    }

    /// "KAROL G, Judeline, rusowsky" (no-break spaces) → its names.
    static func splitArtists(_ line: String) -> [String] {
        line.replacingOccurrences(of: "\u{00A0}", with: " ")
            .components(separatedBy: ", ")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    // MARK: Apple Music

    /// The page's `serialized-server-data`: a header section (title, curator
    /// or artist, track count) and a `trackLockup` section.
    static func appleMusic(_ data: Data) -> ServicePlaylist? {
        guard let json = script(in: data, opening: #"<script type="application/json" id="serialized-server-data">"#),
              let root = (try? JSONSerialization.jsonObject(with: json)) else { return nil }
        let sections = InnerTubeJSON.all("sections", in: root).compactMap { $0 as? [[String: Any]] }.first ?? []
        guard let header = sections.first(where: { ($0["itemKind"] as? String) == "containerDetailHeaderLockup" })
                .flatMap({ ($0["items"] as? [[String: Any]])?.first }),
              let list = sections.first(where: { ($0["itemKind"] as? String) == "trackLockup" })?["items"] as? [[String: Any]]
        else { return nil }
        let author = (header["subtitleLinks"] as? [[String: Any]])?.compactMap { $0["title"] as? String }.joined(separator: ", ")
        let tracks = list.compactMap { t -> ServiceTrack? in
            guard let title = t["title"] as? String, !title.isEmpty else { return nil }
            var artists = (t["subtitleLinks"] as? [[String: Any]])?.compactMap { $0["title"] as? String } ?? []
            // Album tracks name no artist of their own: the album's.
            if artists.isEmpty, let name = t["artistName"] as? String, !name.isEmpty { artists = [name] }
            if artists.isEmpty, let author, !author.isEmpty { artists = [author] }
            let ms = (t["duration"] as? NSNumber)?.doubleValue
            return ServiceTrack(title: title, artists: artists, duration: ms.map { $0 / 1000 })
        }
        return ServicePlaylist(name: header["title"] as? String ?? "", author: author.flatMap { $0.isEmpty ? nil : $0 },
                               tracks: tracks, declaredCount: (header["trackCount"] as? NSNumber)?.intValue)
    }

    // MARK: YouTube Music

    /// A `browse` answer: the header's title and the first 100 rows, with the
    /// token for the next ones.
    static func youTubeMusic(_ data: Data) -> (ServicePlaylist, String?)? {
        guard let root = InnerTubeJSON.object(data) else { return nil }
        let header = (InnerTubeJSON.first("musicResponsiveHeaderRenderer", in: root)
            ?? InnerTubeJSON.first("musicDetailHeaderRenderer", in: root)) as? [String: Any]
        let name = InnerTubeJSON.text(header?["title"])
        let author = InnerTubeJSON.text(header?["straplineTextOne"])
        let rows = InnerTubeJSON.all("musicResponsiveListItemRenderer", in: root).compactMap { $0 as? [String: Any] }
        guard !rows.isEmpty || !name.isEmpty else { return nil }
        let albumArtist = author.isEmpty ? nil : author
        let tracks = rows.compactMap { youTubeTrack($0, albumArtist: albumArtist) }
        return (ServicePlaylist(name: name, author: albumArtist, tracks: tracks), continuation(in: root))
    }

    /// A continuation answer: more rows, and the next token.
    static func youTubeMusicContinuation(_ data: Data) -> ([ServiceTrack], String?)? {
        guard let root = InnerTubeJSON.object(data) else { return nil }
        let rows = InnerTubeJSON.all("musicResponsiveListItemRenderer", in: root).compactMap { $0 as? [String: Any] }
        guard !rows.isEmpty else { return nil }
        return (rows.compactMap { youTubeTrack($0, albumArtist: nil) }, continuation(in: root))
    }

    private static func continuation(in root: Any) -> String? {
        if let command = InnerTubeJSON.first("continuationCommand", in: root) as? [String: Any],
           let token = command["token"] as? String { return token }
        if let next = InnerTubeJSON.first("nextContinuationData", in: root) as? [String: Any],
           let token = next["continuation"] as? String { return token }
        return nil
    }

    /// Title in the first column; artists are the second column's runs that
    /// link to an artist page (else its first run: an uploader's channel).
    private static func youTubeTrack(_ row: [String: Any], albumArtist: String?) -> ServiceTrack? {
        let columns = (row["flexColumns"] as? [[String: Any]])?.compactMap {
            ($0["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"] as? [String: Any]
        } ?? []
        guard let titleRuns = columns.first?["runs"] as? [[String: Any]] else { return nil }
        let rawTitle = titleRuns.compactMap { $0["text"] as? String }.joined()
        guard !rawTitle.isEmpty else { return nil }
        let runs = columns.count > 1 ? (columns[1]["runs"] as? [[String: Any]] ?? []) : []
        var artists = runs.filter { run in
            let endpoint = (run["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
            let id = endpoint?["browseId"] as? String ?? ""
            let type = InnerTubeJSON.first("pageType", in: endpoint ?? [:]) as? String
            return type == "MUSIC_PAGE_TYPE_ARTIST" || type == "MUSIC_PAGE_TYPE_USER_CHANNEL" || id.hasPrefix("UC")
        }.compactMap { $0["text"] as? String }
        let isVideo = (InnerTubeJSON.first("musicVideoType", in: row) as? String).map { $0 != "MUSIC_VIDEO_TYPE_ATV" } ?? false
        var title = rawTitle
        // An uploader's line: "PARTYNEXTDOOR & DRAKE", "@TheMarias".
        if artists.isEmpty, let first = runs.first?["text"] as? String, !first.isEmpty {
            let name = first.hasPrefix("@") ? String(first.dropFirst()) : first
            let parts = name.components(separatedBy: " & ").flatMap { $0.components(separatedBy: ", ") }
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            artists = parts.count > 1 ? parts : [name]
        }
        if artists.isEmpty, let albumArtist { artists = [albumArtist] }
        if isVideo { (title, artists) = videoTitle(rawTitle, channel: artists) }
        let fixed = (row["fixedColumns"] as? [[String: Any]])?.first
        let length = InnerTubeJSON.text((fixed?["musicResponsiveListItemFixedColumnRenderer"] as? [String: Any])?["text"])
        let video = (InnerTubeJSON.first("videoId", in: row) as? String).flatMap { $0.count == 11 ? $0 : nil }
        return ServiceTrack(title: title, artists: artists.map(YouTubeSearch.artistName(ofChannel:)),
                            duration: YouTubeSearch.duration(length), videoId: video)
    }

    /// A video's title, "Artist - Title (Official Video)", as a song: the
    /// part before " - " is the artist when the channel is not a credit.
    static func videoTitle(_ raw: String, channel: [String]) -> (String, [String]) {
        let cleaned = YouTubeMatching.cleaned(raw).trimmingCharacters(in: .whitespaces)
        for separator in [" - ", " – ", " — "] {
            if let range = cleaned.range(of: separator) {
                let artist = cleaned[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                let title = cleaned[range.upperBound...].trimmingCharacters(in: .whitespaces)
                guard !artist.isEmpty, !title.isEmpty else { break }
                // « DaftPunkVEVO » is Daft Punk: compared without spaces.
                func key(_ s: String) -> String { TextNormalizer.normalize(s).replacingOccurrences(of: " ", with: "") }
                let channelNames = channel.map(YouTubeSearch.artistName(ofChannel:))
                return (title, [artist] + channelNames.filter { key($0) != key(artist) })
            }
        }
        return (cleaned.isEmpty ? raw : cleaned, channel)
    }

    // MARK: Shared

    /// The text of the `<script>` opened by `opening`.
    static func script(in data: Data, opening: String) -> Data? {
        let html = String(decoding: data, as: UTF8.self)
        guard let start = html.range(of: opening),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex) else { return nil }
        return Data(html[start.upperBound..<end.lowerBound].utf8)
    }
}

extension UUID {
    /// A UUID made from `key`, always the same for the same key.
    init(stable key: String) {
        let digest = Array(SHA256.hash(data: Data(key.utf8)))
        var bytes = (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                     digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15])
        bytes.6 = (bytes.6 & 0x0F) | 0x50 // version 5 style
        bytes.8 = (bytes.8 & 0x3F) | 0x80 // RFC 4122 variant
        self.init(uuid: bytes)
    }
}
