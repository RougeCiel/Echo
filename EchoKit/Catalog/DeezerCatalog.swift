import Foundation

/// The metadata the app reads: search, release pages, artist pages. Audio
/// never comes from a catalog (see `SourceResolver`).
public protocol MusicCatalog: Sendable {
    func search(_ query: String) async throws -> SearchResults
    /// The next page of one list of `search` results (`offset` from
    /// `SearchResults.nextOffsets`); only that list is filled.
    func searchPage(_ query: String, kind: SearchKind, offset: Int) async throws -> SearchResults
    func release(id: String) async throws -> Release
    func artist(id: String) async throws -> Artist
    /// Tracks of the artist and of similar artists, in a new order on each call.
    func radio(artistId: String) async throws -> [Track]
    /// An artist's most played tracks, 50 at most.
    func topTracks(artistId: String) async throws -> [Track]
    /// Ids of the artist's releases holding the same song as `track` (the
    /// album of a single, a best-of…), its own release included.
    func releaseIds(containing track: Track) async throws -> [String]
    /// What the home page shows: charts and an editorial selection.
    func home() async throws -> HomeFeed
    /// The artist's releases, newest first.
    func latestReleases(of artist: ArtistRef) async throws -> [Release]
    /// This catalog's copy of a track known from elsewhere (ISRC first).
    func matchTrack(title: String, artist: String, isrc: String?, duration: TimeInterval?) async throws -> Track?
    func matchRelease(title: String, artist: String) async throws -> Release?
    func matchArtist(name: String) async throws -> ArtistSummary?
    /// Every artist of that very name, the catalog's order (homonyms).
    func artists(named name: String) async throws -> [ArtistSummary]
    /// The song by any of `artists`, its title as written elsewhere, of the same length (5 s).
    func matchTrackLoosely(title: String, artists: [String], duration: TimeInterval?) async throws -> Track?
    /// The artist written another way ("The Weeknd" / "Weeknd", "P!nk" / "Pink").
    func matchArtistLoosely(name: String) async throws -> ArtistSummary?
    /// One track by its id, with its release.
    func track(id: String) async throws -> Track?
    /// Genres to explore.
    func genres() async throws -> [Genre]
    /// A genre's charts.
    func genreFeed(id: String) async throws -> GenreFeed
    /// A catalog playlist's tracks, in its order (duplicates kept).
    func playlistTracks(id: String) async throws -> [Track]
    /// A catalog radio's tracks (a mood radio), most popular first.
    func radioTracks(id: String) async throws -> [Track]
    /// A genre's chart tracks.
    func chartTracks(genreId: String) async throws -> [Track]
    /// A playlist's title, curator and cover (an opened or shared link).
    func playlist(id: String) async throws -> CatalogPlaylist
    /// Artists similar to this one.
    func relatedArtists(of id: String) async throws -> [ArtistSummary]
    /// The catalog genre of a release (nil: none).
    func genreId(ofRelease id: String) async throws -> String?
    /// The genre of an artist, from the release of their most popular track.
    func genreId(ofArtist id: String) async throws -> String?
    /// An artist's name and picture, without the rest of their page.
    func artistSummary(id: String) async throws -> ArtistSummary?
    /// A track's tempo and gain, which only its own page gives (no list does).
    func audioFacts(trackId: String) async throws -> TrackAudioFacts
    /// A 30 s excerpt of the track (an MP3), nil when there is none. The
    /// address holds for some 15 minutes: to be read at once.
    func previewURL(trackId: String) async throws -> URL?
}

/// What the catalog says of how a track sounds; nil: it does not say.
public struct TrackAudioFacts: Equatable, Sendable {
    /// Beats a minute; Deezer's 0 (unknown) is nil.
    public var bpm: Double?
    /// Deezer's `gain`, in dB, as given.
    public var gain: Double?

    public init(bpm: Double?, gain: Double?) {
        self.bpm = bpm.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        self.gain = gain.flatMap { $0.isFinite ? $0 : nil }
    }
}

