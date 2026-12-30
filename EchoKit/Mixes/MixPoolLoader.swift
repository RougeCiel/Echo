import Foundation

/// The catalog calls a mix needs, decided before any is made: the budget
/// can be checked, and the same plan loads the same pool.
public struct MixFetchPlan: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        /// `radioTracks(id:)`, 1 request.
        case moodRadio(id: String, energy: Double)
        /// `chartTracks(genreId:)`, 1 request.
        case genreChart(String)
        /// `radio(artistId:)`, 1 request, never cached.
        case artistRadio(ArtistRef)
        /// `topTracks(artistId:)`, 1 request: an artist of a sub-style.
        case styleArtist(ArtistRef, style: String)
        /// `radio(artistId:)`, 1 request: the artists around one of a sub-style.
        case styleRadio(ArtistRef, style: String)
        /// `release(id:)`, 2 requests.
        case release(String)

        public var requestCount: Int {
            if case .release = self { return 2 }
            return 1
        }
    }

    public var sources: [Source]

    public init(sources: [Source] = []) { self.sources = sources }

    public var requestCount: Int { sources.reduce(0) { $0 + $1.requestCount } }

    /// The releases it loads, sorted: Nouveautés is made again only when
    /// they change (`GeneratedMix.inputKey`).
    public var inputKey: String {
        sources.compactMap { if case .release(let id) = $0 { return id } else { return nil } }.sorted().joined(separator: ",")
    }
}

/// What a plan brought back.
public struct MixPool: Sendable {
    /// In the plan's order, whatever order the calls came back in.
    public var candidates: [MixCandidate]
    public var sources: Int
    public var failed: Int

    public init(candidates: [MixCandidate], sources: Int, failed: Int) {
        self.candidates = candidates
        self.sources = sources
        self.failed = failed
    }

    /// Every call failed (offline): keep the mix already shown.
    public var isDegraded: Bool { sources > 0 && failed == sources }
}

/// Runs a plan against the catalog, gently: `width` calls at a time, each
/// batch taking at least `interval` (2 per 500 ms, a release being 2
/// requests: 8 requests a second at most, under Deezer's 10). Loads made at
/// once by the same loader (the daily mixes and a « J'ai envie de… ») share
/// that pace rather than doubling it. A failed call is skipped; a cancelled
/// load returns nil, never part of a pool.
public struct MixPoolLoader: Sendable {
    private let catalog: any MusicCatalog
    private let width: Int
    private let interval: Duration
    private let pace = Pace()

    public init(catalog: any MusicCatalog, width: Int = 2, interval: Duration = .milliseconds(500)) {
        self.catalog = catalog
        self.width = max(1, width)
        self.interval = interval
    }

    /// When each batch may start, for every load of one loader: `interval`
    /// after the one before, whichever load it belonged to.
    private actor Pace {
        private var last: ContinuousClock.Instant?

        func slot(after interval: Duration) -> ContinuousClock.Instant {
            let now = ContinuousClock.now
            let start = last.map { max(now, $0.advanced(by: interval)) } ?? now
            last = start
            return start
        }
    }

    public func load(_ plan: MixFetchPlan) async -> MixPool? {
        guard let results = await paced(plan.sources, { try await self.fetch($0) }) else { return nil }
        var candidates: [MixCandidate] = []
        var failed = 0
        for result in results {
            switch result {
            case .success(let found): candidates += found
            case .failure: failed += 1
            }
        }
        return MixPool(candidates: candidates, sources: plan.sources.count, failed: failed)
    }

    /// The genre of each release (nil: the catalog gives none), at the same
    /// pace. A failed lookup is left out, not learned as "none"; nil if cancelled.
    public func genres(ofReleases ids: [String]) async -> [String: String?]? {
        var seen = Set<String>()
        let unique = ids.filter { !$0.isEmpty && seen.insert($0).inserted }
        let catalog = self.catalog
        guard let results = await paced(unique, { try await catalog.genreId(ofRelease: $0) }) else { return nil }
        var out: [String: String?] = [:]
        for (id, result) in zip(unique, results) {
            if case .success(let genre) = result { out[id] = .some(genre) }
        }
        return out
    }

