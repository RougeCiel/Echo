import Foundation
import EchoKit
import Observation

/// Reports what is played to the listener's scrobbling accounts: ListenBrainz
/// (or a Maloja server, same API), Last.fm and Libre.fm. Listens wait in a
/// queue on disk until they are sent.
@MainActor @Observable
final class ScrobbleCenter {
    static let shared = ScrobbleCenter()

    enum Kind: String, CaseIterable, Identifiable {
        case listenBrainz = "listenbrainz", lastFM = "lastfm", libreFM = "librefm"
        var id: String { rawValue }
        var name: String {
            switch self {
            case .listenBrainz: return "ListenBrainz"
            case .lastFM: return "Last.fm"
            case .libreFM: return "Libre.fm"
            }
        }
    }

    /// Signed-in user name per account; absent when signed out.
    private(set) var users: [Kind: String] = [:]
    /// The last problem per account (refused login, network).
    private(set) var problems: [Kind: String] = [:]
    private(set) var queue: ScrobbleQueue
    /// ListenBrainz's API root; another address for a Maloja server.
    private(set) var listenBrainzURL: String
    var lastFMKey: String { SecretStore.get("scrobble.lastfm.apiKey") ?? "" }
    var lastFMSecret: String { SecretStore.get("scrobble.lastfm.secret") ?? "" }

    @ObservationIgnored private var tracker = ListenTracker()
    @ObservationIgnored private var flushing = false
    @ObservationIgnored private let queueURL: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("Monochrome", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("scrobble-queue.json")
    }()

    /// Libre.fm takes any key: this one names the app.
    private static let libreFMKey = "echo-apple-music-player-00000000"

    private init() {
        queue = ScrobbleQueue.load(from: queueURL)
        listenBrainzURL = UserDefaults.standard.string(forKey: "scrobble.listenbrainz.url") ?? ""
        for kind in Kind.allCases {
            if let name = UserDefaults.standard.string(forKey: "scrobble.\(kind.rawValue).user"),
               SecretStore.get(secretKey(kind)) != nil {
                users[kind] = name
            }
        }
    }

    var isActive: Bool { !users.isEmpty }

    // MARK: Playback

    func trackStarted(_ track: Track) {
        // A DJ set is not a song of its channel (« Boiler Room »): not reported.
        guard !track.isDJSet else { tracker.stop(); return }
        let scrobble = Scrobble(track: track, startedAt: Date())
        tracker.start(scrobble)
        guard isActive else { return }
        let services = services()
        Task.detached { for s in services { try? await s.nowPlaying(scrobble) } }
    }

    /// Heard time while playing (seeks excluded by the caller).
    func heard(_ seconds: TimeInterval) {
        guard let scrobble = tracker.heard(seconds), isActive else { return }
        queue.add(scrobble, for: users.keys.map(\.rawValue))
        save()
        flush()
    }

    /// Sends what waits, account by account.
    func flush() {
        guard !flushing, isActive else { return }
        flushing = true
        Task {
            defer { flushing = false }
            for service in services() {
                guard let kind = Kind(rawValue: service.id) else { continue }
                while let batch = queue.pending[service.id]?.prefix(50), !batch.isEmpty {
                    do {
                        try await service.submit(Array(batch))
                        queue.remove(first: batch.count, for: service.id)
                        problems[kind] = nil
                        save()
                    } catch {
                        problems[kind] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                        break
                    }
                }
            }
        }
    }

    private func services() -> [ScrobbleService] {
        users.keys.compactMap { kind -> ScrobbleService? in
            guard let secret = SecretStore.get(secretKey(kind)) else { return nil }
            switch kind {
            case .listenBrainz:
                return ListenBrainzService(base: listenBrainzBase, token: secret, id: kind.rawValue)
            case .lastFM:
                return LastFMService(root: LastFMService.lastFM, apiKey: lastFMKey, secret: lastFMSecret, sessionKey: secret, id: kind.rawValue)
            case .libreFM:
                return LastFMService(root: LastFMService.libreFM, apiKey: Self.libreFMKey, secret: Self.libreFMKey, sessionKey: secret, id: kind.rawValue)
            }
        }
    }

    private var listenBrainzBase: URL {
        let raw = listenBrainzURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, let url = URL(string: raw.contains("://") ? raw : "https://" + raw), url.host != nil else {
            return ListenBrainzService.defaultBase
        }
        return url
    }

    // MARK: Accounts

    func signInListenBrainz(token: String, url: String) async throws {
        listenBrainzURL = url
        UserDefaults.standard.set(url, forKey: "scrobble.listenbrainz.url")
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = try await ListenBrainzService(base: listenBrainzBase, token: token).validate()
        signedIn(.listenBrainz, name: name.isEmpty ? "Connecté" : name, secret: token)
    }

    /// Last.fm needs the app's own API key and secret (last.fm/api).
    func setLastFMApplication(key: String, secret: String) {
        SecretStore.set(key.trimmingCharacters(in: .whitespacesAndNewlines), for: "scrobble.lastfm.apiKey")
        SecretStore.set(secret.trimmingCharacters(in: .whitespacesAndNewlines), for: "scrobble.lastfm.secret")
    }

    func signIn(_ kind: Kind, username: String, password: String) async throws {
        let (root, key, secret): (URL, String, String) = kind == .libreFM
            ? (LastFMService.libreFM, Self.libreFMKey, Self.libreFMKey)
            : (LastFMService.lastFM, lastFMKey, lastFMSecret)
        let session = try await LastFMService.login(root: root, apiKey: key, secret: secret,
                                                    username: username.trimmingCharacters(in: .whitespaces), password: password)
        signedIn(kind, name: session.name, secret: session.key)
    }

    func signOut(_ kind: Kind) {
        SecretStore.set(nil, for: secretKey(kind))
        UserDefaults.standard.removeObject(forKey: "scrobble.\(kind.rawValue).user")
        users[kind] = nil
        problems[kind] = nil
        queue.clear(kind.rawValue)
        save()
    }

    private func signedIn(_ kind: Kind, name: String, secret: String) {
        SecretStore.set(secret, for: secretKey(kind))
        UserDefaults.standard.set(name, forKey: "scrobble.\(kind.rawValue).user")
        users[kind] = name
        problems[kind] = nil
        flush()
    }

    /// The token (ListenBrainz) or session key (Last.fm, Libre.fm).
    private func secretKey(_ kind: Kind) -> String { "scrobble.\(kind.rawValue).secret" }

    private func save() { try? queue.save(to: queueURL) }
}
