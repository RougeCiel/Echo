import Foundation

/// What the stream cache keeps: one folder per torrent (named by its info-hash),
/// least recently played first out once the quota is exceeded. Pure logic; the
/// app does the file work (`StreamCache`).
public enum StreamCachePolicy {
    public struct Entry: Hashable, Sendable {
        public let infoHash: String
        public let bytes: Int64
        public let lastUsed: Date

        public init(infoHash: String, bytes: Int64, lastUsed: Date) {
            self.infoHash = infoHash.uppercased()
            self.bytes = bytes
            self.lastUsed = lastUsed
        }
    }

    /// The quota choices offered in the settings, in bytes.
    public static let quotaChoices: [Int64] = [512, 1024, 2048, 5120, 10240, 20480].map { Int64($0) * 1_048_576 }

    /// The default quota of a platform: room for a few dozen albums on a
    /// phone, more on a Mac, little on an Apple TV (its storage is a cache).
    public static func defaultQuota(isMac: Bool, isTV: Bool) -> Int64 {
        if isTV { return 1024 * 1_048_576 }
        if isMac { return 10240 * 1_048_576 }
        return 2048 * 1_048_576
    }

    /// The torrents to delete so that the cache fits in `quota`: least recently
    /// used first, never one `inUse` (playing or prepared), even if the cache
    /// stays over quota because of them.
    public static func evictions(entries: [Entry], quota: Int64, inUse: Set<String>) -> [String] {
        let busy = Set(inUse.map { $0.uppercased() })
        var total = entries.reduce(Int64(0)) { $0 + $1.bytes }
        guard total > quota else { return [] }
        var out: [String] = []
        for entry in entries.sorted(by: { $0.lastUsed < $1.lastUsed }) where !busy.contains(entry.infoHash) {
            guard total > quota else { break }
            out.append(entry.infoHash)
            total -= entry.bytes
        }
        return out
    }
}
