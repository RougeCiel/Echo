import Foundation

/// What the torrent session may upload while it plays, given the network.
/// Pure logic; the app watches the network (`UploadControl`) and applies it.
public enum UploadPolicy {
    public struct Network: Hashable, Sendable {
        /// Cellular, or a hotspot the system marks as expensive.
        public var isExpensive: Bool
        /// Low Data Mode.
        public var isConstrained: Bool

        public init(isExpensive: Bool, isConstrained: Bool) {
            self.isExpensive = isExpensive
            self.isConstrained = isConstrained
        }
    }

    public struct Decision: Hashable, Sendable {
        public let uploadsAllowed: Bool
        /// Bytes per second, 0 for none.
        public let rateLimit: Int
    }

    /// The rate limit choices offered in the settings, in KiB/s; 0 for none.
    /// Never under 16 KiB/s: the limit counts the requests a stream sends too.
    public static let rateLimitChoices: [Int] = [32, 64, 128, 256, 512, 0]

    /// 128 KiB/s: enough to give back to the swarm, never in the way of a
    /// stream (a FLAC needs about 120 KiB/s down).
    public static let defaultRateLimitKiB = 128

    public static func decide(network: Network, allowOnExpensive: Bool, rateLimitKiB: Int) -> Decision {
        let allowed = !network.isConstrained && (!network.isExpensive || allowOnExpensive)
        return Decision(uploadsAllowed: allowed, rateLimit: max(0, rateLimitKiB) * 1024)
    }
}
