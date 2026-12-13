import Foundation

/// An artist credit.
public struct ArtistRef: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// A track of the catalog. The catalog gives only metadata: the audio always
/// comes from a torrent (see `SourceResolver`).
///
/// Decodes both shapes the catalog uses: search results (`artistIds` /
/// `artistNames`) and release / artist pages (`artists: [{artistId, name}]`).
public struct Track: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let artists: [ArtistRef]
    public let releaseId: String?
    public let artworkURL: URL?
    /// Seconds.
    public let duration: TimeInterval
    public let isrc: String?
    public let explicit: Bool
    public let trackNumber: Int?
    public let discNumber: Int?
    /// Filled in when the track comes from a release page.
    public var releaseTitle: String?

    public var artistLine: String { artists.map(\.name).joined(separator: ", ") }
    public var primaryArtist: String { artists.first?.name ?? "" }

    /// This track with another cover.
    public func withArtwork(_ url: URL?) -> Track {
        Track(id: id, title: title, artists: artists, releaseId: releaseId, artworkURL: url, duration: duration,
              isrc: isrc, explicit: explicit, trackNumber: trackNumber, discNumber: discNumber, releaseTitle: releaseTitle)
    }

    public init(id: String, title: String, artists: [ArtistRef], releaseId: String? = nil,
                artworkURL: URL? = nil, duration: TimeInterval = 0, isrc: String? = nil,
                explicit: Bool = false, trackNumber: Int? = nil, discNumber: Int? = nil,
                releaseTitle: String? = nil) {
        self.id = id
        self.title = title
        self.artists = artists
        self.releaseId = releaseId
        self.artworkURL = artworkURL
        self.duration = duration
        self.isrc = isrc
        self.explicit = explicit
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.releaseTitle = releaseTitle
    }

    enum CodingKeys: String, CodingKey {
        case id, trackId, title, artists, artistIds, artistNames, releaseId, artwork, artworkURL
        case duration, isrc, explicit, trackNumber, discNumber, releaseTitle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let decodedId = try c.decodeLossyString(.trackId) ?? c.decodeLossyString(.id) else {
            throw DecodingError.keyNotFound(CodingKeys.id, .init(codingPath: c.codingPath, debugDescription: "track id"))
        }
        id = decodedId
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        artists = try Self.decodeArtists(c)
        releaseId = try c.decodeLossyString(.releaseId)
        artworkURL = try c.decodeURL(.artworkURL) ?? c.decodeURL(.artwork)
        duration = CatalogDuration.seconds(try c.decodeLossyDouble(.duration))
        isrc = try c.decodeIfPresent(String.self, forKey: .isrc)
        explicit = (try? c.decodeIfPresent(Bool.self, forKey: .explicit)) ?? false
        trackNumber = try c.decodeLossyInt(.trackNumber)
        discNumber = try c.decodeLossyInt(.discNumber)
        releaseTitle = try c.decodeIfPresent(String.self, forKey: .releaseTitle)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(artists, forKey: .artists)
        try c.encodeIfPresent(releaseId, forKey: .releaseId)
        try c.encodeIfPresent(artworkURL, forKey: .artworkURL)
        try c.encode(duration * 1000, forKey: .duration)
        try c.encodeIfPresent(isrc, forKey: .isrc)
        try c.encode(explicit, forKey: .explicit)
        try c.encodeIfPresent(trackNumber, forKey: .trackNumber)
        try c.encodeIfPresent(discNumber, forKey: .discNumber)
        try c.encodeIfPresent(releaseTitle, forKey: .releaseTitle)
    }

    static func decodeArtists(_ c: KeyedDecodingContainer<CodingKeys>) throws -> [ArtistRef] {
        if let list = try? c.decodeIfPresent([CatalogArtistCredit].self, forKey: .artists) {
            return list.map(\.ref)
        }
        let names = (try? c.decodeIfPresent([String].self, forKey: .artistNames)) ?? []
        let ids = (try? c.decodeIfPresent([String].self, forKey: .artistIds)) ?? []
        return names.enumerated().map { i, name in ArtistRef(id: i < ids.count ? ids[i] : "", name: name) }
    }
}

