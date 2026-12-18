import Foundation

/// While a track loads from torrents with a YouTube stream ready: when to give up on the torrents.
/// Three rules: no torrent sent its metadata `noMetadataGrace` after the load
/// started; metadata in, but only a trickle downloads (under `usefulSpeed`) and
/// buffering does not move for `stuckGrace`; still loading `loadCap` after the start, whatever the state.
/// Pure logic, one call per second from the player.
public struct SourceArbitration: Sendable, Equatable {
    public enum Decision: Sendable, Equatable { case wait, useYouTube }

    /// No torrent has sent its metadata this long after the load started.
    public static let noMetadataGrace: TimeInterval = 20
    /// Metadata in, but under `usefulSpeed` and no buffering progress for this long.
    public static let stuckGrace: TimeInterval = 15
    /// Bytes/s under which a torrent only trickles: not even a 320 kbit/s MP3
    /// keeps up, so it counts as stuck.
    public static let usefulSpeed = 40_000
    /// Still loading this long after the load started, whatever the state.
    public static let loadCap: TimeInterval = 45

    private var startedAt: TimeInterval?
    /// Since when nothing moves (metadata in).
    private var stuckSince: TimeInterval?
    /// The highest buffering progress seen.
    private var buffered: Double = 0

    public init() {}

    /// A track starts loading.
    public mutating func reset(now: TimeInterval) {
        startedAt = now
        stuckSince = nil
        buffered = 0
    }

    /// Called every second while the track loads (phase findingSources/connecting/buffering).
    /// `now`: a monotonic clock in seconds.
    public mutating func tick(now: TimeInterval, hasMetadata: Bool, downloadSpeed: Int, bufferingProgress: Double) -> Decision {
        let start = startedAt ?? now
        startedAt = start
        if now - start >= Self.loadCap { return .useYouTube }
        guard hasMetadata else {
            stuckSince = nil
            return now - start >= Self.noMetadataGrace ? .useYouTube : .wait
        }
        if downloadSpeed >= Self.usefulSpeed || bufferingProgress > buffered {
            buffered = max(buffered, bufferingProgress)
            stuckSince = nil
            return .wait
        }
        let since = stuckSince ?? now
        stuckSince = since
        return now - since >= Self.stuckGrace ? .useYouTube : .wait
    }
}