    /// The tempo and gain of each Deezer track (other sources' ids are left
    /// out), at the same pace. A failed lookup is left out, to be asked
    /// again; nil if cancelled.
    public func audioFacts(ofTracks ids: [String]) async -> [String: TrackAudioFacts]? {
        var seen = Set<String>()
        let unique = ids.filter { TempoCache.isDeezerId($0) && seen.insert($0).inserted }
        let catalog = self.catalog
        // One request each: twice the width stays at 8 a second.
        guard let results = await paced(unique, width: width * 2, { try await catalog.audioFacts(trackId: $0) }) else { return nil }
        var out: [String: TrackAudioFacts] = [:]
        for (id, result) in zip(unique, results) {
            if case .success(let facts) = result { out[id] = facts }
        }
        return out
    }

    /// Where the excerpt of each Deezer track can be read for the next
    /// minutes (nil: it has none), at the same pace; nil if cancelled.
    public func previews(ofTracks ids: [String]) async -> [String: URL?]? {
        var seen = Set<String>()
        let unique = ids.filter { TempoCache.isDeezerId($0) && seen.insert($0).inserted }
        let catalog = self.catalog
        guard let results = await paced(unique, width: width * 2, { try await catalog.previewURL(trackId: $0) }) else { return nil }
        var out: [String: URL?] = [:]
        for (id, result) in zip(unique, results) {
            if case .success(let url) = result { out[id] = .some(url) }
        }
        return out
    }

    private func fetch(_ source: MixFetchPlan.Source) async throws -> [MixCandidate] {
        switch source {
        case .moodRadio(let id, let energy):
            let hint = MoodHint(energy: energy, confidence: 0.5)
            return try await catalog.radioTracks(id: id).map { MixCandidate(track: $0, mood: hint) }
        case .genreChart(let genre):
            return try await catalog.chartTracks(genreId: genre).map { MixCandidate(track: $0, genre: genre) }
        case .artistRadio(let artist):
            return try await catalog.radio(artistId: artist.id).map { MixCandidate(track: $0, radioOf: artist.id) }
        case .styleArtist(let artist, let style):
            return try await catalog.topTracks(artistId: artist.id).map { styled($0, style) }
        case .styleRadio(let artist, let style):
            return try await catalog.radio(artistId: artist.id).map { styled($0, style) }
        case .release(let id):
            let release = try await catalog.release(id: id)
            return release.tracks.map { t in
                // The engine groups a release's tracks by their release id.
                let track = t.releaseId == nil
                    ? Track(id: t.id, title: t.title, artists: t.artists, releaseId: release.id, artworkURL: t.artworkURL,
                            duration: t.duration, isrc: t.isrc, explicit: t.explicit, trackNumber: t.trackNumber,
                            discNumber: t.discNumber, releaseTitle: t.releaseTitle ?? release.title)
                    : t
                return MixCandidate(track: track, genre: release.genreId, releaseDate: release.releaseDate,
                                    releaseKind: release.kind)
            }
        }
    }

    private func styled(_ track: Track, _ style: String) -> MixCandidate {
        MixCandidate(track: track, genre: style,
                     mood: SubStyle.of(style).map { MoodHint(energy: $0.energy, confidence: 0.5) })
    }

    /// `work` on every item, `width` at a time, each batch starting at least
    /// `interval` after the one before (this load's or another's); results
    /// in the items' order. nil once cancelled.
    private func paced<Item: Sendable, Output: Sendable>(
        _ items: [Item], width: Int? = nil, _ work: @escaping @Sendable (Item) async throws -> Output
    ) async -> [Result<Output, Error>]? {
        let width = width ?? self.width
        var results: [Result<Output, Error>] = []
        let clock = ContinuousClock()
        var start = 0
        while start < items.count {
            if Task.isCancelled { return nil }
            let slot = await pace.slot(after: interval)
            if slot > clock.now {
                do { try await Task.sleep(until: slot, clock: clock) } catch { return nil }
            }
            let end = min(start + width, items.count)
            let batch = await withTaskGroup(of: (Int, Result<Output, Error>).self) { group in
                for i in start..<end {
                    let item = items[i]
                    group.addTask {
                        do { return (i, .success(try await work(item))) } catch { return (i, .failure(error)) }
                    }
                }
                var done: [(Int, Result<Output, Error>)] = []
                for await result in group { done.append(result) }
                return done.sorted { $0.0 < $1.0 }.map(\.1)
            }
            if Task.isCancelled { return nil }
            results += batch
            start = end
        }
        return results
    }
}
