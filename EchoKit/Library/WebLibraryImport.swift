import Foundation

/// The file the web version's Réglages › Exporter la bibliothèque writes
/// (`monochrome-library-YYYY-MM-DD.json`). Its ids belong to the web's
/// catalog, so every item is looked up again in ours. History is not read:
/// the export drops its dates.
public struct WebLibraryExport: Decodable, Sendable {
    public var tracks: [WebTrack]
    public var albums: [WebAlbum]
    public var artists: [WebArtist]
    public var playlists: [WebPlaylist]
    public var folders: [WebFolder]

    public var isEmpty: Bool { tracks.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty && folders.isEmpty }

    enum Key: String, CodingKey {
        case favorites_tracks, favorites_albums, favorites_artists, user_playlists, user_folders
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func list<T: Decodable>(_ key: Key) -> [T] {
            (try? c.decodeIfPresent(LossyArray<T>.self, forKey: key))?.elements ?? []
        }
        tracks = list(.favorites_tracks)
        albums = list(.favorites_albums)
        artists = list(.favorites_artists)
        playlists = list(.user_playlists)
        folders = list(.user_folders)
        guard c.contains(.favorites_tracks) || c.contains(.user_playlists) || c.contains(.favorites_albums)
            || c.contains(.favorites_artists) || c.contains(.user_folders) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Not a Monochrome library export"))
        }
    }

    public init(tracks: [WebTrack] = [], albums: [WebAlbum] = [], artists: [WebArtist] = [],
                playlists: [WebPlaylist] = [], folders: [WebFolder] = []) {
        self.tracks = tracks
        self.albums = albums
        self.artists = artists
        self.playlists = playlists
        self.folders = folders
    }

    /// Another export's items after this one's (several files read as one).
    public mutating func append(_ other: WebLibraryExport) {
        tracks += other.tracks
        albums += other.albums
        artists += other.artists
        playlists += other.playlists
        folders += other.folders
    }

    public static func decode(_ data: Data) throws -> WebLibraryExport {
        try JSONDecoder().decode(WebLibraryExport.self, from: data)
    }
}

public struct WebArtistRef: Decodable, Sendable, Hashable {
    public var name: String?
}

public struct WebTrack: Decodable, Sendable {
    public var id: String
    public var title: String
    public var duration: TimeInterval?
    public var isrc: String?
    public var artistName: String?
    /// Further credits, tried in turn when the first finds nothing ("A, B"
    /// split where a name may itself hold a comma).
    public var otherArtists: [String] = []
    public var addedAt: Date?

    enum Key: String, CodingKey { case id, title, duration, isrc, artist, artists, addedAt, isPodcast, isTracker, type }

    /// `id`: the same for the same song wherever it appears, so it is looked up once.
    public init(id: String, title: String, artistName: String?, otherArtists: [String] = [], duration: TimeInterval? = nil,
                isrc: String? = nil, addedAt: Date? = nil) {
        self.id = id
        self.title = title
        self.artistName = artistName
        self.otherArtists = otherArtists
        self.duration = duration
        self.isrc = isrc
        self.addedAt = addedAt
    }

    /// A track from a file or a page: its id is its song key.
    public init(title: String, artists: [String], duration: TimeInterval? = nil, isrc: String? = nil, addedAt: Date? = nil) {
        let isrc = isrc.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0.trimmingCharacters(in: .whitespaces) }
        self.init(id: isrc ?? TextNormalizer.songKey(title: title, artist: artists.first),
                  title: title, artistName: artists.first, otherArtists: Array(artists.dropFirst()),
                  duration: duration, isrc: isrc, addedAt: addedAt)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        // Podcasts, tracker modules and videos have no counterpart here.
        if (try? c.decodeIfPresent(Bool.self, forKey: .isPodcast)) == true
            || (try? c.decodeIfPresent(Bool.self, forKey: .isTracker)) == true
            || (try? c.decodeIfPresent(String.self, forKey: .type)) == "video" {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unsupported item"))
        }
        id = try WebJSON.id(c, .id)
        title = try c.decode(String.self, forKey: .title)
        duration = try? c.decodeIfPresent(Double.self, forKey: .duration)
        isrc = try? c.decodeIfPresent(String.self, forKey: .isrc)
        let main = (try? c.decodeIfPresent(WebArtistRef.self, forKey: .artist))?.name
        let first = (try? c.decodeIfPresent([WebArtistRef].self, forKey: .artists))?.first?.name
        artistName = main ?? first
        addedAt = WebJSON.date(c, .addedAt)
    }
}

public struct WebAlbum: Decodable, Sendable {
    public var title: String
    public var artistName: String?
    public var addedAt: Date?

