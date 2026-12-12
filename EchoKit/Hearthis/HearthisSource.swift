import Foundation

/// A DJ set, mix or live recording on hearthis.at.
public struct DJSet: Hashable, Sendable, Identifiable, Codable {
    /// "user/permalink": the set's path on hearthis.at.
    public let id: String
    public let title: String
    public let artist: String
    public let duration: TimeInterval
    public let artworkURL: URL?
    public let pageURL: URL?
    public let genre: String?
    public let plays: Int

    public static let idPrefix = "hearthis:"

    /// The set as a track of the queue: played from hearthis, never from a torrent.
    public var track: Track {
        Track(id: Self.idPrefix + id, title: title, artists: [ArtistRef(id: "", name: artist)],
              artworkURL: artworkURL, duration: duration, releaseTitle: "hearthis.at")
    }

    /// The set's path when `track` is one.
    public static func path(of track: Track) -> String? {
        track.id.hasPrefix(idPrefix) ? String(track.id.dropFirst(idPrefix.count)) : nil
    }
}

/// hearthis.at through its public API (no key): DJ sets and mixes to browse
/// and play, and a last direct source for catalog tracks uploaded there by
/// their artist. Streams are the uploads' MP3s.
public actor HearthisSource {
    public static let shared = HearthisSource()
    public static let sourceName = "hearthis.at · MP3"
    /// Shorter is a track, not a set.
    public static let minimumSetLength: TimeInterval = 20 * 60

    struct APITrack: Decodable, Equatable {
        struct User: Decodable, Equatable { let permalink: String; let username: String }
        let id: String
        let permalink: String
        let title: String
        let duration: TimeInterval
        let user: User
        let artwork_url: String?
        let permalink_url: String?
        let stream_url: String?
        let genre: String?
        let tags: String?
        let plays: Int

        enum CodingKeys: String, CodingKey { case id, permalink, title, duration, user, artwork_url, permalink_url, stream_url, genre, tags, playback_count }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try Self.string(c, .id) ?? ""
            permalink = try c.decode(String.self, forKey: .permalink)
            title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
            duration = TimeInterval(try Self.string(c, .duration) ?? "") ?? 0
            user = try c.decode(User.self, forKey: .user)
            artwork_url = try c.decodeIfPresent(String.self, forKey: .artwork_url)
            permalink_url = try c.decodeIfPresent(String.self, forKey: .permalink_url)
            stream_url = try c.decodeIfPresent(String.self, forKey: .stream_url)
            genre = try c.decodeIfPresent(String.self, forKey: .genre)
            tags = try c.decodeIfPresent(String.self, forKey: .tags)
            plays = Int(try Self.string(c, .playback_count) ?? "") ?? 0
        }

        /// The API sends numbers as strings, sometimes as numbers.
        private static func string(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) throws -> String? {
            if let s = try? c.decodeIfPresent(String.self, forKey: key) { return s }
            if let n = try? c.decodeIfPresent(Double.self, forKey: key) { return String(Int(n)) }
            return nil
        }

        var set: DJSet {
            DJSet(id: "\(user.permalink)/\(permalink)", title: HearthisSource.cleanTitle(title), artist: user.username,
                  duration: duration, artworkURL: artwork_url.flatMap(URL.init(string:)),
                  pageURL: permalink_url.flatMap(URL.init(string:)),
                  genre: genre.flatMap { $0.isEmpty || $0 == "Other" ? nil : $0 }, plays: plays)
        }
    }

    private let transport: HTTPTransport
    private let api = URL(string: "https://api-v2.hearthis.at")!
    /// The upload found for a catalog track (nil: none).
    private var found: [String: String?] = [:]

    public init(transport: HTTPTransport = URLSessionTransport()) {
        self.transport = transport
    }

    // MARK: Sets

    /// Sets and mixes of `artist`, or played by them: the most played first.
    public func sets(of artist: String) async -> [DJSet] {
        async let byName = try? await search(artist, count: 40)
        async let lives = try? await search("\(artist) live", count: 40)
        var seen = Set<String>()
        let hits = ((await byName ?? []) + (await lives ?? [])).filter { seen.insert($0.id).inserted }
        return Self.sets(hits, about: artist)
    }

    /// Sets matching words typed in the search field.
    public func search(sets query: String) async -> [DJSet] {
        guard let hits = try? await search(query, count: 30) else { return [] }
        return hits.filter { $0.duration >= Self.minimumSetLength }.map(\.set)
    }

    /// What hearthis.at plays most these days.
    public func popular() async -> [DJSet] {
        guard let hits = try? await get("feed/", ["type": "popular", "page": "1", "count": "30"]) else { return [] }
        return hits.filter { $0.duration >= Self.minimumSetLength }.map(\.set)
    }

    /// A playable URL of the set (its MP3).
    public func stream(path: String) async -> URL? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 2,
              let (data, status) = try? await transport.get(api.appendingPathComponent(parts[0]).appendingPathComponent(parts[1]).appendingPathComponent(""),
                                                           headers: ["Accept": "application/json"]),
              (200..<300).contains(status),
              let hit = try? JSONDecoder().decode(APITrack.self, from: data),
              let raw = hit.stream_url, let url = URL(string: raw)
        else { return nil }
        return url
    }

    static func sets(_ hits: [APITrack], about artist: String) -> [DJSet] {
        let name = TextNormalizer.normalize(artist)
        guard !name.isEmpty else { return [] }
        func mentions(_ text: String) -> Bool { " \(TextNormalizer.normalize(text)) ".contains(" \(name) ") }
        return hits.filter { hit in
            guard hit.duration >= minimumSetLength else { return false }
            let user = TextNormalizer.normalize(hit.user.username)
            // The artist's own uploads.
            if user == name { return true }
            // A namesake's ("Justice BL" for Justice): not theirs.
            if mentions(hit.user.username) { return false }
            // A recording of them uploaded by someone else.
            return mentions(cleanTitle(hit.title)) || mentions(hit.tags ?? "")
        }
        .sorted { $0.plays > $1.plays }
        .map(\.set)
    }

    /// "Artist_-_Live_at_X" → "Artist - Live at X".
    static func cleanTitle(_ title: String) -> String {
        guard !title.contains(" ") else { return title }
        return title.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
    }

    // MARK: Catalog tracks

    /// A playable URL of `listed` uploaded by its artist, or nil.
    public func stream(for listed: Track, in release: Release) async -> URL? {
        let path: String?
        if let known = found[listed.id] {
            path = known
        } else {
            let artists = (listed.artists + release.artists).map(\.name)
            let title = TextNormalizer.strippingEditionNoise(listed.title)
            let hits = (try? await search("\(artists.first ?? "") \(title)", count: 20)) ?? []
            path = Self.best(hits, for: listed, artists: artists).map { "\($0.user.permalink)/\($0.permalink)" }
            found[listed.id] = path
        }
        guard let path else { return nil }
        return await stream(path: path)
    }

    /// The upload by one of the artists, with the track's title and length.
    static func best(_ hits: [APITrack], for listed: Track, artists: [String]) -> APITrack? {
        let names = artists.map(TextNormalizer.normalize).filter { !$0.isEmpty }
        let wanted = TextNormalizer.songKey(title: listed.title, artist: nil)
        return hits.first { hit in
            let user = TextNormalizer.normalize(hit.user.username)
            guard names.contains(where: { user == $0 || TextNormalizer.containsName($0, in: user.split(separator: " ").map(String.init)) })
            else { return false }
            var title = cleanTitle(hit.title)
            if let dash = title.range(of: " - "), names.contains(where: { TextNormalizer.normalize(String(title[..<dash.lowerBound])).contains($0) }) {
                title = String(title[dash.upperBound...])
            }
            guard TextNormalizer.songKey(title: title, artist: nil) == wanted else { return false }
            return listed.duration <= 0 || abs(hit.duration - listed.duration) <= max(5, 0.04 * listed.duration)
        }
    }

    // MARK: Network

    private func search(_ query: String, count: Int) async throws -> [APITrack] {
        try await get("search/", ["t": query, "type": "tracks", "page": "1", "count": String(count)])
    }

    private func get(_ path: String, _ query: [String: String]) async throws -> [APITrack] {
        var components = URLComponents(url: api.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let (data, status) = try await transport.get(components.url!, headers: ["Accept": "application/json"])
        guard (200..<300).contains(status) else { throw CatalogError.http(status) }
        return try Self.parse(data)
    }

    static func parse(_ data: Data) throws -> [APITrack] {
        // An empty search answers with an object, not a list.
        guard let list = try? JSONDecoder().decode([Lossy].self, from: data) else { return [] }
        return list.compactMap(\.value)
    }

    /// One entry that does not decode does not lose the others.
    private struct Lossy: Decodable {
        let value: APITrack?
        init(from decoder: Decoder) throws { value = try? APITrack(from: decoder) }
    }
}