public extension MusicCatalog {
    func searchPage(_ query: String, kind: SearchKind, offset: Int) async throws -> SearchResults { .empty }
    func radio(artistId: String) async throws -> [Track] { [] }
    func topTracks(artistId: String) async throws -> [Track] { [] }
    func releaseIds(containing track: Track) async throws -> [String] { [] }
    func home() async throws -> HomeFeed { .empty }
    func latestReleases(of artist: ArtistRef) async throws -> [Release] { [] }
    func matchTrack(title: String, artist: String, isrc: String?, duration: TimeInterval?) async throws -> Track? { nil }
    func matchRelease(title: String, artist: String) async throws -> Release? { nil }
    func matchArtist(name: String) async throws -> ArtistSummary? { nil }
    func artists(named name: String) async throws -> [ArtistSummary] { [] }
    func matchTrackLoosely(title: String, artists: [String], duration: TimeInterval?) async throws -> Track? { nil }
    func matchArtistLoosely(name: String) async throws -> ArtistSummary? { nil }
    func track(id: String) async throws -> Track? { nil }
    func genres() async throws -> [Genre] { [] }
    func genreFeed(id: String) async throws -> GenreFeed { .empty }
    func playlistTracks(id: String) async throws -> [Track] { [] }
    func radioTracks(id: String) async throws -> [Track] { [] }
    func chartTracks(genreId: String) async throws -> [Track] { [] }
    func playlist(id: String) async throws -> CatalogPlaylist { throw CatalogError.decoding("playlist") }
    func relatedArtists(of id: String) async throws -> [ArtistSummary] { [] }
    func genreId(ofRelease id: String) async throws -> String? { nil }
    func genreId(ofArtist id: String) async throws -> String? { nil }
    func artistSummary(id: String) async throws -> ArtistSummary? { nil }
    func audioFacts(trackId: String) async throws -> TrackAudioFacts { TrackAudioFacts(bpm: nil, gain: nil) }
    func previewURL(trackId: String) async throws -> URL? { nil }
}

/// The home page's catalog shelves.
public struct HomeFeed: Sendable {
    public var topTracks: [Track]
    public var topReleases: [Release]
    public var topArtists: [ArtistSummary]
    /// Recent releases picked by the catalog's editors.
    public var selection: [Release]
    /// Popular playlists of the catalog.
    public var playlists: [CatalogPlaylist]

    public static let empty = HomeFeed(topTracks: [], topReleases: [], topArtists: [], selection: [])

    public init(topTracks: [Track], topReleases: [Release], topArtists: [ArtistSummary], selection: [Release],
                playlists: [CatalogPlaylist] = []) {
        self.topTracks = topTracks
        self.topReleases = topReleases
        self.topArtists = topArtists
        self.selection = selection
        self.playlists = playlists
    }

    public var isEmpty: Bool { topTracks.isEmpty && topReleases.isEmpty && topArtists.isEmpty && selection.isEmpty }
}


public enum Catalog {
    /// The catalog the app uses. Deezer: up to date (new releases the day they
    /// come out), well ranked,
    /// full tracklists with disc and track numbers.
    public static let shared: any MusicCatalog = DeezerCatalog.shared
}

