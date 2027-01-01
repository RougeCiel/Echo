import Foundation
import Network

/// The local network's side of the synchronisation: each device announces
/// itself over Bonjour with its code's tag, finds the others of the same
/// code, and the two swap their sealed snapshots over one connection. No
/// server, no account: they only need to be on the same network.
@MainActor
final class NearbySync {
    struct Peer: Equatable {
        let id: String
        let name: String
        let endpoint: NWEndpoint
    }

    static let serviceType = "_echosync._tcp"

    private(set) var peers: [String: Peer] = [:]
    var onPeersChanged: (() -> Void)?
    /// A device showed up, and the snapshots were swapped.
    var onMeeting: (() -> Void)?
    /// This device's sealed snapshot, to send.
    var payload: (() -> Data?)?
    /// The answer to what a peer sent when it is no snapshot, nil when it is one.
    var answer: ((Data) async -> Data?)?
    /// A peer's sealed snapshot.
    var onReceive: ((Data) -> Void)?

    private var listener: NWListener?
    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "echo.sync.nearby")
    private var tag = ""
    private var deviceId = ""

    var isRunning: Bool { listener != nil }

    func start(tag: String, deviceId: String, name: String) {
        stop()
        self.tag = tag
        self.deviceId = deviceId
        do {
            let listener = try NWListener(using: .tcp)
            listener.service = NWListener.Service(name: deviceId, type: Self.serviceType, domain: nil,
                                                  txtRecord: NWTXTRecord(["g": tag, "n": name]))
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.serve(connection) }
            }
            listener.stateUpdateHandler = { [weak self] state in
                if case .failed = state { Task { @MainActor in self?.restartSoon(name: name) } }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            return
        }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { result -> Peer? in
                guard case .service(let id, _, _, _) = result.endpoint,
                      case .bonjour(let txt) = result.metadata, txt["g"] == tag else { return nil }
                return Peer(id: id, name: txt["n"] ?? "Appareil", endpoint: result.endpoint)
            }
            Task { @MainActor in self?.update(found) }
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    func stop() {
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        if !peers.isEmpty {
            peers = [:]
            onPeersChanged?()
        }
    }

    private func restartSoon(name: String) {
        let tag = tag, id = deviceId
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, self.listener != nil, self.tag == tag else { return }
            self.start(tag: tag, deviceId: id, name: name)
        }
    }

    private func update(_ found: [Peer]) {
        var next: [String: Peer] = [:]
        for peer in found where peer.id != deviceId { next[peer.id] = peer }
        guard next != peers else { return }
        let appeared = next.keys.contains { peers[$0] == nil }
        peers = next
        onPeersChanged?()
        // A device just showed up: swap at once.
        if appeared {
            Task {
                await exchangeWithAll()
                onMeeting?()
            }
        }
    }

    // MARK: Exchanges

    /// Sends this device's snapshot to every peer and takes theirs back.
    @discardableResult
    func exchangeWithAll() async -> Int {
        var done = 0
        for peer in Array(peers.values) where await exchange(with: peer) { done += 1 }
        return done
    }

    func exchange(with peer: Peer) async -> Bool {
        guard let data = payload?(), let received = await ask(peer, data) else { return false }
        onReceive?(received)
        return true
    }

    /// Sends `data` to a peer and returns what it sends back.
    func ask(_ peer: Peer, _ data: Data) async -> Data? {
        let connection = NWConnection(to: peer.endpoint, using: .tcp)
        let received: Data? = await withCheckedContinuation { continuation in
            let once = Once(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    Self.send(data, on: connection) { sent in
                        guard sent else { return once.resume(nil) }
                        Self.receive(on: connection) { once.resume($0) }
                    }
                case .failed, .cancelled:
                    once.resume(nil)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            // Still announced, but gone: a device on the same network answers at once.
            queue.asyncAfter(deadline: .now() + 5) { if connection.state != .ready { once.resume(nil) } }
            queue.asyncAfter(deadline: .now() + 20) { once.resume(nil) }
        }
        connection.cancel()
        return received
    }

    /// A peer's connection: its snapshot in, this device's out; or what it asks for.
    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 20) { connection.cancel() }
        Self.receive(on: connection) { [weak self] data in
            guard let data else { return connection.cancel() }
            Task { @MainActor in
                guard let self else { return connection.cancel() }
                if let reply = await self.answer?(data) {
                    return Self.send(reply, on: connection) { _ in connection.cancel() }
                }
                guard let reply = self.payload?() else { return connection.cancel() }
                Self.send(reply, on: connection) { _ in connection.cancel() }
                self.onReceive?(data)
            }
        }
    }

    // MARK: Framing

    /// Larger than any library: past this, the frame is not a snapshot.
    private nonisolated static let maxFrame = 64 << 20

    private nonisolated static func send(_ data: Data, on connection: NWConnection, done: @escaping (Bool) -> Void) {
        let n = UInt32(data.count)
        let header = Data([UInt8(n >> 24), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)])
        connection.send(content: header + data, completion: .contentProcessed { done($0 == nil) })
    }

    private nonisolated static func receive(on connection: NWConnection, done: @escaping (Data?) -> Void) {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { header, _, _, error in
            guard error == nil, let header, header.count == 4 else { return done(nil) }
            let bytes = [UInt8](header)
            let length = Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
            guard length > 0, length <= maxFrame else { return done(nil) }
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { body, _, _, error in
                done(error == nil && body?.count == length ? body : nil)
            }
        }
    }
}

/// Resumes a continuation once, whichever callback comes first.
private final class Once<T>: @unchecked Sendable {
    private var continuation: CheckedContinuation<T, Never>?
    private let lock = NSLock()

    init(_ continuation: CheckedContinuation<T, Never>) { self.continuation = continuation }

    func resume(_ value: T) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}
