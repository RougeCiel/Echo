import Foundation
import Network
import Observation

/// The public IP addresses the internet sees for this device — the ones other
/// peers see while a torrent plays or downloads — and the network that owns
/// the IPv4 one, to tell at a glance whether a VPN is on. Fetched again when
/// the network changes (a VPN connecting or dropping changes the path).
@MainActor
@Observable
final class PublicAddress {
    static let shared = PublicAddress()

    struct Info: Equatable {
        var ipv4: String?
        var ipv6: String?
        /// The network operator ("AS9009 M247 Europe SRL", "AS3215 Orange SA"…).
        var organization: String?
        var place: String?
    }

    enum State: Equatable {
        case idle, loading, loaded(Info), failed
    }

    private(set) var state: State = .idle
    private(set) var checkedAt: Date?

    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var lastPath: String?

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let key = path.availableInterfaces.map(\.name).joined(separator: ",") + "|\(path.status)"
            Task { @MainActor in
                guard let self, self.lastPath != key else { return }
                let first = self.lastPath == nil
                self.lastPath = key
                // Refresh only once someone has looked: no request at launch.
                if !first, self.state != .idle { self.refresh() }
            }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    func refresh() {
        task?.cancel()
        state = .loading
        task = Task { [weak self] in
            // Let a VPN that just came up settle its routes.
            try? await Task.sleep(nanoseconds: 300_000_000)
            async let v4 = Self.fetchIPv4()
            async let v6 = Self.fetchText("https://api6.ipify.org")
            let (info4, ip6) = await (v4, v6)
            guard !Task.isCancelled, let self else { return }
            if info4 == nil, ip6 == nil {
                self.state = .failed
            } else {
                var info = info4 ?? Info()
                info.ipv6 = ip6
                self.state = .loaded(info)
            }
            self.checkedAt = Date()
        }
    }

    private nonisolated static var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: config)
    }

    private nonisolated static func fetchIPv4() async -> Info? {
        struct Response: Decodable {
            let ip: String?
            let org: String?
            let city: String?
            let country: String?
        }
        if let url = URL(string: "https://ipinfo.io/json"),
           let (data, response) = try? await session.data(from: url),
           (response as? HTTPURLResponse)?.statusCode == 200,
           let r = try? JSONDecoder().decode(Response.self, from: data), let ip = r.ip {
            let place = [r.city, r.country].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
            return Info(ipv4: ip, organization: r.org, place: place.isEmpty ? nil : place)
        }
        // ipinfo refused (rate limit): the bare address.
        return await fetchText("https://api.ipify.org").map { Info(ipv4: $0) }
    }

    private nonisolated static func fetchText(_ string: String) async -> String? {
        guard let url = URL(string: string),
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text.count < 64 else { return nil }
        return text
    }
}