/// Deezer's public API (api.deezer.com, no key): metadata only, previews unused.
/// Memory cache, identical requests merged,
/// retries on 5xx, network errors and Deezer's quota error (50 requests / 5 s).
public actor DeezerCatalog: MusicCatalog {
    public static let shared = DeezerCatalog()

    private let baseURL: URL
    private let transport: HTTPTransport
    private let cacheTTL: TimeInterval
    private var cache: [URL: (date: Date, data: Data)] = [:]
    private var inFlight: [URL: Task<Data, Error>] = [:]

    public init(baseURL: URL = URL(string: "https://api.deezer.com")!,
                // Half the usual wait: Deezer starts answering well within a
                // second, whatever the list's length, and with the retries a
                // request lost on the way kept a spinner up for 45 s.
                transport: HTTPTransport = URLSessionTransport(timeout: 8),
                cacheTTL: TimeInterval = 30 * 60) {
        self.baseURL = baseURL
        self.transport = transport
        self.cacheTTL = cacheTTL
    }

    // MARK: MusicCatalog

    public func search(_ query: String) async throws -> SearchResults {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return .empty }
        async let tracks = searchPage(q, kind: .tracks, offset: 0)
        async let albums = searchPage(q, kind: .releases, offset: 0)
        async let artists = searchPage(q, kind: .artists, offset: 0)
        var r = try await tracks
        if let a = try? await albums { r = r.appending(a, of: .releases) }
        if let a = try? await artists { r = r.appending(a, of: .artists) }
        return r
    }

    public func searchPage(_ query: String, kind: SearchKind, offset: Int) async throws -> SearchResults {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return .empty }
        // Fewer artists on the first page: the search page shows them last.
        let limit = kind == .artists && offset == 0 ? 10 : 25
        let params = ["q": q, "limit": String(limit), "index": String(offset)]
        var r = SearchResults.empty
        let hasNext: Bool
        switch kind {
        case .tracks:
            let page: Page<DTrack> = try await get("search/track", params)
            r.tracks = page.data.map { $0.track() }
            hasNext = page.next != nil && !page.data.isEmpty
        case .releases:
            let page: Page<DAlbum> = try await get("search/album", params)
            r.releases = Self.distinctReleases(page.data.map { $0.release() })
            hasNext = page.next != nil && !page.data.isEmpty
        case .artists:
            let page: Page<DArtist> = try await get("search/artist", params)
            r.artists = page.data.map(\.summary)
            hasNext = page.next != nil && !page.data.isEmpty
        }
        if hasNext { r.nextOffsets[kind] = offset + limit }
        return r
    }

    public func release(id: String) async throws -> Release {
        async let album: DAlbum = get("album/\(id)")
        async let listing: Page<DTrack> = get("album/\(id)/tracks", ["limit": "500"])
        let a = try await album
        let tracks = ((try? await listing.data) ?? a.tracks?.data ?? []).map { $0.track(in: a) }
        return a.release(tracks: tracks)
    }

    public func artist(id: String) async throws -> Artist {
        async let info: DArtist = get("artist/\(id)")
        async let top: Page<DTrack> = get("artist/\(id)/top", ["limit": "10"])
        async let albums: Page<DAlbum> = get("artist/\(id)/albums", ["limit": "200"])
        let a = try await info
        let releases = Self.distinctReleases(((try? await albums.data) ?? []).map { $0.release(artist: a.ref) })
            .sorted { ($0.releaseDate ?? .distantPast) > ($1.releaseDate ?? .distantPast) }
        return Artist(id: a.idString, name: a.name ?? "", avatarURL: a.pictureURL, bannerURL: nil, bio: nil,
                      topTracks: ((try? await top.data) ?? []).map { $0.track() },
                      albums: releases.filter { $0.kind == .album || $0.kind == .other },
                      singles: releases.filter { $0.kind == .single || $0.kind == .ep },
                      compilations: releases.filter { $0.kind == .compilation })
    }

    public func topTracks(artistId: String) async throws -> [Track] {
        let page: Page<DTrack> = try await get("artist/\(artistId)/top", ["limit": "50"])
        return page.data.map { $0.track() }
    }

    public func radio(artistId: String) async throws -> [Track] {
        // Not cached: Deezer draws a new selection each time, which is what
        // keeps a long radio going.
        // Most listened to first: they are the likeliest to be found in a torrent.
        let page: Page<DTrack> = try await get("artist/\(artistId)/radio", ["limit": "50"], cached: false)
        return page.data.sorted { ($0.rank ?? 0) > ($1.rank ?? 0) }.map { $0.track() }
    }

    public func releaseIds(containing track: Track) async throws -> [String] {
        guard let artist = track.artists.first else { return [] }
        let title = TextNormalizer.strippingEditionNoise(track.title).replacingOccurrences(of: "\"", with: "")
        let page = try await searchTracks(artist: artist.name, title: title, limit: 50)
        let key = TextNormalizer.songKey(title: track.title, artist: artist.name)
        var seen = Set<String>()
        return page.data.compactMap { t -> String? in
            guard t.artist.map({ String($0.id) }) == artist.id || t.artist?.name.map(TextNormalizer.normalize) == TextNormalizer.normalize(artist.name),
                  TextNormalizer.songKey(title: t.title ?? "", artist: artist.name) == key,
                  let id = t.album.map({ String($0.id) }), seen.insert(id).inserted else { return nil }
            return id
        }
    }

    public func home() async throws -> HomeFeed {
        async let chart: DChart = get("chart/0", ["limit": "20"])
        async let selection: Page<DAlbum> = get("editorial/0/selection", ["limit": "20"])
        let c = try? await chart
        let picks = Self.distinctReleases(((try? await selection.data) ?? []).map { $0.release() })
        guard c != nil || !picks.isEmpty else { throw CatalogError.decoding("Deezer chart") }
        return HomeFeed(topTracks: (c?.tracks?.data ?? []).map { $0.track() },
                        topReleases: Self.distinctReleases((c?.albums?.data ?? []).map { $0.release() }),
                        topArtists: (c?.artists?.data ?? []).map(\.summary),
                        selection: picks,
                        playlists: (c?.playlists?.data ?? []).map(\.playlist))
    }

    public func genres() async throws -> [Genre] {
        let page: Page<DGenre> = try await get("genre", [:])
        // "All" and audiobooks are not genres to explore.
        return page.data.filter { $0.id != 0 && $0.id != 457 }.map(\.genre)
    }

    public func genreFeed(id: String) async throws -> GenreFeed {
        let c: DChart = try await get("chart/\(id)", ["limit": "20"])
        return GenreFeed(tracks: (c.tracks?.data ?? []).map { $0.track() },
                         releases: Self.distinctReleases((c.albums?.data ?? []).map { $0.release() }),
                         artists: id == "0" ? (c.artists?.data ?? []).map(\.summary) : Self.genreArtists(c),
                         playlists: (c.playlists?.data ?? []).map(\.playlist))
    }

    /// A genre's artists: those of its chart's tracks and albums, in turn.
    /// Deezer's artist chart (`chart/{id}/artists`, and `genre/{id}/artists`
    /// too) is the country's whatever the genre: Jul and Ninho in Blues.
    private static func genreArtists(_ c: DChart) -> [ArtistSummary] {
        let fromTracks = (c.tracks?.data ?? []).compactMap(\.artist)
        let fromAlbums = (c.albums?.data ?? []).compactMap(\.artist)
        var seen = Set<Int64>()
        var out: [ArtistSummary] = []
        for i in 0..<max(fromTracks.count, fromAlbums.count) {
            for a in [i < fromTracks.count ? fromTracks[i] : nil, i < fromAlbums.count ? fromAlbums[i] : nil].compactMap({ $0 })
            where a.name?.isEmpty == false && seen.insert(a.id).inserted {
                out.append(a.summary)
            }
        }
        return out
    }

    public func playlist(id: String) async throws -> CatalogPlaylist {
        let p: DPlaylist = try await get("playlist/\(id)", [:])
        return p.playlist
    }

    /// Deezer pages playlists (`next` carries the next `index`): up to
    /// `playlistTrackLimit` tracks, 200 a request.
    public func playlistTracks(id: String) async throws -> [Track] {
        var tracks: [DTrack] = []
        var index = 0
        while tracks.count < Self.playlistTrackLimit {
            let query = index == 0 ? ["limit": "200"] : ["limit": "200", "index": String(index)]
            let page: Page<DTrack> = try await get("playlist/\(id)/tracks", query)
            tracks += page.data
            guard let next = page.next, !page.data.isEmpty else { break }
            // The index the next page names; 200 further on when it names none.
            let named = URLComponents(string: next)?.queryItems?.first { $0.name == "index" }?.value.flatMap { Int($0) }
            let following = named ?? index + 200
            guard following > index else { break }
            index = following
        }
        return tracks.prefix(Self.playlistTrackLimit).map { $0.track() }
    }

    static let playlistTrackLimit = 1000

    /// A radio's tracks come in a fixed order (popular and obscure mixed):
    /// the 60 most listened to, the likeliest to be found in a torrent.
    public func radioTracks(id: String) async throws -> [Track] {
        let page: Page<DTrack> = try await get("radio/\(id)/tracks", ["limit": "100"])
        return page.data.enumerated()
            .sorted { a, b in
                let (ra, rb) = (a.element.rank ?? 0, b.element.rank ?? 0)
                return ra != rb ? ra > rb : a.offset < b.offset
            }
            .prefix(60).map { $0.element.track() }
    }

    public func chartTracks(genreId: String) async throws -> [Track] {
        let page: Page<DTrack> = try await get("chart/\(genreId)/tracks", ["limit": "100"])
        return page.data.map { $0.track() }
    }

    public func relatedArtists(of id: String) async throws -> [ArtistSummary] {
        let page: Page<DArtist> = try await get("artist/\(id)/related", ["limit": "20"])
        return page.data.map(\.summary)
    }

    public func genreId(ofRelease id: String) async throws -> String? {
        let a: DAlbum = try await get("album/\(id)")
        return a.genreId
    }

    public func genreId(ofArtist id: String) async throws -> String? {
        let top: Page<DTrack> = try await get("artist/\(id)/top", ["limit": "5"])
        // The first albums of the top tracks; the first one with a genre.
        var seen = Set<Int64>()
        for albumId in top.data.compactMap({ $0.album?.id }) where seen.insert(albumId).inserted {
            if let g = try? await genreId(ofRelease: String(albumId)) { return g }
            if seen.count == 2 { break }
        }
        return nil
    }

    public func artistSummary(id: String) async throws -> ArtistSummary? {
        let a: DArtist = try await get("artist/\(id)")
        return a.name == nil ? nil : a.summary
    }

    public func latestReleases(of artist: ArtistRef) async throws -> [Release] {
        let page: Page<DAlbum> = try await get("artist/\(artist.id)/albums", ["limit": "200"])
        return Self.distinctReleases(page.data.map { $0.release(artist: artist) })
            .sorted { ($0.releaseDate ?? .distantPast) > ($1.releaseDate ?? .distantPast) }
    }

    public func track(id: String) async throws -> Track? {
        let t: DTrack = try await get("track/\(id)")
        return t.title == nil ? nil : t.track()
    }

    /// The same page as `track(id:)` (and its cache).
    public func audioFacts(trackId: String) async throws -> TrackAudioFacts {
        let t: DTrack = try await get("track/\(trackId)")
        return TrackAudioFacts(bpm: t.bpm, gain: t.gain)
    }

    public func previewURL(trackId: String) async throws -> URL? {
        // Not from the cache, which outlives the address.
        let t: DTrack = try await get("track/\(trackId)", cached: false)
        return t.preview.flatMap { $0.isEmpty ? nil : URL(string: $0) }
    }

    public func matchTrack(title: String, artist: String, isrc: String?, duration: TimeInterval?) async throws -> Track? {
        if let isrc = isrc?.trimmingCharacters(in: .whitespaces), !isrc.isEmpty,
           let byCode: DTrack = try? await get("track/isrc:\(isrc)"), byCode.title != nil {
            return byCode.track()
        }
        let clean = TextNormalizer.strippingEditionNoise(title).replacingOccurrences(of: "\"", with: "")
        let page = try await searchTracks(artist: artist, title: clean, limit: 15)
        let key = TextNormalizer.songKey(title: title, artist: artist)
        let artistKey = TextNormalizer.normalize(artist)
        let candidates = page.data.filter {
            TextNormalizer.songKey(title: $0.title ?? "", artist: artist) == key
                && $0.artist?.name.map(TextNormalizer.normalize) == artistKey
        }
        // The closest length within 5 s: same recording, not an edit or a live take.
        let close = candidates
            .compactMap { t -> (DTrack, Double)? in
                guard let duration, duration > 0, let d = t.duration, abs(d - duration) <= 5 else { return nil }
                return (t, abs(d - duration))
            }
            .min { $0.1 < $1.1 }?.0
        return (close ?? candidates.first)?.track()
    }

    public func matchRelease(title: String, artist: String) async throws -> Release? {
        let clean = TextNormalizer.strippingEditionNoise(title).replacingOccurrences(of: "\"", with: "")
        var page: Page<DAlbum> = try await get("search/album", ["q": "artist:\"\(artist)\" album:\"\(clean)\"", "limit": "15"])
        if page.data.isEmpty { page = try await get("search/album", ["q": "\(artist) \(clean)", "limit": "15"]) }
        let titleKey = TextNormalizer.normalize(TextNormalizer.strippingEditionNoise(title))
        let artistKey = TextNormalizer.normalize(artist)
        let sameArtist = page.data.filter { $0.artist?.name.map(TextNormalizer.normalize) == artistKey }
        let match = sameArtist.first { TextNormalizer.normalize(TextNormalizer.strippingEditionNoise($0.title ?? "")) == titleKey }
        return match?.release()
    }

    public func matchArtist(name: String) async throws -> ArtistSummary? {
        let page: Page<DArtist> = try await get("search/artist", ["q": name, "limit": "10"])
        let key = TextNormalizer.normalize(name)
        return page.data.first { $0.name.map(TextNormalizer.normalize) == key }?.summary
    }

    public func artists(named name: String) async throws -> [ArtistSummary] {
        let page: Page<DArtist> = try await get("search/artist", ["q": name, "limit": "15"])
        let key = TextNormalizer.normalize(name)
        return page.data.filter { $0.name.map(TextNormalizer.normalize) == key }.map(\.summary)
    }

    public func matchTrackLoosely(title: String, artists: [String], duration: TimeInterval?) async throws -> Track? {
        guard let duration, duration > 0, let first = artists.first else { return nil }
        let simple = WebLibraryImport.simplifiedTitle(title)
        let clean = TextNormalizer.strippingEditionNoise(simple.isEmpty ? title : simple).replacingOccurrences(of: "\"", with: "")
        let page: Page<DTrack> = try await get("search/track", ["q": "\(first) \(clean)", "limit": "25"])
        let wanted = Self.looseTitle(title)
        return page.data
            .filter { t in
                guard let d = t.duration, abs(d - duration) <= 5, Self.looseTitle(t.title ?? "") == wanted,
                      let name = t.artist?.name else { return false }
                return artists.contains { Self.sameArtist($0, name) }
            }
            .min { abs(($0.duration ?? 0) - duration) < abs(($1.duration ?? 0) - duration) }?
            .track()
    }

    public func matchArtistLoosely(name: String) async throws -> ArtistSummary? {
        let page: Page<DArtist> = try await get("search/artist", ["q": name, "limit": "10"])
        return page.data.first { $0.name.map { Self.sameArtist(name, $0, partOfACredit: false) } ?? false }?.summary
    }

    /// A title as two services may both write it: without its suffix, its
    /// brackets, its apostrophes ("Don't" / "Dont").
    /// Another recording ("(Live)", "- Remix") keeps its word: not the same song.
    static func looseTitle(_ title: String) -> String {
        var t = title.replacingOccurrences(of: "[’'`]", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)\s+[-–]\s+(from\s.*|.*remaster.*|radio edit|single version|album version|mono|stereo|bonus track)$"#,
                                   with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)\s+(feat\.?|ft\.|featuring)\s+.*$"#, with: "", options: .regularExpression)
        // "NeverEnding Story" / "Never Ending Story".
        return TextNormalizer.songKey(title: t, artist: nil).replacingOccurrences(of: " ", with: "")
    }

    /// One artist written two ways: "The Weeknd" / "Weeknd", "P!nk" / "Pink",
    /// or one name of a credit line ("Martin Garrix & Mesto"; two words at
    /// least, so "Justice" is not "Lone Justice").
    static func sameArtist(_ a: String, _ b: String, partOfACredit: Bool = true) -> Bool {
        func squeezed(_ s: String) -> String {
            // "P!nk", "A$AP Rocky", "Ke$ha".
            var n = TextNormalizer.normalize(s.replacingOccurrences(of: "!", with: "i").replacingOccurrences(of: "$", with: "s"))
            if n.hasPrefix("the ") { n.removeFirst(4) }
            return n.replacingOccurrences(of: " ", with: "")
        }
        let x = squeezed(a), y = squeezed(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        if x == y { return true }
        guard partOfACredit else { return false }
        let credits = WebLibraryImport.credits(b).map(squeezed)
        if credits.count > 1, credits.contains(x) { return true }
        let other = WebLibraryImport.credits(a).map(squeezed)
        return other.count > 1 && other.contains(y)
    }

    /// Field search (`artist:"…" track:"…"`) first; Deezer's index sometimes
    /// answers it with nothing for an artist a plain query finds.
    private func searchTracks(artist: String, title: String, limit: Int) async throws -> Page<DTrack> {
        let fielded: Page<DTrack> = try await get("search/track", ["q": "artist:\"\(artist)\" track:\"\(title)\"", "limit": String(limit)])
        if !fielded.data.isEmpty { return fielded }
        return try await get("search/track", ["q": "\(artist) \(title)", "limit": String(limit)])
    }

    /// Deezer lists the same release several times (explicit and clean,
    /// reissues under the same title): one per title, artist and kind.
    static func distinctReleases(_ releases: [Release]) -> [Release] {
        var seen = Set<String>()
        return releases.filter {
            let key = "\(TextNormalizer.normalize($0.title))|\($0.artists.first?.id ?? "")|\($0.kind.rawValue)"
            return seen.insert(key).inserted
        }
    }

    // MARK: Plumbing

    private func get<T: Decodable>(_ path: String, _ query: [String: String] = [:], cached: Bool = true) async throws -> T {
        var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            comps.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        let data = cached ? try await data(for: comps.url!) : try await Self.fetch(comps.url!, transport: transport)
        if let failure = try? JSONDecoder().decode(DError.self, from: data) {
            // « no data »: withdrawn, trying again changes nothing.
            if failure.error.code == 800 { throw CatalogError.http(404) }
            throw CatalogError.decoding("Deezer \(failure.error.code ?? 0): \(failure.error.message ?? "")")
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw CatalogError.decoding("\(T.self)")
        }
    }

    private func data(for url: URL) async throws -> Data {
        if let hit = cache[url], Date().timeIntervalSince(hit.date) < cacheTTL { return hit.data }
        if let running = inFlight[url] { return try await running.value }
        let transport = self.transport
        let task = Task { try await Self.fetch(url, transport: transport) }
        inFlight[url] = task
        defer { inFlight[url] = nil }
        let data = try await task.value
        // An error (the quota's, still there after the retries) is not the
        // page: kept, it would fail every call to it for the cache's lifetime.
        if (try? JSONDecoder().decode(DError.self, from: data)) != nil { return data }
        let now = Date()
        cache[url] = (now, data)
        // Expired answers are only skipped on read: drop them now and then,
        // or a long session keeps every page it ever fetched.
        if cache.count > Self.cacheSweepThreshold {
            cache = cache.filter { now.timeIntervalSince($0.value.date) < cacheTTL }
        }
        return data
    }

    private static let cacheSweepThreshold = 400

    /// Retries Deezer's quota error (code 4, sent with a 200) after a pause.
    static func fetch(_ url: URL, transport: HTTPTransport, retries: Int = 2) async throws -> Data {
        var attempt = 0
        while true {
            let data = try await Self.fetchWithRetry(url, transport: transport)
            guard let failure = try? JSONDecoder().decode(DError.self, from: data),
                  failure.error.code == 4, attempt < retries else { return data }
            attempt += 1
            try await Task.sleep(nanoseconds: UInt64(1_000_000_000 * attempt))
        }
    }
}

