import Foundation

/// When the player turns a track's YouTube stream into a local file (the app's
/// `YouTubeAudioFiles`), and how much room those files get. Pure logic.
///
/// A file is built only once YouTube is likely to play: the torrent search
/// ended without a torrent, the track has been loading `prepareAfter` seconds
/// (before `SourceArbitration` gives up on its torrents), or a source failed
/// mid-track. Torrents that work cost no YouTube download.
public enum YouTubeFilePolicy {
    /// Loading this long without playing: the file is built ahead, so it is
    /// ready if the arbitration picks YouTube (15 s at the earliest).
    public static let prepareAfter: TimeInterval = 6
    /// YouTube picked and its file not ready yet: how long to wait for it
    /// before streaming the HLS instead (a build takes 0.5 to 5 s).
    public static let fileWait: TimeInterval = 6
    /// The share of the stream cache's quota YouTube files may take.
    public static let cacheShare: Int64 = 10

    /// Whether to build the loading track's file now.
    public static func shouldPrepare(loadingFor seconds: TimeInterval, streamFound: Bool) -> Bool {
        streamFound && seconds >= prepareAfter
    }

    /// The YouTube files' byte limit for a stream cache quota: a tenth of it
    /// (51 MB for 512 MB, about 10 tracks; 205 MB for 2 GB, about 40).
    public static func cacheLimit(quota: Int64) -> Int64 { max(0, quota) / cacheShare }

    /// The torrents' part of the quota: what the YouTube files leave, so that
    /// both together stay within it.
    public static func torrentQuota(quota: Int64, youtubeBytes: Int64) -> Int64 { max(0, quota - max(0, youtubeBytes)) }

    /// The track's torrent search ended with `error`: true when no torrent at
    /// all was found (no release, or none with a torrent while most providers
    /// answered: `conclusive`, `SourceResolver.foundNothing(for:)`), false when
    /// torrents were found but none played (`raced`: stalled, dead, without the
    /// song), when the providers timed out or failed, or when the search itself
    /// failed (the network).
    public static func foundNoTorrent(raced: Bool, error: Error, conclusive: Bool) -> Bool {
        guard !raced, let error = error as? SourceError else { return false }
        if case .noRelease = error { return true }
        return conclusive
    }

    /// A video whose file failed to build streams its HLS instead, without a new
    /// build, for this long (the network, a server error, an export interrupted
    /// in the background: likely fine a little later).
    public static let failedFileMemory: TimeInterval = 10 * 60

    /// Whether to build again the file of a video whose build failed at `failedAt`.
    public static func mayRetryFile(failedAt: Date?, now: Date = Date()) -> Bool {
        guard let failedAt else { return true }
        return now.timeIntervalSince(failedAt) >= failedFileMemory
    }
}

/// Tracks no torrent had, last time they were searched (most providers
/// answering, `YouTubeFilePolicy.foundNoTorrent`), nor a direct source that
/// played, and the YouTube video that played instead: played again, they start from that
/// video's file when it is still cached, without the search. An entry lasts
/// `lifetime` from that search (a torrent may appear since), then the track is
/// searched again; a torrent playing it removes it. Most recent first, capped.
public struct YouTubeOnlyTracks: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let trackId: String
        public let videoId: String
        /// The video's title and codec label, shown as the source.
        public let title: String
        public let codec: String
        /// When the search found no torrent.
        public let searched: Date

        public init(trackId: String, videoId: String, title: String, codec: String, searched: Date) {
            self.trackId = trackId
            self.videoId = videoId
            self.title = title
            self.codec = codec
            self.searched = searched
        }
    }

    /// A week: then the torrents are searched again (an index down that day, a
    /// torrent posted since).
    public static let lifetime: TimeInterval = 7 * 24 * 3600
    public static let limit = 1000

    public private(set) var entries: [Entry] = []

    public init(entries: [Entry] = []) { self.entries = entries }

    /// The track's entry, unless older than `lifetime`.
    public func entry(for trackId: String, now: Date = Date()) -> Entry? {
        guard let entry = entries.first(where: { $0.trackId == trackId }),
              now.timeIntervalSince(entry.searched) < Self.lifetime else { return nil }
        return entry
    }

    /// A search just found no torrent for the track; `videoId` played instead.
    public mutating func record(trackId: String, videoId: String, title: String, codec: String, now: Date = Date()) {
        entries.removeAll { $0.trackId == trackId }
        entries.insert(Entry(trackId: trackId, videoId: videoId, title: title, codec: codec, searched: now), at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
    }

    /// A torrent played the track. Returns whether it had an entry.
    @discardableResult
    public mutating func forget(trackId: String) -> Bool {
        let before = entries.count
        entries.removeAll { $0.trackId == trackId }
        return entries.count != before
    }
}
