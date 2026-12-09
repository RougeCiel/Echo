import Foundation

/// When a stream does not keep up (it keeps waiting for data while the swarm
/// delivers less than the file's bitrate), a lighter torrent of the same release
/// plays instead, from the same position. Pure logic, one call per second.
public struct QualityFallback: Sendable {
    public enum Action: Equatable, Sendable { case none, lighter }

    /// Seconds spent waiting, within `window`, before switching.
    public var waitedThreshold: TimeInterval = 15
    public var window: TimeInterval = 90

    private var waits: [TimeInterval] = []
    private var switched = false

    public init() {}

    /// `waiting`: playback should move and does not (after it started).
    /// `speed`: bytes per second coming in; `bitrate`: the file's, bytes per
    /// second (nil: unknown, the wait alone decides).
    public mutating func tick(now: TimeInterval, waiting: Bool, speed: Int, bitrate: Double?) -> Action {
        waits.removeAll { now - $0 >= window }
        guard !switched, waiting else { return .none }
        waits.append(now)
        guard Double(waits.count) >= waitedThreshold else { return .none }
        if let bitrate, Double(speed) >= bitrate { return .none }
        switched = true
        return .lighter
    }

    /// A new track (or the lighter source playing): nothing carried over.
    public mutating func reset() {
        waits = []
        switched = false
    }

    /// Bytes per second of a release's torrent, from its size and the
    /// release's length; nil for a pack or an unknown length.
    public static func bitrate(of candidate: TorrentCandidate, release: Release) -> Double? {
        let length = release.tracks.reduce(0) { $0 + $1.duration }
        guard length > 0, candidate.size > 0, !ReleaseNameParser.parse(candidate.name).isCollection else { return nil }
        return Double(candidate.size) / length
    }

    /// A torrent of the release at most 60 % of the current one's bitrate, the
    /// best seeded; nil when none.
    public static func lighter(than current: TorrentCandidate, among candidates: [TorrentCandidate], release: Release) -> TorrentCandidate? {
        guard let rate = bitrate(of: current, release: release) else { return nil }
        return candidates
            .filter { $0.infoHash != current.infoHash && $0.seeders > 0 }
            .filter { bitrate(of: $0, release: release).map { $0 <= 0.6 * rate } ?? false }
            .max { $0.seeders < $1.seeders }
    }
}