// MARK: - Deezer shapes

private struct Page<T: Decodable>: Decodable {
    let data: [T]
    /// The next page's URL; absent on the last page.
    let next: String?
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        data = (try c.decodeIfPresent(LossyArray<T>.self, forKey: .data))?.elements ?? []
        next = try? c.decodeIfPresent(String.self, forKey: .next)
    }
    enum Key: String, CodingKey { case data, next }
}

private struct DChart: Decodable {
    let tracks: Page<DTrack>?
    let albums: Page<DAlbum>?
    let artists: Page<DArtist>?
    let playlists: Page<DPlaylist>?
}

struct DGenre: Decodable {
    let id: Int64
    let name: String?
    let picture_xl: String?
    var genre: Genre { Genre(id: String(id), name: name ?? "", pictureURL: picture_xl.flatMap(URL.init(string:))) }
}

struct DPlaylist: Decodable {
    struct User: Decodable { let name: String? }
    let id: Int64
    let title: String?
    let nb_tracks: Int?
    let picture_xl: String?
    let user: User?
    /// The playlist's own page names its author `creator`, lists `user`.
    let creator: User?
    var playlist: CatalogPlaylist {
        CatalogPlaylist(id: String(id), title: title ?? "", curator: user?.name ?? creator?.name, trackCount: nb_tracks,
                        pictureURL: picture_xl.flatMap(URL.init(string:)))
    }
}

