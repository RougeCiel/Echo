import Foundation

/// The torrent each track last played from, with the release and track as that
/// release lists them: a track played again starts from its torrent (often in
/// the stream cache, so from disk) without searching the catalog and the
/// providers first. Most recent first, capped.
public struct PlayedSources: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let trackId: String
        public let release: Release
        public let listed: Track
        public let candidate: TorrentCandidate
    }

    public static let limit = 1500

    public private(set) var entries: [Entry] = []

    public init(entries: [Entry] = []) { self.entries = entries }

    public func entry(for trackId: String) -> Entry? { entries.first { $0.trackId == trackId } }

    /// The torrent a release played from last, by any of its tracks.
    public func candidate(forRelease releaseId: String) -> TorrentCandidate? {
        entries.first { $0.release.id == releaseId }?.candidate
    }

    public mutating func record(trackId: String, release: Release, listed: Track, candidate: TorrentCandidate) {
        entries.removeAll { $0.trackId == trackId }
        entries.insert(Entry(trackId: trackId, release: release, listed: listed, candidate: candidate), at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
    }

    /// A torrent that turned out not to hold the release's track.
    public mutating func forget(infoHash: String, releaseId: String) {
        entries.removeAll { $0.candidate.infoHash == infoHash.uppercased() && $0.release.id == releaseId }
    }
}