/// An album / EP / single.
public struct Release: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case album = "ALBUM", ep = "EP", single = "SINGLE", compilation = "COMPILATION", other
        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self).uppercased()
            self = Kind(rawValue: raw) ?? .other
        }
    }

    public let id: String
    public let title: String
    public let artists: [ArtistRef]
    public let kind: Kind
    public let releaseDate: Date?
    public let label: String?
    public let artworkURL: URL?
    public let trackCount: Int?
    public let discCount: Int?
    /// Empty in search results; filled by `CatalogClient.release(id:)`.
    public var tracks: [Track]
    /// The catalog genre, when the listing gave it (an album page, an
    /// artist's releases): the mixes learn it without asking again.
    public let genreId: String?

    public var artistLine: String { artists.map(\.name).joined(separator: ", ") }
    public var year: Int? { releaseDate.map { Calendar(identifier: .gregorian).component(.year, from: $0) } }

    enum CodingKeys: String, CodingKey {
        case id, releaseId, title, artists, artistIds, artistNames, releaseType, kind, releaseDate
        case label, artwork, artworkURL, trackCount, discCount, tracks, genreId
    }

    public init(id: String, title: String, artists: [ArtistRef], kind: Kind = .album, releaseDate: Date? = nil,
                label: String? = nil, artworkURL: URL? = nil, trackCount: Int? = nil, discCount: Int? = nil,
                tracks: [Track] = [], genreId: String? = nil) {
        self.id = id
        self.title = title
        self.artists = artists
        self.kind = kind
        self.releaseDate = releaseDate
        self.label = label
        self.artworkURL = artworkURL
        self.trackCount = trackCount
        self.discCount = discCount
        self.tracks = tracks
        self.genreId = genreId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let decodedId = try c.decodeLossyString(.releaseId) ?? c.decodeLossyString(.id) else {
            throw DecodingError.keyNotFound(CodingKeys.id, .init(codingPath: c.codingPath, debugDescription: "release id"))
        }
        id = decodedId
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        if let list = try? c.decodeIfPresent([CatalogArtistCredit].self, forKey: .artists) {
            artists = list.map(\.ref)
        } else {
            let names = (try? c.decodeIfPresent([String].self, forKey: .artistNames)) ?? []
            let ids = (try? c.decodeIfPresent([String].self, forKey: .artistIds)) ?? []
            artists = names.enumerated().map { i, n in ArtistRef(id: i < ids.count ? ids[i] : "", name: n) }
        }
        kind = (try? c.decodeIfPresent(Kind.self, forKey: .releaseType))
            ?? (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? .album
        releaseDate = (try c.decodeIfPresent(String.self, forKey: .releaseDate)).flatMap(CatalogDate.parse)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        artworkURL = try c.decodeURL(.artworkURL) ?? c.decodeURL(.artwork)
        trackCount = try c.decodeLossyInt(.trackCount)
        discCount = try c.decodeLossyInt(.discCount)
        let decoded = (try? c.decodeIfPresent([Track].self, forKey: .tracks)) ?? []
        let releaseTitle = title
        tracks = decoded.map { var t = $0; t.releaseTitle = t.releaseTitle ?? releaseTitle; return t }
        genreId = try c.decodeLossyString(.genreId)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(artists, forKey: .artists)
        try c.encode(kind.rawValue, forKey: .releaseType)
        try c.encodeIfPresent(releaseDate.map(CatalogDate.format), forKey: .releaseDate)
        try c.encodeIfPresent(label, forKey: .label)
        try c.encodeIfPresent(artworkURL, forKey: .artworkURL)
        try c.encodeIfPresent(trackCount, forKey: .trackCount)
        try c.encodeIfPresent(discCount, forKey: .discCount)
        try c.encode(tracks, forKey: .tracks)
        try c.encodeIfPresent(genreId, forKey: .genreId)
    }
}

