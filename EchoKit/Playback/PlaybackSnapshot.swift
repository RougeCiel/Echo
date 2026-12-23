import Foundation

/// The play queue as it stood, kept between launches: it comes back paused
/// where it was after the app was quit or killed. Tracks' metadata only:
/// their sources are found again on the first Play, and nothing that expires
/// (stream URLs, the torrent's local server, cached files) is kept.
public struct PlaybackSnapshot: Codable, Equatable, Sendable {
    public static let currentFormat = 1
    /// Tracks already played kept before the current one ("previous" goes back to them).
    public static let historyKept = 50
    /// The most tracks kept in all; the current one always is.
    public static let maxTracks = 1000
    /// Closer than this to its end, the track is over: the next one is kept, from its start.
    public static let endMargin: TimeInterval = 5

    /// The artist a radio grows around.
    public struct Radio: Codable, Equatable, Sendable {
        public var name: String
        public var artistId: String

        public init(name: String, artistId: String) {
            self.name = name
            self.artistId = artistId
        }
    }

    public var format: Int
    public var queue: [Track]
    public var index: Int
    /// Seconds into the current track (a CUE track's own time, not its file's).
    public var position: TimeInterval
    /// Its last known length, for the scrub bar before it loads; 0: unknown.
    public var duration: TimeInterval
    public var isShuffled: Bool
    /// The order shuffle goes back to; empty when not shuffled.
    public var originalQueue: [Track]
    /// The tracks autoplay appended (sorted ids).
    public var autoplayIds: [String]
    public var radio: Radio?
    public var savedAt: Date

    /// The player's state to keep; nil when nothing is to come back (an empty
    /// queue, no current track). `pendingResume`: where the current track
    /// restarts once its new source loads (`elapsed` is 0 meanwhile).
    public static func make(queue: [Track], index: Int?, elapsed: TimeInterval, duration: TimeInterval,
                            pendingResume: (trackId: String, offset: TimeInterval)?,
                            isShuffled: Bool, originalQueue: [Track], autoplayIds: Set<String>,
                            radio: Radio?, now: Date = Date()) -> PlaybackSnapshot? {
        guard let index, queue.indices.contains(index) else { return nil }
        var position = pendingResume.flatMap { $0.trackId == queue[index].id ? $0.offset : nil } ?? elapsed
        var length = duration.isFinite ? max(0, duration) : 0
        position = position.isFinite ? max(0, position) : 0
        if length > 0 { position = min(position, length) }
        var current = index
        if length > 0, position > 0, length - position < endMargin {
            // Nothing left to hear: the next track, else this one again.
            if queue.indices.contains(index + 1) {
                current = index + 1
                length = queue[current].duration
            }
            position = 0
        }
        let drop = max(0, current - historyKept)
        let kept = Array(queue[drop...].prefix(maxTracks))
        let ids = Set(kept.map(\.id))
        return PlaybackSnapshot(
            format: currentFormat, queue: kept, index: current - drop, position: position, duration: length,
            isShuffled: isShuffled,
            originalQueue: isShuffled ? QueueEdit.trimmed(originalQueue, toMatch: kept) { $0.id } : [],
            autoplayIds: autoplayIds.filter(ids.contains).sorted(), radio: radio, savedAt: now)
    }

    /// nil for damaged data, another format, or a current track out of the queue.
    public static func decode(_ data: Data) -> PlaybackSnapshot? {
        guard let snapshot = try? JSONDecoder().decode(PlaybackSnapshot.self, from: data),
              snapshot.format == currentFormat, snapshot.queue.indices.contains(snapshot.index) else { return nil }
        return snapshot
    }

    public func encoded() throws -> Data { try JSONEncoder().encode(self) }
}
