import Foundation
import MonochromeKit
import Network
import Observation
import PopcornTorrent

/// What the torrent session gives back while it plays: under a rate limit,
/// nothing on cellular (unless allowed) or in Low Data Mode. Watches the
/// network and applies `UploadPolicy` to the whole session.
@MainActor
@Observable
final class UploadControl {
    static let shared = UploadControl()

    private static let rateKey = "uploads.rateLimitKiB"
    private static let expensiveKey = "uploads.allowOnExpensive"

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
        let decision = UploadPolicy.decide(network: network, allowOnExpensive: allowOnExpensive, rateLimitKiB: rateLimitKiB)
        self.decision = decision
        guard let session = PTTorrentsSession.shared() else { return }
        session.uploadRateLimit = Int32(decision.rateLimit)
        session.uploadsAllowed = decision.uploadsAllowed
    }
}