struct DError: Decodable {
    struct Body: Decodable { let code: Int?; let message: String? }
    let error: Body
}

struct DArtist: Decodable {
    let id: Int64
    let name: String?
    let picture_xl: String?

    var idString: String { String(id) }
    var ref: ArtistRef { ArtistRef(id: idString, name: name ?? "") }
    /// No picture for Deezer's stand-in (an empty picture hash,
    /// "/images/artist//1000x1000-…"): a white disc on the dark pages, where
    /// the app's own dark placeholder shows instead.
    var pictureURL: URL? {
        guard let picture_xl, !picture_xl.contains("/images/artist//") else { return nil }
        return URL(string: picture_xl)
    }
    var summary: ArtistSummary { ArtistSummary(id: idString, name: name ?? "", avatarURL: pictureURL) }
}

struct DAlbum: Decodable {
    struct Tracks: Decodable { let data: [DTrack] }

    let id: Int64
    let title: String?
    let cover_xl: String?
    let record_type: String?
    let release_date: String?
    let label: String?
    let nb_tracks: Int?
    let artist: DArtist?
    let contributors: [DArtist]?
    let tracks: Tracks?
    /// The cover's image id: some albums (the GTA VI score) have it with every
    /// `cover_*` field null.
    let md5_image: String?
    /// The main genre (-1 or absent: none). Album pages, artists' releases
    /// and search give it; charts and the album inside a track do not.
    let genre_id: Int64?