/// An artist page.
public struct Artist: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let avatarURL: URL?
    public let bannerURL: URL?
    public let bio: String?
    public var topTracks: [Track]
    public var albums: [Release]
    public var singles: [Release]
    public var compilations: [Release]

    enum CodingKeys: String, CodingKey {
        case id, artistId, name, displayName, avatar, banner, bio, topTracks, albums, singles, compilations
    }

    public init(id: String, name: String, avatarURL: URL? = nil, bannerURL: URL? = nil, bio: String? = nil,
                topTracks: [Track] = [], albums: [Release] = [], singles: [Release] = [], compilations: [Release] = []) {
        self.id = id
        self.name = name
        self.avatarURL = avatarURL
        self.bannerURL = bannerURL
        self.bio = bio
        self.topTracks = topTracks
        self.albums = albums
        self.singles = singles
        self.compilations = compilations
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let decodedId = try c.decodeLossyString(.artistId) ?? c.decodeLossyString(.id) else {
            throw DecodingError.keyNotFound(CodingKeys.id, .init(codingPath: c.codingPath, debugDescription: "artist id"))
        }
        id = decodedId
        name = try c.decodeIfPresent(String.self, forKey: .displayName)
            ?? c.decodeIfPresent(String.self, forKey: .name) ?? ""
        avatarURL = try c.decodeURL(.avatar)
        bannerURL = try c.decodeURL(.banner)
        bio = try c.decodeIfPresent(String.self, forKey: .bio)
        topTracks = (try? c.decodeIfPresent([Track].self, forKey: .topTracks)) ?? []
        albums = (try? c.decodeIfPresent([Release].self, forKey: .albums)) ?? []
        singles = (try? c.decodeIfPresent([Release].self, forKey: .singles)) ?? []
        compilations = (try? c.decodeIfPresent([Release].self, forKey: .compilations)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(avatarURL, forKey: .avatar)
        try c.encodeIfPresent(bannerURL, forKey: .banner)
        try c.encodeIfPresent(bio, forKey: .bio)
        try c.encode(topTracks, forKey: .topTracks)
        try c.encode(albums, forKey: .albums)
        try c.encode(singles, forKey: .singles)
        try c.encode(compilations, forKey: .compilations)
    }
}

extension Artist {
    /// Adds the releases the artist page left out (it lists ten of each kind
    /// at most): albums, singles and EPs, compilations, newest first, after
    /// the ones the page already shows.
    public mutating func addReleases(_ more: [Release]) {
        var known = Set((albums + singles + compilations).map(\.id))
        let fresh = more.filter { known.insert($0.id).inserted }
            .sorted { ($0.releaseDate ?? .distantPast) > ($1.releaseDate ?? .distantPast) }
        for release in fresh {
            switch release.kind {
            case .single, .ep: singles.append(release)
            case .compilation: compilations.append(release)
            case .album, .other: albums.append(release)
            }
        }
    }
}

/// One list of search results, loaded page by page.
public enum SearchKind: String, Sendable, CaseIterable {
    case tracks, releases, artists
}

/// `GET /search` result.
public struct SearchResults: Decodable, Sendable {
    public var tracks: [Track]
    public var releases: [Release]
    public var artists: [ArtistSummary]
    /// Where each list's next page starts; absent when the list is complete.
    public var nextOffsets: [SearchKind: Int] = [:]

    public static let empty = SearchResults(tracks: [], releases: [], artists: [])

    public init(tracks: [Track], releases: [Release], artists: [ArtistSummary]) {
        self.tracks = tracks
        self.releases = releases
        self.artists = artists
    }

