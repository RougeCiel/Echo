import Foundation

/// A liked track, a saved release or a followed artist, with when it was added.
public struct Saved<Item: Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
    public var item: Item
    public var addedAt: Date

    public init(_ item: Item, addedAt: Date = Date()) {
        self.item = item
        self.addedAt = addedAt
    }
}

/// A followed artist: enough to show a card and open the page.
public struct FollowedArtist: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var avatarURL: URL?

    public init(id: String, name: String, avatarURL: URL? = nil) {
        self.id = id
        self.name = name
        self.avatarURL = avatarURL
    }
}

/// A track that was played, and when.
public struct HistoryEntry: Codable, Hashable, Sendable {
    public var track: Track
    public var playedAt: Date

    public init(track: Track, playedAt: Date = Date()) {
        self.track = track
        self.playedAt = playedAt
    }
}

/// A playlist made in the app. A track may appear more than once.
public struct Playlist: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var tracks: [Track]
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), name: String, tracks: [Track] = [], createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.tracks = tracks
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }

    /// The covers to show for it: the first distinct ones, up to four.
    public var artworkURLs: [URL] {
        var seen = Set<URL>()
        return tracks.compactMap(\.artworkURL).filter { seen.insert($0).inserted }.prefix(4).map { $0 }
    }

    public var duration: TimeInterval { tracks.reduce(0) { $0 + $1.duration } }
}

/// The listener's own library: liked tracks, saved releases, followed artists,
/// listening history and playlists. Newest first everywhere, saved as JSON.
public struct UserLibrary: Codable, Equatable, Sendable {
    public static let historyLimit = 500
    /// Playing the same track again within this time does not add a new entry.
    public static let historyMergeWindow: TimeInterval = 30 * 60

    public private(set) var likedTracks: [Saved<Track>] = []
    public private(set) var savedReleases: [Saved<Release>] = []
    public private(set) var followedArtists: [Saved<FollowedArtist>] = []
    public private(set) var history: [HistoryEntry] = []
    public private(set) var playlists: [Playlist] = []

    public init() {}

    // MARK: Likes

    public func isLiked(_ trackId: String) -> Bool { likedTracks.contains { $0.item.id == trackId } }

    /// Likes or unlikes; returns whether the track is now liked.
    @discardableResult
    public mutating func toggleLike(_ track: Track, at date: Date = Date()) -> Bool {
        if let i = likedTracks.firstIndex(where: { $0.item.id == track.id }) {
            likedTracks.remove(at: i)
            return false
        }
        likedTracks.insert(Saved(track, addedAt: date), at: 0)
        return true
    }

    // MARK: Releases

    public func isSaved(release id: String) -> Bool { savedReleases.contains { $0.item.id == id } }

    /// Saves without the track list (the page fetches it again).
    @discardableResult
    public mutating func toggleSave(_ release: Release, at date: Date = Date()) -> Bool {
        if let i = savedReleases.firstIndex(where: { $0.item.id == release.id }) {
            savedReleases.remove(at: i)
            return false
        }
        var stored = release
        stored.tracks = []
        savedReleases.insert(Saved(stored, addedAt: date), at: 0)
        return true
    }

    // MARK: Artists

    public func isFollowing(_ artistId: String) -> Bool { followedArtists.contains { $0.item.id == artistId } }

    @discardableResult
    public mutating func toggleFollow(_ artist: FollowedArtist, at date: Date = Date()) -> Bool {
        if let i = followedArtists.firstIndex(where: { $0.item.id == artist.id }) {
            followedArtists.remove(at: i)
            return false
        }
        followedArtists.insert(Saved(artist, addedAt: date), at: 0)
        return true
    }

    // MARK: History