    var genreId: String? { genre_id.flatMap { $0 > 0 ? String($0) : nil } }

    var coverURL: URL? {
        if let url = cover_xl.flatMap(URL.init(string:)) { return url }
        guard let md5 = md5_image, md5.count == 32, md5.allSatisfy(\.isHexDigit) else { return nil }
        return URL(string: "https://cdn-images.dzcdn.net/images/cover/\(md5)/1000x1000-000000-80-0-0.jpg")
    }

    var kind: Release.Kind {
        switch record_type?.lowercased() {
        case "album": return .album
        case "single": return .single
        case "ep": return .ep
        case "compile", "compilation": return .compilation
        default: return .album
        }
    }

    /// Credits: the contributors (main artist first), else the album artist.
    func artists(fallback: ArtistRef? = nil) -> [ArtistRef] {
        var refs = (contributors ?? []).map(\.ref)
        if let main = artist?.ref ?? fallback, !refs.contains(where: { $0.id == main.id }) { refs.insert(main, at: 0) }
        return refs
    }

    func release(artist fallback: ArtistRef? = nil, tracks: [Track] = []) -> Release {
        let discs = tracks.compactMap(\.discNumber).max()
        return Release(id: String(id), title: title ?? "", artists: artists(fallback: fallback), kind: kind,
                       releaseDate: release_date.flatMap(CatalogDate.parse), label: label, artworkURL: coverURL,
                       trackCount: nb_tracks ?? (tracks.isEmpty ? nil : tracks.count), discCount: discs,
                       tracks: tracks, genreId: genreId)
    }
}