    enum Key: String, CodingKey { case title, artist, addedAt }

    public init(title: String, artistName: String?, addedAt: Date? = nil) {
        self.title = title
        self.artistName = artistName
        self.addedAt = addedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        title = try c.decode(String.self, forKey: .title)
        artistName = (try? c.decodeIfPresent(WebArtistRef.self, forKey: .artist))?.name
        addedAt = WebJSON.date(c, .addedAt)
    }
}

public struct WebArtist: Decodable, Sendable {
    public var name: String
    public var addedAt: Date?

    enum Key: String, CodingKey { case name, addedAt }

    public init(name: String, addedAt: Date? = nil) {
        self.name = name
        self.addedAt = addedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        name = try c.decode(String.self, forKey: .name)
        addedAt = WebJSON.date(c, .addedAt)
    }
}

public struct WebPlaylist: Decodable, Sendable {
    public var id: String
    public var name: String
    public var tracks: [WebTrack]
    public var createdAt: Date?
    public var updatedAt: Date?
    /// Kept as the playlist's description (« Importée depuis Spotify »).
    public var notes: String?

    enum Key: String, CodingKey { case id, name, title, tracks, createdAt, updatedAt }

    public init(id: String = UUID().uuidString, name: String, tracks: [WebTrack], createdAt: Date? = nil,
                updatedAt: Date? = nil, notes: String? = nil) {
        self.id = id
        self.name = name
        self.tracks = tracks
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.notes = notes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        id = try WebJSON.id(c, .id)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "Playlist"
        tracks = (try? c.decodeIfPresent(LossyArray<WebTrack>.self, forKey: .tracks))?.elements ?? []
        createdAt = WebJSON.date(c, .createdAt)
        updatedAt = WebJSON.date(c, .updatedAt)
    }
}

public struct WebFolder: Decodable, Sendable {
    public var id: String
    public var name: String
    public var playlistIds: [String]
    public var createdAt: Date?

    enum Key: String, CodingKey { case id, name, playlists, createdAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        id = try WebJSON.id(c, .id)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Dossier"
        playlistIds = (try? c.decodeIfPresent([String].self, forKey: .playlists)) ?? []
        createdAt = WebJSON.date(c, .createdAt)
    }
}

enum WebJSON {
    /// Ids are numbers (catalog items) or strings (UUIDs, prefixed ids).
    static func id<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) throws -> String {
        if let s = try? c.decode(String.self, forKey: key) { return s }
        if let n = try? c.decode(Int64.self, forKey: key) { return String(n) }
        throw DecodingError.keyNotFound(key, .init(codingPath: c.codingPath, debugDescription: "missing id"))
    }

    /// The web stores milliseconds since 1970 (or, rarely, an ISO date).
    static func date<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Date? {
        if let ms = try? c.decodeIfPresent(Double.self, forKey: key) {
            return Date(timeIntervalSince1970: ms > 1e11 ? ms / 1000 : ms)
        }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) {
            return ISO8601DateFormatter().date(from: s)
        }
        return nil
    }
}

/// What an import found in our catalog, ready for `UserLibrary.merge`.
public struct WebLibraryImport: Sendable {
    public var likedTracks: [Saved<Track>] = []
    public var savedReleases: [Saved<Release>] = []
    public var followedArtists: [Saved<FollowedArtist>] = []
    public var playlists: [Playlist] = []
    public var folders: [PlaylistFolder] = []
    /// Items not found, as « Titre — Artiste ».
    public var missing: [String] = []

    public var foundCount: Int {
        likedTracks.count + savedReleases.count + followedArtists.count + playlists.reduce(0) { $0 + $1.tracks.count }
    }

