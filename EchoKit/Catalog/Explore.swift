import Foundation

/// A genre of the catalog, to explore.
public struct Genre: Hashable, Sendable, Identifiable, Codable {
    public let id: String
    public let name: String
    public let pictureURL: URL?
    public init(id: String, name: String, pictureURL: URL?) {
        self.id = id
        self.name = name
        self.pictureURL = pictureURL
    }
}

/// A playlist of the catalog (its editors' or its users').
public struct CatalogPlaylist: Hashable, Sendable, Identifiable, Codable {
    public let id: String
    public let title: String
    public let curator: String?
    public let trackCount: Int?
    public let pictureURL: URL?
    public init(id: String, title: String, curator: String?, trackCount: Int?, pictureURL: URL?) {
        self.id = id
        self.title = title
        self.curator = curator
        self.trackCount = trackCount
        self.pictureURL = pictureURL
    }
}

/// A genre's charts.
public struct GenreFeed: Sendable {
    public var tracks: [Track]
    public var releases: [Release]
    public var artists: [ArtistSummary]
    public var playlists: [CatalogPlaylist]
    public static let empty = GenreFeed(tracks: [], releases: [], artists: [], playlists: [])
    public init(tracks: [Track], releases: [Release], artists: [ArtistSummary], playlists: [CatalogPlaylist]) {
        self.tracks = tracks
        self.releases = releases
        self.artists = artists
        self.playlists = playlists
    }
}

/// Recommendations from the library: artists the listener plays, likes and
/// follows lead to similar artists they do not know yet. Pure logic.
public enum Recommender {
    /// The artists the library is most about: follows weigh 4, a liked track 3,
    /// a play 1 (recent plays only).
    public static func seeds(_ library: UserLibrary, limit: Int = 5) -> [ArtistRef] {
        var score: [String: Double] = [:]
        var names: [String: String] = [:]
        func add(_ a: ArtistRef, _ w: Double) {
            guard !a.id.isEmpty else { return }
            score[a.id, default: 0] += w
            names[a.id] = a.name
        }
        for f in library.followedArtists { add(ArtistRef(id: f.item.id, name: f.item.name), 4) }
        for t in library.likedTracks { if let a = t.item.artists.first { add(a, 3) } }
        for h in library.history.prefix(200) { if let a = h.track.artists.first { add(a, 1) } }
        return score.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit).map { ArtistRef(id: $0.key, name: names[$0.key] ?? "") }
    }

    /// Artists high in the seeds' lists of similar artists, each list
    /// counting its weight (1 by default: how much the seed is liked), first;
    /// artists the library already has are left out. Being in several lists
    /// counts, but less than being high in them: a well-known name every
    /// list holds far down (a « hub ») is no closer than the first of one.
    public static func artists(related: [[ArtistSummary]], known: Set<String>, weights: [Double]? = nil,
                               limit: Int = 12) -> [ArtistSummary] {
        var score: [String: Double] = [:]
        var byId: [String: ArtistSummary] = [:]
        for (i, list) in related.enumerated() {
            let weight = weights.map { i < $0.count ? max(0, $0[i]) : 0 } ?? 1
            for (rank, a) in list.enumerated() where !known.contains(a.id) {
                score[a.id, default: 0] += weight / Double(rank + 1).squareRoot()
                byId[a.id] = byId[a.id] ?? a
            }
        }
        return score.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit).compactMap { byId[$0.key] }
    }

    /// Every artist the library knows (followed, liked, saved,
    /// played, in a playlist), and with `stats` those played long ago.
    public static func known(_ library: UserLibrary, stats: ListeningStats? = nil) -> Set<String> {
        var ids = Set(library.followedArtists.map(\.item.id))
        for t in library.likedTracks { ids.formUnion(t.item.artists.map(\.id)) }
        for r in library.savedReleases { ids.formUnion(r.item.artists.map(\.id)) }
        for t in stats?.tracks.values.map({ $0 }) ?? [] { ids.formUnion(t.artists.map(\.id)) }
        for h in library.history.prefix(500) { ids.formUnion(h.track.artists.map(\.id)) }
        for p in library.playlists where p.isHandMade { for t in p.tracks { ids.formUnion(t.artists.map(\.id)) } }
        return ids
    }
}
