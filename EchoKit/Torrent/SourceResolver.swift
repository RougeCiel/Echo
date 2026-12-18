import Foundation

public enum SourceError: Error, LocalizedError, Sendable {
    case noRelease
    case noTorrent(String)

    public var errorDescription: String? {
        switch self {
        case .noRelease: return "Album introuvable dans le catalogue."
        case .noTorrent(let title): return "Aucune source torrent pour « \(title) »."
        }
    }
}

/// Finds the torrents of a release, best first. Searches every provider in
/// parallel (3 s deadline per provider, like PopcornTime's episode sources)
/// and caches the ranking per release.
public actor SourceResolver {
    public static let shared = SourceResolver()

    private let providers: [MusicTorrentProvider]
    private let catalog: any MusicCatalog
    private var rankings: [String: [ReleaseMatching.Ranked]] = [:]
    /// Searches running, by release id: a second caller (the look-ahead and
    /// the next track's prefetch) waits for the same one.
    private var searching: [String: Task<Search, Never>] = [:]
    /// Releases whose last search found nothing while most providers answered:
    /// a real "no torrent", not a slow or failing network (`foundNothing(for:)`).
    private var foundNone: Set<String> = []
    private var releases: [String: Release] = [:]
    public var preferences = ReleaseMatching.Preferences.stored()
    public let providerDeadline: TimeInterval

    /// Every built-in provider, searched concurrently.
    public static let defaultProviders: [MusicTorrentProvider] = [ApibayProvider(), KnabenProvider(), TorrentsCSVProvider(), BitsearchProvider(), InternetArchiveProvider()]

    public init(providers: [MusicTorrentProvider] = SourceResolver.defaultProviders,
                catalog: any MusicCatalog = Catalog.shared,
                providerDeadline: TimeInterval = 3) {
        self.providers = providers
        self.catalog = catalog
        self.providerDeadline = providerDeadline
    }

    public func setPreferences(_ p: ReleaseMatching.Preferences) {
        preferences = p
        rankings.removeAll()
    }

    /// The full release of a track (its track list is needed to pick files).
    public func release(for track: Track) async throws -> Release {
        guard let id = track.releaseId else { throw SourceError.noRelease }
        if let r = releases[id] { return r }
        let r = try await catalog.release(id: id)
        releases[id] = r
        return r
    }

    /// Below this many seeders, a release's best torrent may not connect:
    /// other releases of the song are looked at too.
    public static let weakSeeders = 3

    /// The release to play `track` from, and the track as that release lists
    /// it: its own release when a healthy torrent has it, else another release
    /// of the artist holding the same song (a single's album, the album of a
    /// soundtrack cut, a best-of) whose torrents have more seeders.
    public func playableRelease(for track: Track) async throws -> (release: Release, track: Track) {
        let own = try await release(for: track)
        let ownTrack = own.tracks.first { $0.id == track.id } ?? track
        let ownBest = await candidates(for: own).map(\.candidate.seeders).max() ?? 0
        if ownBest >= Self.weakSeeders { return (own, ownTrack) }
        guard let pick = await alternatives(for: track, excluding: [own.id]).first,
              pick.seeders > ownBest else { return (own, ownTrack) }
        return (pick.release, pick.track)
    }

    /// Other releases of the artist holding the same song, with a torrent, most seeded
    /// first (catalog order breaks ties): tried when the track's own release has none
    /// healthy, or none of its torrents holds the song.
    public func alternatives(for track: Track, excluding: Set<String>) async -> [(release: Release, track: Track, seeders: Int)] {
        let ids = ((try? await catalog.releaseIds(containing: track)) ?? []).filter { !excluding.contains($0) }.prefix(8)
        guard !ids.isEmpty else { return [] }
        let key = TextNormalizer.songKey(title: track.title, artist: track.artists.first?.name)
        let artistName = track.artists.first?.name
        let catalog = self.catalog
        // Every alternative fetched and searched at once.
        let found = await withTaskGroup(of: (Int, Release, Track, Int)?.self) { group in
            for (n, id) in ids.enumerated() {
                group.addTask {
                    guard let r = try? await catalog.release(id: id),
                          let t = r.tracks.first(where: {
                              TextNormalizer.songKey(title: $0.title, artist: artistName) == key && Self.sameRecording($0, track)
                          })
                    else { return nil }
                    let best = await self.candidates(for: r).map(\.candidate.seeders).max() ?? 0
                    return (n, r, t, best)
                }
            }
            var out: [(Int, Release, Track, Int)] = []
            for await r in group { if let r, r.3 > 0 { out.append(r) } }
            return out
        }
        let sorted = found.sorted { ($0.3, -$0.0) > ($1.3, -$1.0) }
        for r in sorted { releases[r.1.id] = r.1 }
        return sorted.map { (release: $0.1, track: $0.2, seeders: $0.3) }
    }

    /// Whether two catalog tracks of the same song are the same recording, by
    /// length: a live take, an extended or re-recorded version lasts noticeably
    /// longer or shorter. Unknown lengths count as the same.
    public static func sameRecording(_ a: Track, _ b: Track) -> Bool {
        guard a.duration > 0, b.duration > 0 else { return true }
        let tolerance = max(4, 0.03 * max(a.duration, b.duration))
        return abs(a.duration - b.duration) <= tolerance
    }

    /// Whether a file of `actual` seconds is another recording than the catalog's
    /// track of `expected` seconds: much shorter (an edit, a preview), or much longer
    /// (a live take, an extended mix). Loose: a streamed file's length is an
    /// estimate, and a hidden track may follow the last one.
    public static func otherRecording(expected: TimeInterval, actual: TimeInterval) -> Bool {
        guard expected > 0, actual > 0, abs(actual - expected) > 20 else { return false }
        return actual < 0.85 * expected || actual > 1.35 * expected
    }

    /// Ranked torrents for a release; empty when nothing usable was found.
    public func candidates(for release: Release) async -> [ReleaseMatching.Ranked] {
        if let cached = rankings[release.id] { return cached }
        if let running = searching[release.id] { return await running.value.ranked }
        let task = Task { await search(release) }
        searching[release.id] = task
        let found = await task.value
        searching[release.id] = nil
        if !found.ranked.isEmpty { rankings[release.id] = found.ranked } // nothing found: search again next time
        if found.ranked.isEmpty && found.conclusive { foundNone.insert(release.id) } else { foundNone.remove(release.id) }
        return found.ranked
    }

    /// Whether the release's last search found no torrent although most
    /// providers answered: false when it found some, was not made, or when
    /// providers timed out or failed (that "nothing" says little).
    public func foundNothing(for releaseId: String) -> Bool { foundNone.contains(releaseId) }

    /// A search's ranking; `conclusive`: most providers answered (empty or not).
    private struct Search: Sendable {
        let ranked: [ReleaseMatching.Ranked]
        let conclusive: Bool
    }

    /// Whether `track` has a source: a torrent of its release or of another
    /// release holding the song. Run ahead of time, it also leaves the release
    /// and its torrents cached for when the track comes up.
    public func hasSource(for track: Track) async throws -> Bool {
        let (release, _) = try await playableRelease(for: track)
        return !(await candidates(for: release)).isEmpty
    }

    private func search(_ release: Release) async -> Search {
        let queries = Self.queries(for: release)

        // Per provider and query: its results, nil when it failed or missed its deadline.
        let (found, answered) = await withTaskGroup(of: (Int, [TorrentCandidate]?).self) { group -> ([TorrentCandidate], Set<Int>) in
            for (n, provider) in providers.enumerated() {
                for q in queries {
                    group.addTask { [providerDeadline] in
                        (n, await Self.withDeadline(providerDeadline) { try await provider.search(q) })
                    }
                }
            }
            var all: [TorrentCandidate] = []
            var answered = Set<Int>()
            for await (n, list) in group {
                guard let list else { continue }
                answered.insert(n)
                all += list
            }
            return (all, answered)
        }
        return Search(ranked: ReleaseMatching.rank(Self.merge(found), for: release, preferences: preferences),
                      conclusive: Self.isConclusive(answered: answered.count, of: providers.count))
    }

    /// A search says "no torrent" only when most providers answered it.
    static func isConclusive(answered: Int, of providers: Int) -> Bool {
        providers > 0 && answered * 2 > providers
    }

    /// The provider searches made for a release, most specific first.
    ///
    /// Search engines AND every word, so a query is kept short: credited
    /// artist plus the first words of the title without edition noise,
    /// brackets, a "Composer:" prefix or catalog numbers. Also searched: the
    /// performer of a classical release (second credit), the accent-free
    /// spelling (apibay and Knaben match accents literally) and the artist
    /// alone (packs and differently titled releases; ranking sorts them out).
    static func queries(for release: Release) -> [String] {
        let names = release.artists.map(\.name).filter { !$0.isEmpty }
        let title = searchTitle(release.title, artists: names)
        var out: [String] = []
        func add(_ q: String) {
            let q = q.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !q.isEmpty, !out.contains(where: { $0.caseInsensitiveCompare(q) == .orderedSame }) else { return }
            out.append(q)
            let folded = q.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en"))
            if folded != q, !out.contains(folded) { out.append(folded) }
        }
        let isVarious = names.first.map { TextNormalizer.normalize($0).contains("various") } ?? true
        for artist in names.prefix(2) where !TextNormalizer.normalize(artist).contains("various") {
            add("\(artist) \(title)")
        }
        if isVarious { add(title) }
        if let artist = names.first, !isVarious {
            if release.kind == .single || release.kind == .ep {
                add("\(artist) discography") // singles mostly live in packs
            }
            add(artist)
        }
        return out
    }

    /// The title as searched: `TextNormalizer.matchingTitle` without
    /// brackets, at most five words.
    static func searchTitle(_ title: String, artists: [String]) -> String {
        let t = TextNormalizer.matchingTitle(title, artists: artists)
            .replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: " ", options: .regularExpression)
        let words = t.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" || $0 == "/" })
            .map(String.init)
            .filter { $0 != "-" && $0 != "&" }
        return words.prefix(5).joined(separator: " ")
    }

    /// One candidate per info-hash: the most seeders seen, the longest name
    /// (apibay and Knaben cut long names).
    static func merge(_ found: [TorrentCandidate]) -> [TorrentCandidate] {
        var order: [String] = []
        var byHash: [String: TorrentCandidate] = [:]
        for c in found {
            guard let prev = byHash[c.infoHash] else {
                byHash[c.infoHash] = c
                order.append(c.infoHash)
                continue
            }
            let name = c.name.count > prev.name.count ? c.name : prev.name
            let best = c.seeders > prev.seeders ? c : prev
            byHash[c.infoHash] = TorrentCandidate(
                name: name, infoHash: best.infoHash, size: max(c.size, prev.size),
                seeders: best.seeders, leechers: max(c.leechers, prev.leechers),
                fileCount: prev.fileCount ?? c.fileCount, provider: best.provider)
        }
        return order.compactMap { byHash[$0] }
    }

    /// Forgets a torrent that turned out not to hold the release (or is dead).
    public func discard(_ infoHash: String, for releaseId: String) {
        rankings[releaseId]?.removeAll { $0.candidate.infoHash == infoHash }
    }

    static func withDeadline<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> T) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { try? await work() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
