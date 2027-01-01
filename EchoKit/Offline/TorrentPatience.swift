import Foundation

/// How long a download stays with torrents when Bandcamp or YouTube could
/// give the same tracks within seconds. A torrent that comes quickly is
/// kept, for its quality; the others are left, and tried again without
/// hurry only for what the other sources lack.
public struct TorrentPatience: Sendable {
    /// For the torrent to say what it holds.
    public static let metadata: TimeInterval = 12
    /// Speed is judged over this long.
    public static let window: TimeInterval = 15
    /// Longest wait for the rest of the files, at the speed of the last window.
    public static let remaining: TimeInterval = 120
    /// Lost on torrents that did not come, before another is tried.
    public static let lost: TimeInterval = 25

    private var from: (time: TimeInterval, received: Int64)?

    public init() {}

    /// Called as the files come (`received` so far, `left` to come): whether to go elsewhere.
    public mutating func isOver(at time: TimeInterval, received: Int64, left: Int64) -> Bool {
        guard let start = from else {
            from = (time, received)
            return false
        }
        guard time - start.time >= Self.window else { return false }
        from = (time, received)
        let speed = Double(received - start.received) / (time - start.time)
        return left > 0 && Double(left) > speed * Self.remaining
    }
}
