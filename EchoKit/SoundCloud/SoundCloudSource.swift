import Foundation
import os

private let log = Logger(subsystem: "com.monochrome", category: "soundcloud")

/// A track on SoundCloud, as found by a search.
public struct SoundCloudTrack: Hashable, Sendable, Identifiable, Codable {
    /// SoundCloud's numeric id.
    public let id: String
    public let title: String
    /// The label's artist when SoundCloud has it, else the uploader.
    public let artist: String
    public let uploader: String
    /// Seconds.
    public let duration: TimeInterval
    public let artworkURL: URL?
    public let pageURL: URL?

    public static let idPrefix = "soundcloud:"

    public init(id: String, title: String, artist: String, uploader: String, duration: TimeInterval,
                artworkURL: URL?, pageURL: URL?) {
        self.id = id
        self.title = title
        self.artist = artist
        self.uploader = uploader
        self.duration = duration
        self.artworkURL = artworkURL
        self.pageURL = pageURL
    }

    /// The track as one of the queue: played from SoundCloud, never from a torrent.
    public var track: Track {
        Track(id: Self.idPrefix + id, title: title, artists: [ArtistRef(id: "", name: artist)],
              artworkURL: artworkURL, duration: duration, releaseTitle: "SoundCloud")
    }

    /// The SoundCloud id when `track` is one.
    public static func id(of track: Track) -> String? {
        track.id.hasPrefix(idPrefix) ? String(track.id.dropFirst(idPrefix.count)) : nil
    }
}

/// How a SoundCloud track plays.
public enum SoundCloudStream: Sendable, Equatable {
    /// AAC in fragmented-MP4 HLS: built into a local file like YouTube's
    /// (`YouTubeAudioFiles`), or streamed as is.
    case hls(YouTubeStream)
    /// A plain MP3 (older uploads), streamed.
    case progressive(URL)
}