struct DTrack: Decodable {
    let id: Int64
    let title: String?
    let duration: Double?
    let isrc: String?
    let explicit_lyrics: Bool?
    /// Popularity (higher: more listened to).
    let rank: Int?
    let track_position: Int?
    let disk_number: Int?
    let artist: DArtist?
    let album: DAlbum?
    /// Only on a track's own page (`track/{id}`); 0 when Deezer does not know.
    let bpm: Double?
    let gain: Double?
    /// A 30 s excerpt; empty when there is none.
    let preview: String?

    /// A track as search results and top tracks list it, with its album.
    func track(in release: DAlbum? = nil) -> Track {
        let album = release ?? self.album
        return Track(id: String(id), title: title ?? "", artists: artist.map { [$0.ref] } ?? [],
                     releaseId: album.map { String($0.id) }, artworkURL: album?.coverURL,
                     duration: duration ?? 0, isrc: isrc, explicit: explicit_lyrics ?? false,
                     trackNumber: track_position, discNumber: disk_number, releaseTitle: album?.title)
    }
}

extension DeezerCatalog {
    /// Deezer names genres, radios and charts in the language asked for,
    /// not the country: without this, a phone set to English gets « French
    /// Chanson » in an app that is French throughout.
    static let requestHeaders = ["Accept": "application/json", "Accept-Language": "fr-FR,fr;q=0.9"]

    /// GET with a retry on 502/503/504 and network errors.
    static func fetchWithRetry(_ url: URL, transport: HTTPTransport, retries: Int = 2) async throws -> Data {
        var attempt = 0
        while true {
            do {
                let (data, status) = try await transport.get(url, headers: requestHeaders)
                if (200..<300).contains(status) { return data }
                if [502, 503, 504].contains(status), attempt < retries {
                    attempt += 1
                    try await Task.sleep(nanoseconds: UInt64(200_000_000 * attempt))
                    continue
                }
                throw CatalogError.http(status)
            } catch let error as CatalogError {
                throw error
            } catch {
                if error is CancellationError || attempt >= retries { throw error }
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(200_000_000 * attempt))
            }
        }
    }
}
