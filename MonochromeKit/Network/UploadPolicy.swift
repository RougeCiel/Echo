import Foundation

/// What the torrent session may upload while it plays, given the user's choice
/// and the network.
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

    /// 32 KiB/s, the smallest choice, once the user turns sharing on.
    public static let defaultRateLimitKiB = 32

    /// Sharing is off until the user turns it on: every piece sent to a peer is
    /// content made available, from the user's IP address. Seeds still serve a
    /// peer that sends nothing back; only other downloaders choke it.
    public static let sharesByDefault = false

    public static func decide(network: Network, shares: Bool, allowOnExpensive: Bool, rateLimitKiB: Int) -> Decision {
        let allowed = shares && !network.isConstrained && (!network.isExpensive || allowOnExpensive)
        return Decision(uploadsAllowed: allowed, rateLimit: max(0, rateLimitKiB) * 1024)
    }
}