/// SoundCloud without an account, the way its website reads it: `api-v2`
/// with the `client_id` found in soundcloud.com's scripts (fetched again when
/// SoundCloud rotates it). Tracks to search and play, and a direct source for
/// catalog tracks the artist uploaded there.
///
/// Playable: a transcoding that is neither encrypted (DRM: then nothing of
/// the track plays, its plain entries answer 404) nor a 30 s preview
/// (`snipped`, label tracks for subscribers). AAC HLS first, else the MP3.
public actor SoundCloudSource {
    public static let shared = SoundCloudSource()
    public static let sourceName = "SoundCloud"

    static let api = URL(string: "https://api-v2.soundcloud.com")!
    static let site = URL(string: "https://soundcloud.com/")!
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    static let clientIdKey = "soundcloud.clientId"
    /// A rejected client_id is looked for again at most this often.
    static let refreshInterval: TimeInterval = 5 * 60

    private let transport: HTTPTransport
    private let defaults: UserDefaults
    private var clientId: String?
    private var lastRefresh: Date?
    private var refreshing: Task<String?, Never>?
    /// Off in Réglages › Sources: no search, no match.
    public private(set) var isEnabled = true
    /// The SoundCloud track found per catalog track (nil: none).
    private var found: [String: String?] = [:]

    public init(transport: HTTPTransport = URLSessionTransport(timeout: 12), defaults: UserDefaults = .standard) {
        self.transport = transport
        self.defaults = defaults
        clientId = defaults.string(forKey: Self.clientIdKey)
    }

    public func setEnabled(_ on: Bool) { isEnabled = on }

    // MARK: Search

    /// Playable tracks matching `query` (empty when off or on failure).
    public func search(tracks query: String, limit: Int = 20) async -> [SoundCloudTrack] {
        guard isEnabled else { return [] }
        return (try? await searchTracks(query, limit: limit))?.map(\.track) ?? []
    }

    /// The SoundCloud track id of `listed` when its artist put it there
    /// (searched once, remembered).
    public func match(for listed: Track, in release: Release) async -> String? {
        guard isEnabled else { return nil }
        if let known = found[listed.id] { return known }
        let artists = (listed.artists + release.artists).map(\.name)
        let title = TextNormalizer.strippingEditionNoise(listed.title)
        guard let results = try? await searchTracks("\(artists.first ?? "") \(title)", limit: 20) else { return nil }
        let id = Self.best(results.map(\.track), for: listed, artists: artists)?.id
        found[listed.id] = id
        return id
    }

    // MARK: Stream

    /// How the track plays, with fresh URLs (valid a few hours); nil when it
    /// no longer plays (removed, DRM, a preview only) or on failure.
    public func stream(id: String) async -> SoundCloudStream? {
        guard let data = try? await get(Self.api.appendingPathComponent("tracks/\(id)")),
              let item = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let track = Self.parseTrack(item) else { return nil }
        guard let choice = track.transcoding else {
            log.notice("\(id, privacy: .public): nothing playable")
            return nil
        }
        var components = URLComponents(url: choice.url, resolvingAgainstBaseURL: false)!
        components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "track_authorization", value: track.authorization)]
        guard let url = components.url, let answer = try? await get(url),
              let object = try? JSONSerialization.jsonObject(with: answer) as? [String: Any],
              let location = (object["url"] as? String).flatMap(URL.init(string:)) else {
            log.error("\(id, privacy: .public): stream URL not resolved")
            return nil
        }
        log.notice("\(id, privacy: .public): \(choice.preset, privacy: .public) \(choice.isHLS ? "HLS" : "progressive", privacy: .public)")
        guard choice.isHLS else { return .progressive(location) }
        return .hls(YouTubeStream(videoId: "soundcloud-\(id)", url: location, headers: ["User-Agent": Self.userAgent],
                                  title: track.track.title, channel: track.track.uploader, duration: track.track.duration,
                                  kind: .upload, expires: Self.expiry(of: location), codecLabel: choice.label))
    }

    /// A placeholder URL for a matched track (`soundcloud:<id>`): the player
    /// resolves it (`stream(id:)`) only when it plays it.
    public static func placeholder(id: String) -> URL { URL(string: "soundcloud:\(id)")! }
    public static func id(ofPlaceholder url: URL) -> String? {
        url.scheme == "soundcloud" ? String(url.absoluteString.dropFirst("soundcloud:".count)) : nil
    }

    // MARK: Matching

    /// The track uploaded by one of the artists (as its label artist, its
    /// uploader, or "Artist - Title"), with the track's title and length.
    /// A remix or an edit has another title: never taken for the original.
    static func best(_ tracks: [SoundCloudTrack], for listed: Track, artists: [String]) -> SoundCloudTrack? {
        let names = artists.map(TextNormalizer.normalize).filter { !$0.isEmpty }
        let wanted = TextNormalizer.songKey(title: listed.title, artist: nil)
        func byArtist(_ name: String) -> Bool {
            let n = TextNormalizer.normalize(name)
            return !n.isEmpty && names.contains { $0 == n || n.hasPrefix($0 + " ") }
        }
        return tracks.first { t in
            var readings = [(artist: t.artist, title: t.title), (artist: t.uploader, title: t.title)]
            if let dash = t.title.range(of: " - ") {
                readings.append((String(t.title[..<dash.lowerBound]), String(t.title[dash.upperBound...])))
            }
            let named = readings.contains { byArtist($0.artist) && TextNormalizer.songKey(title: $0.title, artist: nil) == wanted }
            let sameLength = listed.duration <= 0 || abs(t.duration - listed.duration) <= max(5, 0.04 * listed.duration)
            return named && sameLength
        }
    }

    // MARK: Network

    /// One search page's playable tracks.
    func searchTracks(_ query: String, limit: Int) async throws -> [Parsed] {
        var components = URLComponents(url: Self.api.appendingPathComponent("search/tracks"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: String(limit))]
        let data = try await get(components.url!)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["collection"] as? [[String: Any]] else { return [] }
        return items.compactMap(Self.parseTrack).filter { $0.transcoding != nil }
    }

    /// GET with the client_id; a 401/403 fetches a new one, once.
    private func get(_ url: URL) async throws -> Data {
        var retried = false
        while true {
            guard let id = await currentClientId() else { throw CatalogError.http(401) }
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "client_id", value: id)]
            let (data, status) = try await transport.get(components.url!, headers: ["User-Agent": Self.userAgent, "Accept": "application/json"])
            if (200..<300).contains(status) { return data }
            guard status == 401 || status == 403, !retried else {
                log.error("HTTP \(status, privacy: .public) for \(url.path, privacy: .public)")
                throw CatalogError.http(status)
            }
            retried = true
            log.notice("client_id refused (\(status, privacy: .public)): fetching a new one")
            clientId = nil
            guard await refreshClientId(force: true) != nil else { throw CatalogError.http(status) }
        }
    }

    private func currentClientId() async -> String? {
        if let clientId { return clientId }
        return await refreshClientId(force: false)
    }

    /// Reads soundcloud.com and its scripts, last first (the client_id is in one of the last).
    private func refreshClientId(force: Bool) async -> String? {
        if let refreshing { return await refreshing.value }
        // Not again right after a try (a rejected id, or offline).
        if let last = lastRefresh, Date().timeIntervalSince(last) < (force ? Self.refreshInterval : 30) { return clientId }
        let task = Task { () -> String? in
            let headers = ["User-Agent": Self.userAgent]
            guard let (page, status) = try? await transport.get(Self.site, headers: headers), (200..<300).contains(status) else { return nil }
            for script in Self.scriptURLs(in: String(decoding: page, as: UTF8.self)).reversed() {
                guard let (js, status) = try? await transport.get(script, headers: headers), (200..<300).contains(status) else { continue }
                if let id = Self.clientId(inScript: String(decoding: js, as: UTF8.self)) { return id }
            }
            return nil
        }
        refreshing = task
        let id = await task.value
        refreshing = nil
        lastRefresh = Date()
        if let id {
            clientId = id
            defaults.set(id, forKey: Self.clientIdKey)
            log.notice("client_id found")
        } else {
            log.error("no client_id in soundcloud.com's scripts")
        }
        return id
    }

    // MARK: Parsing

    /// The page's script bundles (a-v2.sndcdn.com/assets/….js), in page order.
    static func scriptURLs(in html: String) -> [URL] {
        let pattern = #"<script[^>]+src="(https://[^"]+\.js)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(html.startIndex..., in: html)
        return regex.matches(in: html, range: range).compactMap { match in
            Range(match.range(at: 1), in: html).flatMap { URL(string: String(html[$0])) }
        }
    }

    /// `client_id:"…"` (32 letters and digits) in a script.
    static func clientId(inScript js: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"client_id\s*[:=]\s*"([A-Za-z0-9]{32})""#),
              let match = regex.firstMatch(in: js, range: NSRange(js.startIndex..., in: js)),
              let range = Range(match.range(at: 1), in: js) else { return nil }
        return String(js[range])
    }

    /// A transcoding the player can use.
    struct Transcoding: Equatable {
        let url: URL
        let isHLS: Bool
        let preset: String
        /// "AAC 160 kbit/s".
        var label: String {
            if preset.hasPrefix("aac_"), let rate = Int(preset.dropFirst(4).replacingOccurrences(of: "k", with: "")) { return "AAC \(rate) kbit/s" }
            return "MP3 128 kbit/s"
        }
    }

    /// A track from the API, with what plays.
    struct Parsed: Equatable {
        let track: SoundCloudTrack
        let authorization: String
        /// nil: not playable here.
        let transcoding: Transcoding?
    }

    static func parseTrack(_ item: [String: Any]) -> Parsed? {
        func string(_ v: Any?) -> String? {
            switch v {
            case let s as String: return s.isEmpty ? nil : s
            case let n as NSNumber: return n.stringValue
            default: return nil
            }
        }
        guard (string(item["kind"]) ?? "track") == "track", let id = string(item["id"]), let title = string(item["title"]) else { return nil }
        let user = item["user"] as? [String: Any]
        let uploader = string(user?["username"]) ?? ""
        let publisher = item["publisher_metadata"] as? [String: Any]
        let artist = string(publisher?["artist"]) ?? uploader
        let artwork = (string(item["artwork_url"]) ?? string(user?["avatar_url"]))
            .map { $0.replacingOccurrences(of: "-large.", with: "-t500x500.") }
        let track = SoundCloudTrack(id: id, title: title, artist: artist, uploader: uploader,
                                    duration: (item["duration"] as? Double ?? 0) / 1000,
                                    artworkURL: artwork.flatMap(URL.init(string:)),
                                    pageURL: string(item["permalink_url"]).flatMap(URL.init(string:)))
        let media = (item["media"] as? [String: Any])?["transcodings"] as? [[String: Any]] ?? []
        let policy = string(item["policy"])?.uppercased()
        let playable = item["streamable"] as? Bool != false && policy != "BLOCK" && policy != "SNIP"
        return Parsed(track: track, authorization: string(item["track_authorization"]) ?? "",
                      transcoding: playable ? bestTranscoding(media) : nil)
    }

    /// AAC HLS (best quality first), else the MP3; nil when any is encrypted
    /// (their plain neighbours answer 404) or all are previews.
    static func bestTranscoding(_ list: [[String: Any]]) -> Transcoding? {
        struct Entry { let url: URL; let proto: String; let mime: String; let preset: String }
        var entries: [Entry] = []
        for item in list {
            let format = item["format"] as? [String: Any]
            let proto = (format?["protocol"] as? String ?? "").lowercased()
            if proto.contains("encrypted") { return nil }
            guard item["snipped"] as? Bool != true, let url = (item["url"] as? String).flatMap(URL.init(string:)) else { continue }
            entries.append(Entry(url: url, proto: proto, mime: (format?["mime_type"] as? String ?? "").lowercased(),
                                 preset: item["preset"] as? String ?? ""))
        }
        let aac = entries.filter { $0.proto == "hls" && $0.mime.hasPrefix("audio/mp4") }
            .sorted { rate($0.preset) > rate($1.preset) }
        if let best = aac.first { return Transcoding(url: best.url, isHLS: true, preset: best.preset) }
        if let mp3 = entries.first(where: { $0.proto == "progressive" && $0.mime.hasPrefix("audio/mpeg") }) {
            return Transcoding(url: mp3.url, isHLS: false, preset: mp3.preset)
        }
        return nil
    }

    private static func rate(_ preset: String) -> Int {
        Int(preset.drop { !$0.isNumber }.prefix { $0.isNumber }) ?? 0
    }

    /// The signed URL's `expires` (epoch seconds), else in an hour.
    static func expiry(of url: URL) -> Date {
        let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "expires" }?.value
        return value.flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:)) ?? Date().addingTimeInterval(3600)
    }
}
