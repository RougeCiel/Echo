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

    /// Set: the artists of this many loved songs or saved albums are
    /// followed (a library that keeps no favourite artists, as Apple
    /// Music's on a device).
    public var followArtistsLovedAtLeast: Int?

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
        if let n = other.followArtistsLovedAtLeast { followArtistsLovedAtLeast = min(followArtistsLovedAtLeast ?? n, n) }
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
    /// The album it is on, shown when the catalog lacks the song.
    public var releaseTitle: String?
    /// The YouTube video it comes from (YouTube Music): played as it is
    /// when the catalog lacks the song.
    public var videoId: String?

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

    /// A track from a file or a page: its id is its ISRC, else its whole
    /// title, artist and length ("Song" and "Song (Acoustic Version)" stay two).
    public init(title: String, artists: [String], duration: TimeInterval? = nil, isrc: String? = nil, addedAt: Date? = nil) {
        let isrc = isrc.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0.trimmingCharacters(in: .whitespaces) }
        let length = duration.map { String(Int($0.rounded())) } ?? "?"
        let key = "\(TextNormalizer.normalize(artists.first ?? ""))|\(TextNormalizer.normalize(title))|\(length)"
        self.init(id: isrc ?? key,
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
    /// Its songs, when the export has them: an album the catalog lacks is
    /// then kept as a playlist.
    public var tracks: [WebTrack] = []
    /// The service's own id, when it has one: two albums of the same name
    /// stay two.
    public var id: String?

    enum Key: String, CodingKey { case title, artist, addedAt }

    public init(id: String? = nil, title: String, artistName: String?, addedAt: Date? = nil, tracks: [WebTrack] = []) {
        self.id = id
        self.title = title
        self.artistName = artistName
        self.addedAt = addedAt
        self.tracks = tracks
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
    /// Its id is the service's own, the same at each import (not one made
    /// from its name).
    public var keepsId = false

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

    public init(id: String = UUID().uuidString, name: String, playlistIds: [String], createdAt: Date? = nil) {
        self.id = id
        self.name = name
        self.playlistIds = playlistIds
        self.createdAt = createdAt
    }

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

/// Where an imported song plays from when the catalog lacks it: asked
/// for each song the catalog does not have, YouTube first (any song it
/// finds plays from there), then SoundCloud.
public struct ImportFallback: Sendable {
    public enum YouTubeAnswer: Sendable, Equatable {
        /// Found: plays from YouTube (`artwork`: its cover, when known).
        case found(artwork: URL?)
        /// YouTube surely has none.
        case none
        /// Not asked, or the search failed.
        case unknown
    }

    public var youtube: (@Sendable (Track) async -> YouTubeAnswer)?
    public var soundcloud: (@Sendable (Track) async -> SoundCloudTrack?)?

    public init(youtube: (@Sendable (Track) async -> YouTubeAnswer)? = nil,
                soundcloud: (@Sendable (Track) async -> SoundCloudTrack?)? = nil) {
        self.youtube = youtube
        self.soundcloud = soundcloud
    }
}

/// What an import found, ready for `UserLibrary.merge`.
public struct WebLibraryImport: Sendable {
    /// Where an imported song plays from.
    public enum Source: String, Sendable, CaseIterable {
        case catalog, youtube, soundcloud
        /// Found nowhere yet: kept, YouTube searches it again when played.
        case unverified
    }

    public var likedTracks: [Saved<Track>] = []
    public var savedReleases: [Saved<Release>] = []
    public var followedArtists: [Saved<FollowedArtist>] = []
    public var playlists: [Playlist] = []
    public var folders: [PlaylistFolder] = []
    /// Items not added, as « Titre — Artiste ». With a fallback, no song is
    /// ever left out: only albums and artists the catalog lacks.
    public var missing: [String] = []
    /// Distinct songs by where they play from.
    public var sources: [Source: Int] = [:]
    /// Songs found nowhere (kept all the same), as « Titre — Artiste ».
    public var unverified: [String] = []
    /// Albums the catalog lacks, kept as playlists.
    public var albumsAsPlaylists = 0
    /// The playlists an earlier import kept for albums the catalog has now.
    public var outdatedAlbumPlaylists: [UUID] = []
    /// What the songs earlier imports found nowhere are now, by the id they
    /// were kept under (`plainTrack`).
    public var foundSince: [String: Track] = [:]
    /// The catalog stopped answering: nothing should be added (its songs
    /// would be taken for songs it lacks).
    public var catalogFailed = false

    public var foundCount: Int {
        likedTracks.count + savedReleases.count + followedArtists.count + playlists.reduce(0) { $0 + $1.tracks.count }
    }

    /// The playlist of an Apple Music library's songs that are neither
    /// loved, nor in a playlist, nor on an album kept.
    public static let appleOtherSongsPlaylistId = "A11E0000-0000-4000-0000-000000000001"
    public static let appleOtherSongsNotes = "Les titres de la bibliothèque Apple Music qui ne sont ni aimés, ni dans une playlist, ni sur un album gardé."

    /// A playlist an earlier import added under another id (an older
    /// version, a file whose playlist changed since): the same name, and
    /// imported before or holding most of the same songs. It is updated in
    /// place rather than added twice; a playlist of the same name made in
    /// Echo, with other songs, is left alone.
    public mutating func adoptEarlierCopies(in library: UserLibrary) {
        let known = Set(library.playlists.map(\.id))
        var claimed = Set(playlists.map(\.id)).intersection(known)
        let albumIds = Set(library.folders.first { $0.id == Self.offCatalogFolderId }?.playlistIds ?? [])
        let newAlbumIds = Set(folders.first { $0.id == Self.offCatalogFolderId }?.playlistIds ?? [])
        var remap: [UUID: UUID] = [:]
        for i in playlists.indices where !known.contains(playlists[i].id) {
            let new = playlists[i]
            let name = TextNormalizer.normalize(new.name)
            let ids = Set(new.tracks.map(\.id))
            let earlier = library.playlists.filter { p in
                guard !claimed.contains(p.id), p.source?.catalogId == nil, p.source?.mix == nil,
                      albumIds.contains(p.id) == newAlbumIds.contains(new.id),
                      name.isEmpty ? p.name == new.name : TextNormalizer.normalize(p.name) == name else { return false }
                // Imported before: half the songs of the smaller one; else half of the larger.
                let shared = p.tracks.filter { ids.contains($0.id) }.count
                let base = p.importedAt != nil ? min(p.tracks.count, new.tracks.count) : max(p.tracks.count, new.tracks.count)
                return !p.tracks.isEmpty && shared > 0 && Double(shared) >= Double(base) * 0.5
            }.max { a, b in a.tracks.filter { ids.contains($0.id) }.count < b.tracks.filter { ids.contains($0.id) }.count }
            guard let earlier else { continue }
            claimed.insert(earlier.id)
            remap[new.id] = earlier.id
            playlists[i].id = earlier.id
        }
        guard !remap.isEmpty else { return }
        for f in folders.indices { folders[f].playlistIds = folders[f].playlistIds.map { remap[$0] ?? $0 } }
    }

    /// Only the playlists (and folders) of `result`.
    public static func only(playlistsOf result: WebLibraryImport) -> WebLibraryImport {
        var out = WebLibraryImport()
        out.playlists = result.playlists
        out.folders = result.folders
        out.outdatedAlbumPlaylists = result.outdatedAlbumPlaylists
        out.foundSince = result.foundSince
        return out
    }

    /// Earlier copies of a playlist its service rewrites (« Énergie », new
    /// songs each Monday): the same name and the service's own description,
    /// imported under another id, and not changed in Echo. This import's
    /// copy takes their place.
    public func supersededPlaylists(in library: UserLibrary) -> [UUID] {
        func key(_ p: Playlist) -> String? {
            guard let notes = p.notes, !notes.isEmpty, !notes.hasPrefix("Importée depuis"), !notes.hasPrefix("Album") else { return nil }
            return TextNormalizer.normalize(p.name) + "|" + notes
        }
        let ids = Set(playlists.map(\.id))
        let keys = Set(playlists.filter { !$0.tracks.isEmpty }.compactMap(key))
        let imported = library.importedPlaylists
        return library.playlists.filter { p in
            imported.contains(p.id) && !ids.contains(p.id) && (p.importedAt == nil || !p.isEditedSinceImport)
                && key(p).map(keys.contains) == true
        }.map(\.id)
    }

    /// How an import brings a playlist already there up to date.
    public struct Refresh: Sendable {
        public let id: UUID
        public let tracks: [Track]
        /// The listener changed it since: only the new songs are added.
        public let addingOnly: Bool
    }

    /// The playlists already in `library` this import changes: replaced
    /// when the listener left them as the last import wrote them, else only
    /// added to (`UserLibrary.refreshImported`). A song the library has from
    /// the catalog stays so, whatever this run found for it.
    public func playlistsToRefresh(in library: UserLibrary) -> [Refresh] {
        let existing = Dictionary(library.playlists.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return playlists.compactMap { p in
            guard let old = existing[p.id], !p.tracks.isEmpty else { return nil }
            // Not downgraded: the catalog's copy already there is kept (looked
            // up by title: a library holds thousands of songs).
            var catalog: [String: [Track]] = [:]
            if p.tracks.contains(where: { $0.id.contains(":") }) {
                for t in old.tracks where !t.id.contains(":") {
                    catalog[TextNormalizer.songKey(title: t.title, artist: nil), default: []].append(t)
                }
            }
            let tracks = p.tracks.map { t -> Track in
                guard t.id.contains(":"),
                      let kept = catalog[TextNormalizer.songKey(title: t.title, artist: nil)]?.first(where: { Track.isSameSong($0, t) })
                else { return t }
                return kept
            }
            guard tracks.map(\.id) != old.tracks.map(\.id)
                    || zip(tracks, old.tracks).contains(where: { ImportedSongs.isBetter($0, than: $1) }) else { return nil }
            // Songs gathered from several imports: only ever added to.
            let gathered = p.id == Self.otherSongsPlaylistId
            return Refresh(id: p.id, tracks: tracks, addingOnly: gathered || old.importedAt == nil || old.isEditedSinceImport)
        }
    }

    /// Where songs of albums found in another edition go, when no Apple
    /// Music « Autres titres » takes them.
    static let otherSongsPlaylistId = UUID(stable: "import:other-songs")

    /// The pause before asking the catalog again (shorter in tests).
    static var catalogPause: TimeInterval = 1.5

    /// The folder holding the albums the catalog lacks.
    public static let offCatalogFolderId = UUID(stable: "import:albums-hors-catalogue")

    /// The playlist an album the catalog lacks is kept as.
    static func offCatalogPlaylistId(_ a: WebAlbum) -> UUID {
        let key = a.id.map { "id:\($0)" } ?? "\(TextNormalizer.normalize(a.artistName ?? ""))|\(TextNormalizer.normalize(a.title))"
        return UUID(stable: "import:album:" + key)
    }

    private struct Resolved: Sendable {
        let track: Track
        let source: Source
    }

    /// Looks every item up in `catalog`, a few at a time; with a `fallback`,
    /// the songs it lacks are kept, from YouTube or SoundCloud, or as songs
    /// YouTube searches when played. `progress` gets (done, total).
    public static func run(_ export: WebLibraryExport, catalog: any MusicCatalog, fallback: ImportFallback? = nil,
                           now: Date = Date(),
                           progress: @escaping @Sendable (Int, Int) async -> Void = { _, _ in }) async -> WebLibraryImport {
        // Each distinct track once, wherever it appears.
        var uniqueTracks: [String: WebTrack] = [:]
        for t in export.tracks + export.playlists.flatMap(\.tracks) where uniqueTracks[t.id] == nil { uniqueTracks[t.id] = t }
        let total = uniqueTracks.count + export.albums.count + export.artists.count
        let counter = Counter()
        let totalBox = TotalBox(total)
        let health = Health(pause: catalogPause)

        @Sendable func resolve(_ t: WebTrack) async -> Resolved? {
            switch await catalogTrack(t, catalog: catalog, health: health) {
            case .found(let hit): return Resolved(track: hit, source: .catalog)
            case .failed where await health.tripped:
                return nil
            case .absent, .failed:
                // A question that failed now and then: kept from elsewhere, a
                // later import puts the catalog's copy in its place.
                guard let fallback else { return nil }
                return await fallbackTrack(t, fallback)
            }
        }

        let tracks = await lookup(Array(uniqueTracks.values)) { t -> (String, Resolved?) in
            let found = await resolve(t)
            await progress(await counter.next(), await totalBox.value)
            return (t.id, found)
        }
        var byWebId = Dictionary(tracks.map { ($0.0, $0.1) }, uniquingKeysWith: { a, _ in a })
        var albums = await lookup(export.albums) { a -> (WebAlbum, Release?) in
            var found = await health.ask { try await catalog.matchRelease(title: a.title, artist: a.artistName ?? "") }
            // "Tham & TELETECH": the catalog credits the first one.
            let credits = credits(a.artistName ?? "")
            for artist in credits.prefix(2) where found == nil && credits.count > 1 {
                found = await health.ask { try await catalog.matchRelease(title: a.title, artist: artist) }
            }
            await progress(await counter.next(), await totalBox.value)
            return (a, found)
        }
        let artists = await lookup(export.artists) { a -> (WebArtist, ArtistSummary?) in
            var found = await health.ask { try await catalog.matchArtist(name: a.name) }
            if found == nil, let loose = await health.ask({ try await catalog.matchArtistLoosely(name: a.name) }) { found = loose }
            await progress(await counter.next(), await totalBox.value)
            return (a, found)
        }

        // The songs of the albums not found by name: they tell the album
        // (most of them on one release of the same title), else it is kept
        // as a playlist.
        // The songs of the albums not found by name: they tell the album
        // (most of them on one release of the same title), else it is kept
        // as a playlist.
        if fallback != nil {
            let unnamed = albums.indices.filter { albums[$0].1 == nil && !albums[$0].0.tracks.isEmpty }
            var pending: [String: WebTrack] = [:]
            for t in unnamed.flatMap({ albums[$0].0.tracks }) where byWebId[t.id] == nil && pending[t.id] == nil { pending[t.id] = t }
            await totalBox.add(pending.count)
            let more = await lookup(Array(pending.values)) { t -> (String, Resolved?) in
                let found = await resolve(t)
                await progress(await counter.next(), await totalBox.value)
                return (t.id, found)
            }
            for (id, hit) in more { byWebId[id] = hit }
            let snapshot = byWebId
            let candidates = unnamed.map { albums[$0].0 }
            let byTracks = await lookup(Array(zip(unnamed, candidates))) { i, a -> (Int, Release?) in
                let ids = a.tracks.compactMap { snapshot[$0.id] ?? nil }.filter { $0.source == .catalog }.compactMap(\.track.releaseId)
                let counts = Dictionary(ids.map { ($0, 1) }, uniquingKeysWith: +)
                // Most of its songs, on a release of the same title.
                guard let (releaseId, n) = counts.max(by: { $0.value < $1.value }),
                      n >= max(2, (a.tracks.count + 1) / 2) || (n == 1 && a.tracks.count == 1),
                      let release = await health.ask({ try await catalog.release(id: releaseId) }),
                      sameAlbumTitle(release.title, a.title) else { return (i, nil) }
                return (i, release)
            }
            for (i, release) in byTracks where release != nil { albums[i].1 = release }
        }

        // An album found in another edition than the listener's ("÷ (Deluxe)"
        // saved as "÷"): its songs the release lacks are kept all the same.
        var strays: [WebTrack] = []
        if fallback != nil {
            let found = albums.filter { $0.1 != nil && !$0.0.tracks.isEmpty }
            let known = byWebId
            let lacking = await lookup(found) { a, hit -> [WebTrack] in
                guard let hit else { return [] }
                let release = hit.tracks.isEmpty ? await health.ask({ try await catalog.release(id: hit.id) }) : hit
                guard let release, !release.tracks.isEmpty else {
                    // Its songs unknown: those not known to be on it are kept apart.
                    return a.tracks.filter { t in (known[t.id] ?? nil)?.track.releaseId != hit.id }
                }
                let titles = Set(release.tracks.map { DeezerCatalog.looseTitle($0.title) })
                let ids = Set(release.tracks.map(\.id))
                return a.tracks.filter { t in
                    if let hit = known[t.id] ?? nil, let id = hit.track.releaseId, hit.source == .catalog {
                        return id != release.id && !ids.contains(hit.track.id)
                    }
                    return !titles.contains(DeezerCatalog.looseTitle(t.title))
                }
            }
            var seen = Set<String>()
            strays = lacking.flatMap { $0 }.filter { seen.insert($0.id).inserted }
            let pending = strays.filter { byWebId[$0.id] == nil }
            await totalBox.add(pending.count)
            let more = await lookup(pending) { t -> (String, Resolved?) in
                let found = await resolve(t)
                await progress(await counter.next(), await totalBox.value)
                return (t.id, found)
            }
            for (id, hit) in more { byWebId[id] = hit }
        }

        var result = WebLibraryImport()
        if await health.tripped {
            result.catalogFailed = true
            return result
        }
        for t in uniqueTracks.values {
            guard let hit = byWebId[t.id] ?? nil else { continue }
            let kept = plainTrack(t).id
            if hit.track.id != kept { result.foundSince[kept] = hit.track }
        }
        var counted = Set<String>()
        var missingTracks = Set<String>()
        func found(_ t: WebTrack) -> Track? {
            if let hit = byWebId[t.id] ?? nil {
                if counted.insert(t.id).inserted {
                    result.sources[hit.source, default: 0] += 1
                    if hit.source == .unverified { result.unverified.append(label(t)) }
                }
                return hit.track
            }
            if missingTracks.insert(t.id).inserted { result.missing.append(label(t)) }
            return nil
        }
        for t in export.tracks {
            if let hit = found(t) { result.likedTracks.append(Saved(hit, addedAt: t.addedAt ?? now)) }
        }
        /// When their source says each song was added, by the id it is kept under.
        func dates(_ songs: [WebTrack]) -> [String: Date]? {
            var out: [String: Date] = [:]
            for t in songs {
                guard let added = t.addedAt, let id = (byWebId[t.id] ?? nil)?.track.id else { continue }
                out[id] = max(out[id] ?? .distantPast, added)
            }
            return out.isEmpty ? nil : out
        }
        var offCatalogIds: [UUID] = []
        for (a, hit) in albums {
            if let hit {
                result.savedReleases.append(Saved(hit, addedAt: a.addedAt ?? now))
                if !a.tracks.isEmpty { result.outdatedAlbumPlaylists.append(offCatalogPlaylistId(a)) }
            } else if fallback != nil, !a.tracks.isEmpty {
                let artist = a.artistName ?? ""
                let id = offCatalogPlaylistId(a)
                guard !offCatalogIds.contains(id) else { continue }
                var playlist = Playlist(id: id, name: a.title, notes: artist.isEmpty ? "Album" : "Album de \(artist)",
                                        tracks: a.tracks.compactMap(found), createdAt: a.addedAt ?? now)
                playlist.updatedAt = now
                playlist.importedAt = now
                playlist.importedTrackIds = playlist.tracks.map(\.id)
                playlist.addedDates = dates(a.tracks)
                result.playlists.append(playlist)
                offCatalogIds.append(id)
                result.albumsAsPlaylists += 1
            } else {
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
        if let least = export.followArtistsLovedAtLeast {
            result.followedArtists += await lovedArtists(atLeast: least, liked: result.likedTracks,
                                                         releases: result.savedReleases, catalog: catalog)
        }
        /// The strays, once each, but for those liked or in a playlist of this import.
        func strayTracks(excluding: [Track]) -> [Track] {
            var skip = Set(excluding.map(\.id)).union(result.likedTracks.map(\.item.id))
            skip.formUnion(export.playlists.flatMap(\.tracks).compactMap { (byWebId[$0.id] ?? nil)?.track.id })
            return strays.compactMap(found).filter { skip.insert($0.id).inserted }
        }
        // Web playlist ids are UUIDs: kept, so a second import skips them.
        var playlistIds: [String: UUID] = [:]
        for p in export.playlists {
            let id = UUID(uuidString: p.id) ?? UUID()
            playlistIds[p.id] = id
            var tracks = p.tracks.compactMap(found)
            var gathered: [WebTrack] = []
            if id == UUID(uuidString: appleOtherSongsPlaylistId) {
                // The songs an album found in another edition lacks.
                tracks += strayTracks(excluding: tracks)
                gathered = strays
                strays = []
            }
            var playlist = Playlist(id: id, name: p.name, tracks: tracks, createdAt: p.createdAt ?? now)
            playlist.updatedAt = p.updatedAt ?? playlist.createdAt
            playlist.notes = p.notes
            playlist.importedAt = now
            playlist.importedTrackIds = tracks.map(\.id)
            playlist.addedDates = dates(p.tracks + gathered)
            result.playlists.append(playlist)
        }
        let leftOver = strayTracks(excluding: [])
        if !leftOver.isEmpty {
            var playlist = Playlist(id: otherSongsPlaylistId, name: "Autres titres importés",
                                    notes: "Les titres d'albums que le catalogue a dans une autre édition.", tracks: leftOver, createdAt: now)
            playlist.importedAt = now
            playlist.importedTrackIds = leftOver.map(\.id)
            playlist.addedDates = dates(strays)
            result.playlists.append(playlist)
        }
        for f in export.folders {
            result.folders.append(PlaylistFolder(id: UUID(uuidString: f.id) ?? UUID(), name: f.name,
                                                 playlistIds: f.playlistIds.compactMap { playlistIds[$0] },
                                                 createdAt: f.createdAt ?? now))
        }
        if !offCatalogIds.isEmpty {
            result.folders.append(PlaylistFolder(id: offCatalogFolderId, name: "Albums hors catalogue",
                                                 playlistIds: offCatalogIds, createdAt: now))
        }
        return result
    }

    /// The catalog artists of `least` loved songs or saved albums at least,
    /// most loved first, with their picture.
    private static func lovedArtists(atLeast least: Int, liked: [Saved<Track>], releases: [Saved<Release>],
                                     catalog: any MusicCatalog) async -> [Saved<FollowedArtist>] {
        var score: [String: (artist: ArtistRef, count: Int, added: Date)] = [:]
        func count(_ artists: [ArtistRef], _ date: Date) {
            for a in artists where !a.id.isEmpty && !a.id.contains(":") {
                var entry = score[a.id] ?? (a, 0, date)
                entry.count += 1
                entry.added = max(entry.added, date)
                score[a.id] = entry
            }
        }
        for t in liked { count(t.item.artists, t.addedAt) }
        for r in releases { count(Array(r.item.artists.prefix(1)), r.addedAt) }
        let chosen = score.values.filter { $0.count >= least }.sorted { $0.count > $1.count }
        return await lookup(chosen) { entry in
            let found = try? await catalog.matchArtist(name: entry.artist.name)
            let summary = found?.id == entry.artist.id ? found : nil
            return Saved(FollowedArtist(id: entry.artist.id, name: entry.artist.name, avatarURL: summary?.avatarURL),
                         addedAt: entry.added)
        }
    }

    /// One album under two spellings ("÷ (Deluxe)" / "÷", "Say My Name - EP" / "Say My Name EP").
    static func sameAlbumTitle(_ a: String, _ b: String) -> Bool {
        func key(_ s: String) -> String {
            let stripped = TextNormalizer.strippingEditionNoise(s)
            let n = TextNormalizer.normalize(stripped).replacingOccurrences(of: " ", with: "")
            return n.isEmpty ? stripped.lowercased().trimmingCharacters(in: .whitespaces) : n
        }
        // Edition words aside, the same title ("Greatest Hits II" is not "Greatest Hits").
        let x = key(a), y = key(b)
        return !x.isEmpty && x == y
    }

    private static func label(_ t: WebTrack) -> String {
        [t.title, t.artistName].compactMap { $0 }.joined(separator: " — ")
    }

    private enum CatalogAnswer: Sendable {
        case found(Track)
        case absent
        /// The catalog did not answer: not taken for "absent".
        case failed
    }

    /// The song in the catalog: by ISRC or title and its credit line, then
    /// by each other credit or without its title's suffix (of the same
    /// length then: another artist's song of that name is not it), then
    /// loosely (any credit, same length).
    private static func catalogTrack(_ song: WebTrack, catalog: any MusicCatalog, health: Health) async -> CatalogAnswer {
        var failed = false
        // A mix's excerpt: the whole song, whatever its length.
        var t = song
        let isExcerpt: Bool
        if let plain = mixExcerpt(song.title) {
            t.title = plain
            t.duration = nil
            isExcerpt = true
        } else {
            isExcerpt = false
        }
        func ask(_ body: @escaping @Sendable () async throws -> Track?) async -> Track? {
            let answer = await health.answer(body)
            if case .failed = answer { failed = true }
            // An excerpt's length says nothing: its remix must be named.
            if case .value(let v) = answer { return v.flatMap { isExcerpt && !namesRemix(of: song.title, $0.title) ? nil : $0 } }
            return nil
        }
        if await health.tripped { return .failed }
        // Nobody credited (a video not named): nothing to look up by.
        guard t.artistName.map({ !$0.isEmpty }) ?? false || !(t.isrc ?? "").isEmpty else { return .absent }
        func sameLength(_ hit: Track?) -> Track? {
            guard let hit, let d = t.duration, d > 0, hit.duration > 0 else { return hit }
            return abs(hit.duration - d) <= 5 ? hit : nil
        }
        if let hit = await ask({ try await catalog.matchTrack(title: t.title, artist: t.artistName ?? "", isrc: t.isrc, duration: t.duration) }) {
            return .found(hit)
        }
        // The other credits, then the whole line ("Tyler, The Creator" split in two).
        var others = Array(t.otherArtists.prefix(2))
        if !t.otherArtists.isEmpty, let main = t.artistName { others.append(([main] + t.otherArtists).joined(separator: ", ")) }
        for artist in others {
            if let hit = sameLength(await ask({ try await catalog.matchTrack(title: t.title, artist: artist, isrc: nil, duration: t.duration) })) {
                return .found(hit)
            }
        }
        // "Song - From “Film”", "Song - 2011 Remaster", "Song (Live)"… without its suffix.
        let simple = simplifiedTitle(t.title)
        if simple != t.title, !simple.isEmpty,
           let hit = sameLength(await ask({ try await catalog.matchTrack(title: simple, artist: t.artistName ?? "", isrc: nil, duration: t.duration) })) {
            return .found(hit)
        }
        if let hit = await ask({ try await catalog.matchTrackLoosely(title: t.title, artists: allCredits(t), duration: t.duration) }) {
            return .found(hit)
        }
        return failed ? .failed : .absent
    }

    /// Every artist of an imported song, one name each.
    static func allCredits(_ t: WebTrack) -> [String] {
        var seen = Set<String>()
        return ([t.artistName].compactMap { $0 } + t.otherArtists)
            .flatMap { credits($0) }
            .filter { !$0.isEmpty && seen.insert(TextNormalizer.normalize($0)).inserted }
    }

    /// A song the catalog lacks, as kept: its title, its artists (one name
    /// each, so YouTube finds them credited), its length. Its id stays the
    /// same at each import, and two recordings ("Song", "Song (Acoustic
    /// Version)", one length or another) keep two.
    public static func plainTrack(_ t: WebTrack) -> Track {
        let names = allCredits(t)
        let key: String
        if let isrc = t.isrc, !isrc.isEmpty {
            key = "isrc:" + isrc
        } else {
            let length = t.duration.map { String(Int($0.rounded())) } ?? "?"
            key = "\(TextNormalizer.normalize(t.artistName ?? names.first ?? ""))|\(TextNormalizer.normalize(t.title))|\(length)"
        }
        return Track(id: "import:" + key, title: t.title, artists: names.map { ArtistRef(id: "", name: $0) },
                     duration: t.duration ?? 0, isrc: t.isrc, releaseTitle: t.releaseTitle)
    }

    private static func fallbackTrack(_ song: WebTrack, _ fallback: ImportFallback) async -> Resolved {
        var plain = plainTrack(song)
        var t = song
        if let title = mixExcerpt(song.title) {
            // A mix's excerpt: the whole song is searched for, and played (any length).
            t.title = title
            plain = Track(id: plain.id, title: title, artists: plain.artists, duration: 0, isrc: plain.isrc, releaseTitle: plain.releaseTitle)
        }
        // From YouTube: its own video, nothing to search.
        if let video = t.videoId, !video.isEmpty {
            let track = Track(id: "youtube:" + video, title: plain.title, artists: plain.artists,
                              artworkURL: URL(string: "https://i.ytimg.com/vi/\(video)/hqdefault.jpg"),
                              duration: plain.duration, isrc: plain.isrc, releaseTitle: plain.releaseTitle)
            return Resolved(track: track, source: .youtube)
        }
        guard !plain.artists.isEmpty else { return Resolved(track: plain, source: .unverified) }
        if let youtube = fallback.youtube, case .found(let artwork) = await youtube(plain) {
            let track = Track(id: plain.id, title: plain.title, artists: plain.artists, artworkURL: artwork,
                              duration: plain.duration, isrc: plain.isrc, releaseTitle: plain.releaseTitle)
            return Resolved(track: track, source: .youtube)
        }
        if let soundcloud = fallback.soundcloud, let hit = await soundcloud(plain) {
            let track = Track(id: SoundCloudTrack.idPrefix + hit.id, title: plain.title, artists: plain.artists,
                              artworkURL: hit.artworkURL, duration: plain.duration > 0 ? plain.duration : hit.duration,
                              isrc: plain.isrc, releaseTitle: plain.releaseTitle)
            return Resolved(track: track, source: .soundcloud)
        }
        return Resolved(track: plain, source: .unverified)
    }

    /// The catalog's state during an import: a question that throws is
    /// asked again after a pause (its quota, the network); after many
    /// failures in a row it is not asked any more, and the import stops.
    actor Health {
        enum Answer<T: Sendable>: Sendable {
            case value(T?)
            case failed
        }

        private var failuresInARow = 0
        private(set) var tripped = false
        let limit: Int
        let pause: TimeInterval

        init(limit: Int = 12, pause: TimeInterval = 1.5) {
            self.limit = limit
            self.pause = pause
        }

        func answer<T: Sendable>(_ body: @Sendable () async throws -> T?) async -> Answer<T> {
            for attempt in 0..<3 {
                if tripped || Task.isCancelled { return .failed }
                do {
                    let value = try await body()
                    failuresInARow = 0
                    return .value(value)
                } catch is CancellationError {
                    return .failed
                } catch {
                    if attempt < 2 { try? await Task.sleep(nanoseconds: UInt64(pause * 1e9 * Double(attempt + 1))) }
                }
            }
            failuresInARow += 1
            if failuresInARow >= limit { tripped = true }
            return .failed
        }

        func ask<T: Sendable>(_ body: @Sendable () async throws -> T?) async -> T? {
            if case .value(let v) = await answer(body) { return v }
            return nil
        }
    }

    private actor TotalBox {
        var value: Int
        init(_ value: Int) { self.value = value }
        func add(_ n: Int) { value += n }
    }

    /// The artists of a credit line: "M-22 & Kiara Nelson", "A, B feat. C",
    /// "A x B". One name when the line is a single artist.
    public static func credits(_ line: String) -> [String] {
        // "W&W", "AC/DC": one name; "A & B", "A x B": two.
        let separators = #"\s*(?:,|\s+&\s+|\s+x\s+|\s+(?:feat\.?|ft\.|featuring|vs\.?|with)\s+)\s*"#
        let parts = line.replacingOccurrences(of: separators, with: "\u{1F}", options: [.regularExpression, .caseInsensitive])
            .split(separator: "\u{1F}").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return parts.isEmpty ? [line] : parts
    }

    /// A title without what other services add after it: a " - From …",
    /// " - Remastered …" or " - Radio Edit" suffix, brackets, "feat. X".
    /// A DJ mix's excerpt ("RELOADED (Mixed)", "Song (from Tomorrowland …)
    /// [Mixed]"): the song's own title, nil for any other title. Its length
    /// is the excerpt's, not the song's.
    public static func mixExcerpt(_ title: String) -> String? {
        guard title.range(of: #"(?i)[\(\[]mixed[\)\]]"#, options: .regularExpression) != nil else { return nil }
        let plain = title
            .replacingOccurrences(of: #"(?i)\s*[\(\[]mixed[\)\]]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\s*\(from [^)]*\)?"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return plain.isEmpty ? nil : plain
    }

    /// `title` names the remix `wanted` is, if it is one ("365 (Forbid
    /// Remix) [Mixed]" is not "365").
    static func namesRemix(of wanted: String, _ title: String) -> Bool {
        let brackets = #"(?i)[\(\[][^\(\)\[\]]*\b(?:remix|mashup|bootleg|rework|flip|vip|edit)\b[^\(\)\[\]]*[\)\]]"#
        let found = Set(TextNormalizer.normalize(title).split(separator: " "))
        var rest = Substring(wanted)
        while let r = rest.range(of: brackets, options: .regularExpression) {
            let words = TextNormalizer.normalize(String(rest[r])).split(separator: " ")
            guard words.allSatisfy(found.contains) else { return false }
            rest = rest[r.upperBound...]
        }
        return true
    }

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
