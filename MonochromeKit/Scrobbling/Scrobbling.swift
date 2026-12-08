import CryptoKit
import Foundation

/// A listen to report: what was played and when it started.
public struct Scrobble: Codable, Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String?
    /// Seconds.
    public var duration: TimeInterval
    public var trackNumber: Int?
    public var isrc: String?
    public var startedAt: Date

    public init(title: String, artist: String, album: String? = nil, duration: TimeInterval,
                trackNumber: Int? = nil, isrc: String? = nil, startedAt: Date) {
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.trackNumber = trackNumber
        self.isrc = isrc
        self.startedAt = startedAt
    }

    public init(track: Track, startedAt: Date) {
        self.init(title: track.title, artist: track.primaryArtist, album: track.releaseTitle,
                  duration: track.duration, trackNumber: track.trackNumber, isrc: track.isrc, startedAt: startedAt)
    }
}

/// When a listen counts (the Last.fm rule, shared by ListenBrainz): a track
/// longer than 30 s, heard for half its length or 4 minutes, whichever comes
/// first. Time is what was actually heard: seeking does not count.
public struct ListenTracker: Sendable {
    public static let minimumDuration: TimeInterval = 30
    public static let maximumThreshold: TimeInterval = 240

    public private(set) var current: Scrobble?
    public private(set) var heard: TimeInterval = 0
    private var reported = false

    public init() {}

    public static func threshold(for duration: TimeInterval) -> TimeInterval? {
        guard duration > minimumDuration else { return nil }
        return min(duration / 2, maximumThreshold)
    }

    public mutating func start(_ scrobble: Scrobble) {
        current = scrobble
        heard = 0
        reported = false
    }

    public mutating func stop() { current = nil }

    /// Adds heard time; returns the listen once, when it starts to count.
    public mutating func heard(_ seconds: TimeInterval) -> Scrobble? {
        guard let current, !reported, seconds > 0 else { return nil }
        heard += seconds
        guard let threshold = Self.threshold(for: current.duration), heard >= threshold else { return nil }
        reported = true
        return current
    }
}

/// A scrobbling service.
public protocol ScrobbleService: Sendable {
    var id: String { get }
    func nowPlaying(_ scrobble: Scrobble) async throws
    /// Several listens at once, oldest first.
    func submit(_ scrobbles: [Scrobble]) async throws
}

public enum ScrobbleError: Error, Equatable, LocalizedError {
    /// The credentials were refused: retrying will not help.
    case unauthorized(String)
    case http(Int)
    case service(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized(let m): return m
        case .http(let code): return "Erreur HTTP \(code)."
        case .service(let m): return m
        }
    }
}

// MARK: - ListenBrainz (and Maloja, which speaks its API)

public struct ListenBrainzService: ScrobbleService {
    public static let defaultBase = URL(string: "https://api.listenbrainz.org")!

    public let base: URL
    public let token: String
    public let id: String
    private let transport: HTTPTransport

    /// `base`: the API root (`https://api.listenbrainz.org`, or Maloja's
    /// `https://host/apis/listenbrainz`).
    public init(base: URL = ListenBrainzService.defaultBase, token: String, id: String = "listenbrainz",
                transport: HTTPTransport = URLSessionTransport()) {
        self.base = base
        self.token = token
        self.id = id
        self.transport = transport
    }

    /// The user name the token belongs to.
    public func validate() async throws -> String {
        let (data, status) = try await transport.get(base.appendingPathComponent("1/validate-token"), headers: headers)
        struct Reply: Decodable { var valid: Bool?; var user_name: String?; var message: String? }
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        guard status == 200, reply?.valid != false else {
            throw ScrobbleError.unauthorized("Jeton refusé par le serveur.")
        }
        return reply?.user_name ?? ""
    }

    public func nowPlaying(_ scrobble: Scrobble) async throws {
        try await send(type: "playing_now", [scrobble], timestamps: false)
    }