    /// Adds a play at the top. The same track played again shortly after its
    /// last entry moves that entry up instead of adding one.
    public mutating func recordPlay(_ track: Track, at date: Date = Date()) {
        if let i = history.firstIndex(where: { $0.track.id == track.id }),
           date.timeIntervalSince(history[i].playedAt) < Self.historyMergeWindow {
            history.remove(at: i)
        }
        history.insert(HistoryEntry(track: track, playedAt: date), at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
    }

    public mutating func clearHistory() { history.removeAll() }

    /// The latest plays, each track once.
    public func recentTracks(limit: Int) -> [Track] {
        var seen = Set<String>()
        var result: [Track] = []
        for entry in history where seen.insert(entry.track.id).inserted {
            result.append(entry.track)
            if result.count == limit { break }
        }
        return result
    }

    // MARK: Playlists

    public func playlist(id: UUID) -> Playlist? { playlists.first { $0.id == id } }

    @discardableResult
    public mutating func createPlaylist(named name: String, tracks: [Track] = [], at date: Date = Date()) -> Playlist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let playlist = Playlist(name: trimmed.isEmpty ? defaultPlaylistName : trimmed, tracks: tracks, createdAt: date)
        playlists.insert(playlist, at: 0)
        return playlist
    }

    /// « Playlist 1 », « Playlist 2 »… the first number not taken.
    public var defaultPlaylistName: String {
        let names = Set(playlists.map(\.name))
        var n = playlists.count + 1
        for i in 1...(playlists.count + 1) where !names.contains("Playlist \(i)") { n = i; break }
        return "Playlist \(n)"
    }

    public mutating func renamePlaylist(_ id: UUID, to name: String, at date: Date = Date()) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        edit(id, at: date) { $0.name = trimmed }
    }

    public mutating func deletePlaylist(_ id: UUID) { playlists.removeAll { $0.id == id } }

    /// Appends, and moves the playlist to the top.
    public mutating func add(_ tracks: [Track], to id: UUID, at date: Date = Date()) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        var playlist = playlists.remove(at: i)
        playlist.tracks += tracks
        playlist.updatedAt = date
        playlists.insert(playlist, at: 0)
    }

    public mutating func removeTracks(at offsets: IndexSet, from id: UUID, at date: Date = Date()) {
        edit(id, at: date) { p in
            for i in offsets.sorted(by: >) where p.tracks.indices.contains(i) { p.tracks.remove(at: i) }
        }
    }

    public mutating func moveTracks(from source: IndexSet, to destination: Int, in id: UUID, at date: Date = Date()) {
        edit(id, at: date) { p in
            let moving = source.sorted().filter { p.tracks.indices.contains($0) }
            let items = moving.map { p.tracks[$0] }
            let target = destination - moving.filter { $0 < destination }.count
            for i in moving.reversed() { p.tracks.remove(at: i) }
            p.tracks.insert(contentsOf: items, at: min(max(target, 0), p.tracks.count))
        }
    }

    private mutating func edit(_ id: UUID, at date: Date, _ change: (inout Playlist) -> Void) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        change(&playlists[i])
        playlists[i].updatedAt = date
    }

    // MARK: Storage

    public static func load(from url: URL) -> UserLibrary {
        guard let data = try? Data(contentsOf: url) else { return UserLibrary() }
        return (try? decoder.decode(UserLibrary.self, from: data)) ?? UserLibrary()
    }

    public func save(to url: URL) throws {
        try Self.encoder.encode(self).write(to: url, options: .atomic)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        likedTracks = try c.decodeIfPresent([Saved<Track>].self, forKey: .likedTracks) ?? []
        savedReleases = try c.decodeIfPresent([Saved<Release>].self, forKey: .savedReleases) ?? []
        followedArtists = try c.decodeIfPresent([Saved<FollowedArtist>].self, forKey: .followedArtists) ?? []
        history = try c.decodeIfPresent([HistoryEntry].self, forKey: .history) ?? []
        playlists = try c.decodeIfPresent([Playlist].self, forKey: .playlists) ?? []
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }
}
