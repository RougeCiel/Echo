import Foundation

/// What to do when playback stops moving while it should play: AVPlayer waits
/// on the local server, which waits for pieces. Usually the data comes and
/// AVPlayer resumes alone; a request AVPlayer gave up on (an item failed, or
/// stuck waiting) is reopened at the same position. Pure logic, one call per
/// second from the player.
public struct StallPolicy: Sendable {
    public enum Action: Equatable, Sendable {
        case none
        /// A new item at the same position (a new HTTP request).
        case reopen
        /// Give up on this source.
        case fail
    }

    /// Seconds stuck before a reopen.
    public var stallThreshold: TimeInterval = 12
    /// Reopens allowed per minute; beyond, the source is given up on.
    public var maxReopensPerMinute = 2

    private var stalledSince: TimeInterval?
    private var reopens: [TimeInterval] = []

    public init() {}

    /// `now`: a monotonic clock in seconds. `waiting`: the player should play
    /// and does not move. `failed`: the item failed. `downloading`: bytes come
    /// in (a slow swarm is waited for longer: three thresholds).
    public mutating func tick(now: TimeInterval, waiting: Bool, failed: Bool, downloading: Bool) -> Action {
        reopens.removeAll { now - $0 >= 60 }
        guard waiting || failed else { stalledSince = nil; return .none }
        let since = stalledSince ?? now
        stalledSince = since
        let threshold = downloading ? stallThreshold * 3 : stallThreshold
        guard failed || now - since >= threshold else { return .none }
        guard reopens.count < maxReopensPerMinute else { return .fail }
        reopens.append(now)
        stalledSince = nil
        return .reopen
    }

    /// A new track: nothing carried over.
    public mutating func reset() {
        stalledSince = nil
        reopens = []
    }
}