    enum CodingKeys: String, CodingKey { case tracks, releases, artists }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tracks = (try? c.decodeIfPresent(LossyArray<Track>.self, forKey: .tracks))?.elements ?? []
        releases = (try? c.decodeIfPresent(LossyArray<Release>.self, forKey: .releases))?.elements ?? []
        artists = (try? c.decodeIfPresent(LossyArray<ArtistSummary>.self, forKey: .artists))?.elements ?? []
    }

    public func hasMore(_ kind: SearchKind) -> Bool { nextOffsets[kind] != nil }

    /// These results with the next page of `kind` appended (items already
    /// shown are skipped).
    public func appending(_ page: SearchResults, of kind: SearchKind) -> SearchResults {
        var r = self
        switch kind {
        case .tracks:
            let ids = Set(tracks.map(\.id))
            r.tracks += page.tracks.filter { !ids.contains($0.id) }
        case .releases:
            let ids = Set(releases.map(\.id))
            r.releases = DeezerCatalog.distinctReleases(releases + page.releases.filter { !ids.contains($0.id) })
        case .artists:
            let ids = Set(artists.map(\.id))
            r.artists += page.artists.filter { !ids.contains($0.id) }
        }
        r.nextOffsets[kind] = page.nextOffsets[kind]
        return r
    }
}

/// An artist in search results.
public struct ArtistSummary: Decodable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let avatarURL: URL?

    enum CodingKeys: String, CodingKey { case id, artistId, name, displayName, avatar }

    public init(id: String, name: String, avatarURL: URL? = nil) {
        self.id = id
        self.name = name
        self.avatarURL = avatarURL
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeLossyString(.artistId) ?? c.decodeLossyString(.id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .displayName)
            ?? c.decodeIfPresent(String.self, forKey: .name) ?? ""
        avatarURL = try c.decodeURL(.avatar)
    }
}

// MARK: - Decoding helpers

struct CatalogArtistCredit: Decodable {
    let artistId: String?
    let id: String?
    let name: String?
    let displayName: String?
    var ref: ArtistRef { ArtistRef(id: artistId ?? id ?? "", name: displayName ?? name ?? "") }
}

/// Decodes an array, dropping the elements that fail instead of failing it all.
struct LossyArray<Element: Decodable>: Decodable {
    let elements: [Element]
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        var out: [Element] = []
        while !c.isAtEnd {
            if let e = try? c.decode(Element.self) { out.append(e) } else { _ = try? c.decode(Skip.self) }
        }
        elements = out
    }
    private struct Skip: Decodable {}
}

enum CatalogDuration {
    /// The catalog sends milliseconds (the web app treats anything over 1000 as ms).
    static func seconds(_ value: Double?) -> TimeInterval {
        guard let value, value > 0 else { return 0 }
        return value > 1000 ? value / 1000 : value
    }
}

enum CatalogDate {
    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain = ISO8601DateFormatter()

    static func parse(_ s: String) -> Date? {
        if let d = withFraction.date(from: s) ?? plain.date(from: s) { return d }
        // "2001", "2001-03-12"
        let parts = s.split(separator: "-").compactMap { Int($0) }
        guard let y = parts.first else { return nil }
        var comps = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(identifier: "UTC"), year: y)
        comps.month = parts.count > 1 ? parts[1] : 1
        comps.day = parts.count > 2 ? parts[2] : 1
        return comps.date
    }

    static func format(_ d: Date) -> String { withFraction.string(from: d) }
}

extension KeyedDecodingContainer {
    func decodeLossyString(_ key: Key) throws -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: key), !s.isEmpty { return s }
        if let i = try? decodeIfPresent(Int64.self, forKey: key) { return String(i) }
        return nil
    }

    func decodeLossyInt(_ key: Key) throws -> Int? {
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return i }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return Int(s) }
        return nil
    }

    func decodeLossyDouble(_ key: Key) throws -> Double? {
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return d }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return Double(s) }
        return nil
    }

    func decodeURL(_ key: Key) throws -> URL? {
        guard let s = try? decodeIfPresent(String.self, forKey: key), !s.isEmpty else { return nil }
        return URL(string: s)
    }
}
