import Foundation
import MonochromeKit
import Network
import Observation
import PopcornTorrent

/// What the torrent session gives back while it plays: nothing unless the user
/// turns sharing on, then under a rate limit, nothing on cellular (unless
/// allowed) or in Low Data Mode. Watches the network and applies
/// `UploadPolicy` to the whole session.
@MainActor
@Observable
final class UploadControl {
    static let shared = UploadControl()

    private static let sharesKey = "uploads.shares"
    private static let rateKey = "uploads.rateLimitKiB"
    private static let expensiveKey = "uploads.allowOnExpensive"

    /// Whether anything is sent to other peers at all.
    var shares: Bool {
        didSet { UserDefaults.standard.set(shares, forKey: Self.sharesKey); apply() }
    }

    /// KiB/s, 0 for none.
    var rateLimitKiB: Int {
        didSet { UserDefaults.standard.set(rateLimitKiB, forKey: Self.rateKey); apply() }
    }

    /// Also upload on cellular and hotspots marked as expensive.
    var allowOnExpensive: Bool {
        didSet { UserDefaults.standard.set(allowOnExpensive, forKey: Self.expensiveKey); apply() }
    }

    private(set) var network = UploadPolicy.Network(isExpensive: false, isConstrained: false)
    private(set) var decision: UploadPolicy.Decision?

    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        let defaults = UserDefaults.standard
        shares = defaults.object(forKey: Self.sharesKey) as? Bool ?? UploadPolicy.sharesByDefault
        rateLimitKiB = defaults.object(forKey: Self.rateKey) as? Int ?? UploadPolicy.defaultRateLimitKiB
        allowOnExpensive = defaults.bool(forKey: Self.expensiveKey)
    }

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            let network = UploadPolicy.Network(isExpensive: path.isExpensive, isConstrained: path.isConstrained)
            Task { @MainActor in
                guard let self, self.network != network || self.decision == nil else { return }
                self.network = network
                self.apply()
            }
        }
        monitor.start(queue: DispatchQueue(label: "Monochrome.UploadControl"))
        apply()
    }

    private func apply() {
        let decision = UploadPolicy.decide(network: network, shares: shares, allowOnExpensive: allowOnExpensive, rateLimitKiB: rateLimitKiB)
        self.decision = decision
        guard let session = PTTorrentsSession.shared() else { return }
        session.uploadRateLimit = Int32(decision.rateLimit)
        session.uploadsAllowed = decision.uploadsAllowed
        // No port opened on the router, no torrent announced to the local network (UPnP,
        // NAT-PMP, LSD): PopcornTorrent leaves them on for tvOS and macOS by default.
        session.localNetworkDiscoveryAllowed = false
        // A paused player suspended in the background gets working sockets back when a play
        // from the lock screen wakes it.
        session.reopensNetworkAfterSuspension = true
    }
}
