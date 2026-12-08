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
    private let catalog: CatalogClient
    private var rankings: [String: [ReleaseMatching.Ranked]] = [:]
    private var releases: [String: Release] = [:]
    public var preferences = ReleaseMatching.Preferences()
    public let providerDeadline: TimeInterval

    public init(providers: [MusicTorrentProvider] = [ApibayProvider()],
                catalog: CatalogClient = .shared,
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

    /// Ranked torrents for a release; empty when nothing usable was found.
    public func candidates(for release: Release) async -> [ReleaseMatching.Ranked] {
        if let cached = rankings[release.id] { return cached }
        let artist = release.artists.first?.name ?? ""
        let title = TextNormalizer.strippingEditionNoise(release.title)
        var queries = ["\(artist) \(title)"]
        if release.kind == .single || release.kind == .ep {
            queries.append("\(artist) discography") // singles mostly live in packs
        }

        let found = await withTaskGroup(of: [TorrentCandidate].self) { group -> [TorrentCandidate] in
            for provider in providers {
                for q in queries {
                    group.addTask { [providerDeadline] in
                        await Self.withDeadline(providerDeadline) { try await provider.search(q) } ?? []
                    }
                }
            }
            var all: [TorrentCandidate] = []
            for await list in group { all += list }
            return all
        }
        let ranked = ReleaseMatching.rank(found, for: release, preferences: preferences)
        rankings[release.id] = ranked
        return ranked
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