    public func submit(_ scrobbles: [Scrobble]) async throws {
        guard !scrobbles.isEmpty else { return }
        try await send(type: scrobbles.count == 1 ? "single" : "import", scrobbles, timestamps: true)
    }

    private var headers: [String: String] {
        ["Authorization": "Token \(token)", "Content-Type": "application/json"]
    }

    func body(type: String, _ scrobbles: [Scrobble], timestamps: Bool) throws -> Data {
        let payload: [[String: Any]] = scrobbles.map { s in
            var info: [String: Any] = ["media_player": "Echo", "submission_client": "Echo"]
            if s.duration > 0 { info["duration_ms"] = Int(s.duration * 1000) }
            if let isrc = s.isrc { info["isrc"] = isrc }
            if let n = s.trackNumber { info["tracknumber"] = n }
            var metadata: [String: Any] = ["artist_name": s.artist, "track_name": s.title, "additional_info": info]
            if let album = s.album, !album.isEmpty { metadata["release_name"] = album }
            var listen: [String: Any] = ["track_metadata": metadata]
            if timestamps { listen["listened_at"] = Int(s.startedAt.timeIntervalSince1970) }
            return listen
        }
        return try JSONSerialization.data(withJSONObject: ["listen_type": type, "payload": payload], options: [.sortedKeys])
    }

    private func send(type: String, _ scrobbles: [Scrobble], timestamps: Bool) async throws {
        let (data, status) = try await transport.post(base.appendingPathComponent("1/submit-listens"),
                                                      body: try body(type: type, scrobbles, timestamps: timestamps),
                                                      headers: headers)
        guard status == 200 else {
            struct Reply: Decodable { var error: String? }
            let message = (try? JSONDecoder().decode(Reply.self, from: data))?.error
            if status == 401 { throw ScrobbleError.unauthorized("Jeton refusé par le serveur.") }
            throw message.map(ScrobbleError.service) ?? ScrobbleError.http(status)
        }
    }
}

// MARK: - Last.fm (and Libre.fm, which speaks its API)

public struct LastFMService: ScrobbleService {
    public static let lastFM = URL(string: "https://ws.audioscrobbler.com/2.0/")!
    public static let libreFM = URL(string: "https://libre.fm/2.0/")!

    public let root: URL
    public let apiKey: String
    public let secret: String
    public let sessionKey: String
    public let id: String
    private let transport: HTTPTransport

    public init(root: URL, apiKey: String, secret: String, sessionKey: String, id: String,
                transport: HTTPTransport = URLSessionTransport()) {
        self.root = root
        self.apiKey = apiKey
        self.secret = secret
        self.sessionKey = sessionKey
        self.id = id
        self.transport = transport
    }