    /// Looks every item up in `catalog`, a few at a time. `progress` gets
    /// (done, total) after each lookup.
    public static func run(_ export: WebLibraryExport, catalog: any MusicCatalog, now: Date = Date(),
                           progress: @escaping @Sendable (Int, Int) async -> Void = { _, _ in }) async -> WebLibraryImport {
        // Each distinct track once, wherever it appears.
        var uniqueTracks: [String: WebTrack] = [:]
        for t in export.tracks + export.playlists.flatMap(\.tracks) where uniqueTracks[t.id] == nil { uniqueTracks[t.id] = t }
        let total = uniqueTracks.count + export.albums.count + export.artists.count
        let counter = Counter()

        let tracks = await lookup(Array(uniqueTracks.values)) { t -> (String, Track?) in
            var found = try? await catalog.matchTrack(title: t.title, artist: t.artistName ?? "", isrc: t.isrc, duration: t.duration)
            // The other credits, then the whole line ("Tyler, The Creator" split in two).
            var others = Array(t.otherArtists.prefix(2))
            if !t.otherArtists.isEmpty, let main = t.artistName { others.append(([main] + t.otherArtists).joined(separator: ", ")) }
            for artist in others where found == nil {
                found = try? await catalog.matchTrack(title: t.title, artist: artist, isrc: nil, duration: t.duration)
            }
            // "Song - From “Film”", "Song - 2011 Remaster", "Song (Live)"… without its suffix.
            let simple = simplifiedTitle(t.title)
            if found == nil, simple != t.title, !simple.isEmpty {
                found = try? await catalog.matchTrack(title: simple, artist: t.artistName ?? "", isrc: nil, duration: t.duration)
            }
            await progress(await counter.next(), total)
            return (t.id, found)
        }
        let byWebId = Dictionary(tracks.map { ($0.0, $0.1) }, uniquingKeysWith: { a, _ in a })
        let albums = await lookup(export.albums) { a -> (WebAlbum, Release?) in
            let found = try? await catalog.matchRelease(title: a.title, artist: a.artistName ?? "")
            await progress(await counter.next(), total)
            return (a, found)
        }
        let artists = await lookup(export.artists) { a -> (WebArtist, ArtistSummary?) in
            let found = try? await catalog.matchArtist(name: a.name)
            await progress(await counter.next(), total)
            return (a, found)
        }

        var result = WebLibraryImport()
        var missingTracks = Set<String>()
        func found(_ t: WebTrack) -> Track? {
            if let hit = byWebId[t.id] ?? nil { return hit }
            if missingTracks.insert(t.id).inserted { result.missing.append([t.title, t.artistName].compactMap { $0 }.joined(separator: " — ")) }
            return nil
        }
        for t in export.tracks {
            if let hit = found(t) { result.likedTracks.append(Saved(hit, addedAt: t.addedAt ?? now)) }
        }
        for (a, hit) in albums {
            if let hit { result.savedReleases.append(Saved(hit, addedAt: a.addedAt ?? now)) } else {
                result.missing.append([a.title, a.artistName].compactMap { $0 }.joined(separator: " — "))
            }
        }
        for (a, hit) in artists {
            if let hit {
                result.followedArtists.append(Saved(FollowedArtist(id: hit.id, name: hit.name, avatarURL: hit.avatarURL), addedAt: a.addedAt ?? now))
            } else {
                result.missing.append(a.name)
            }
        }
        // Web playlist ids are UUIDs: kept, so a second import skips them.
        var playlistIds: [String: UUID] = [:]
        for p in export.playlists {
            let id = UUID(uuidString: p.id) ?? UUID()
            playlistIds[p.id] = id
            var playlist = Playlist(id: id, name: p.name, tracks: p.tracks.compactMap(found), createdAt: p.createdAt ?? now)
            playlist.updatedAt = p.updatedAt ?? playlist.createdAt
            playlist.notes = p.notes
            result.playlists.append(playlist)
        }
        for f in export.folders {
            result.folders.append(PlaylistFolder(id: UUID(uuidString: f.id) ?? UUID(), name: f.name,
                                                 playlistIds: f.playlistIds.compactMap { playlistIds[$0] },
                                                 createdAt: f.createdAt ?? now))
        }
        return result
    }

    /// A title without what other services add after it: a " - From …",
    /// " - Remastered …" or " - Radio Edit" suffix, brackets, "feat. X".
    static func simplifiedTitle(_ title: String) -> String {
        let suffix = #"(?i)\s+[-–]\s+(from\s.*|.*remaster.*|radio edit|single version|album version|mono|stereo|bonus track|sped up|slowed.*)$"#
        let t = title.replacingOccurrences(of: suffix, with: "", options: .regularExpression)
        return YouTubeMatching.cleaned(t).trimmingCharacters(in: .whitespaces)
    }

    /// Runs `body` over `items`, four at a time, keeping their order.
    private static func lookup<Item: Sendable, Output: Sendable>(_ items: [Item], _ body: @escaping @Sendable (Item) async -> Output) async -> [Output] {
        var out: [Output?] = Array(repeating: nil, count: items.count)
        for start in stride(from: 0, to: items.count, by: 4) {
            await withTaskGroup(of: (Int, Output).self) { group in
                for i in start..<min(start + 4, items.count) {
                    let item = items[i]
                    group.addTask { (i, await body(item)) }
                }
                for await (i, o) in group { out[i] = o }
            }
        }
        return out.compactMap { $0 }
    }

    private actor Counter {
        var value = 0
        func next() -> Int { value += 1; return value }
    }
}
