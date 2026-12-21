import Foundation

/// Search in the library: every word of the query must start a word of the
/// title, the artists or the album (accents, case and punctuation ignored),
/// so "daft hom" finds Daft Punk's "Homework".
public enum LibrarySearch {
    public struct Results: Equatable, Sendable {
        public var tracks: [Track] = []
        public var releases: [Release] = []
        public var artists: [FollowedArtist] = []
        public var playlists: [Playlist] = []

        public var isEmpty: Bool { tracks.isEmpty && releases.isEmpty && artists.isEmpty && playlists.isEmpty }
    }

    /// Matches in `library`: liked tracks first, then playlists' tracks, then
    /// the history (each track once); albums, artists and playlists by name.
    /// An artist the library only knows from tracks shows too.
    public static func search(_ query: String, in library: UserLibrary, limit: Int = 200) -> Results {
        let words = TextNormalizer.normalize(query).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return Results() }
        var results = Results()

        var seenTracks = Set<String>()
        let tracks = library.likedTracks.map(\.item)
            + library.playlists.flatMap(\.tracks)
            + library.history.map(\.track)
        for track in tracks where results.tracks.count < limit && !seenTracks.contains(track.id) {
            let haystack = [track.title, track.artistLine, track.releaseTitle ?? ""]
            if matches(words, haystack) {
                seenTracks.insert(track.id)
                results.tracks.append(track)
            }
        }

        results.releases = library.savedReleases.map(\.item)
            .filter { matches(words, [$0.title, $0.artistLine]) }

        var seenArtists = Set<String>()
        for saved in library.followedArtists where matches(words, [saved.item.name]) {
            if seenArtists.insert(saved.item.id).inserted { results.artists.append(saved.item) }
        }
        // Artists only met in tracks: up to `limit` too, not a pass over every
        // artist of every track once enough are found.
        for track in tracks where results.artists.count < limit {
            for artist in track.artists where !artist.id.isEmpty && !artist.id.contains(":") && !seenArtists.contains(artist.id) {
                if matches(words, [artist.name]) {
                    seenArtists.insert(artist.id)
                    results.artists.append(FollowedArtist(id: artist.id, name: artist.name, avatarURL: nil))
                }
            }
        }

        results.playlists = library.playlists.filter { matches(words, [$0.name]) }
        return results
    }

    /// The items whose fields match `query` (all of them for a blank query).
    public static func filter<T>(_ items: [T], query: String, fields: (T) -> [String]) -> [T] {
        let words = TextNormalizer.normalize(query).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return items }
        return items.filter { matches(words, fields($0)) }
    }

    /// Every word of the query starts a word of one of the fields.
    static func matches(_ words: [String], _ fields: [String]) -> Bool {
        let fieldWords = fields.flatMap { TextNormalizer.normalize($0).split(separator: " ") }
        return words.allSatisfy { word in fieldWords.contains { $0.hasPrefix(word) } }
    }

    // MARK: Sorting

    public enum Order: String, CaseIterable, Sendable {
        /// As added, latest first.
        case recent
        case title
        case artist
    }

    /// `items` by `order`; `recent` keeps their order.
    public static func sorted<T>(_ items: [T], by order: Order, title: (T) -> String, artist: (T) -> String) -> [T] {
        switch order {
        case .recent:
            return items
        case .title:
            return items.sorted { compare(title($0), title($1), then: artist($0), artist($1)) }
        case .artist:
            return items.sorted { compare(artist($0), artist($1), then: title($0), title($1)) }
        }
    }

    private static func compare(_ a: String, _ b: String, then c: String, _ d: String) -> Bool {
        switch a.localizedStandardCompare(b) {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame: return c.localizedStandardCompare(d) == .orderedAscending
        }
    }
}

/// The latest searches, newest first, each once (case and accents aside).
public struct SearchHistory: Codable, Equatable, Sendable {
    public static let limit = 12
    public private(set) var queries: [String] = []

    public init(queries: [String] = []) { self.queries = queries }

    public mutating func record(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = TextNormalizer.normalize(trimmed)
        guard !key.isEmpty else { return }
        queries.removeAll { TextNormalizer.normalize($0) == key }
        queries.insert(trimmed, at: 0)
        if queries.count > Self.limit { queries.removeLast(queries.count - Self.limit) }
    }

    public mutating func remove(_ query: String) {
        queries.removeAll { $0 == query }
    }

    public mutating func clear() { queries.removeAll() }
}