    /// Logs in with a user name and password: returns the session key and the
    /// user name. The password is not kept.
    public static func login(root: URL, apiKey: String, secret: String, username: String, password: String,
                             transport: HTTPTransport = URLSessionTransport()) async throws -> (key: String, name: String) {
        let params = ["method": "auth.getMobileSession", "username": username, "password": password, "api_key": apiKey]
        let data = try await call(root: root, params: params, secret: secret, transport: transport)
        struct Reply: Decodable { struct Session: Decodable { var key: String; var name: String }; var session: Session }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw ScrobbleError.service("Réponse inattendue.") }
        return (reply.session.key, reply.session.name)
    }

    public func nowPlaying(_ scrobble: Scrobble) async throws {
        var params = ["method": "track.updateNowPlaying", "api_key": apiKey, "sk": sessionKey,
                      "artist": scrobble.artist, "track": scrobble.title]
        if let album = scrobble.album, !album.isEmpty { params["album"] = album }
        if scrobble.duration > 0 { params["duration"] = String(Int(scrobble.duration)) }
        _ = try await Self.call(root: root, params: params, secret: secret, transport: transport)
    }

    /// At most 50 per request (the API's limit).
    public func submit(_ scrobbles: [Scrobble]) async throws {
        for start in stride(from: 0, to: scrobbles.count, by: 50) {
            let batch = scrobbles[start..<min(start + 50, scrobbles.count)]
            var params = ["method": "track.scrobble", "api_key": apiKey, "sk": sessionKey]
            for (i, s) in batch.enumerated() {
                params["artist[\(i)]"] = s.artist
                params["track[\(i)]"] = s.title
                params["timestamp[\(i)]"] = String(Int(s.startedAt.timeIntervalSince1970))
                if let album = s.album, !album.isEmpty { params["album[\(i)]"] = album }
                if s.duration > 0 { params["duration[\(i)]"] = String(Int(s.duration)) }
                if let n = s.trackNumber { params["trackNumber[\(i)]"] = String(n) }
            }
            _ = try await Self.call(root: root, params: params, secret: secret, transport: transport)
        }
    }

    /// md5 of every parameter as name + value, sorted by name, then the secret.
    static func signature(_ params: [String: String], secret: String) -> String {
        let text = params.sorted { $0.key < $1.key }.map { $0.key + $0.value }.joined() + secret
        return Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func formBody(_ params: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let pairs = params.sorted { $0.key < $1.key }.map { key, value in
            "\(key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }
        return Data(pairs.joined(separator: "&").utf8)
    }

    private static func call(root: URL, params: [String: String], secret: String, transport: HTTPTransport) async throws -> Data {
        var all = params
        all["api_sig"] = signature(params, secret: secret)
        all["format"] = "json"
        let (data, status) = try await transport.post(root, body: formBody(all),
                                                      headers: ["Content-Type": "application/x-www-form-urlencoded"])
        struct Failure: Decodable { var error: Int; var message: String? }
        if let failure = try? JSONDecoder().decode(Failure.self, from: data) {
            switch failure.error {
            case 4: throw ScrobbleError.unauthorized("Nom d'utilisateur ou mot de passe incorrect.")
            case 9, 14: throw ScrobbleError.unauthorized("Session expirée : reconnecte-toi.")
            case 10, 26: throw ScrobbleError.unauthorized("Clé d'API refusée.")
            case 13: throw ScrobbleError.unauthorized("Secret de l'API incorrect.")
            case 11, 16, 29: throw ScrobbleError.service("Service indisponible, nouvel essai plus tard.")
            default: throw ScrobbleError.service(failure.message ?? "Erreur \(failure.error).")
            }
        }
        guard status == 200 else { throw ScrobbleError.http(status) }
        return data
    }
}

// MARK: - Offline queue

/// Listens waiting to be sent, per service, kept across launches. A failed
/// send keeps them for the next try; a refused login drops nothing either.
public struct ScrobbleQueue: Codable, Equatable, Sendable {
    public static let limit = 2000

    public private(set) var pending: [String: [Scrobble]] = [:]

    public init() {}

    public mutating func add(_ scrobble: Scrobble, for services: [String]) {
        for id in services {
            var list = pending[id, default: []]
            list.append(scrobble)
            if list.count > Self.limit { list.removeFirst(list.count - Self.limit) }
            pending[id] = list
        }
    }

    public mutating func remove(first count: Int, for id: String) {
        guard var list = pending[id] else { return }
        list.removeFirst(min(count, list.count))
        pending[id] = list.isEmpty ? nil : list
    }

    public mutating func clear(_ id: String) { pending[id] = nil }

    public func count(for id: String) -> Int { pending[id]?.count ?? 0 }

    /// Sends what waits for `service`, oldest first, 50 at a time; stops at the
    /// first failure (which it rethrows) and keeps the rest.
    public mutating func flush(to service: ScrobbleService) async throws {
        while let batch = pending[service.id]?.prefix(50), !batch.isEmpty {
            try await service.submit(Array(batch))
            remove(first: batch.count, for: service.id)
        }
    }

    public static func load(from url: URL) -> ScrobbleQueue {
        guard let data = try? Data(contentsOf: url) else { return ScrobbleQueue() }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return (try? d.decode(ScrobbleQueue.self, from: data)) ?? ScrobbleQueue()
    }

    public func save(to url: URL) throws {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        try e.encode(self).write(to: url, options: .atomic)
    }
}
