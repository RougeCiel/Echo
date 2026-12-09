import Foundation

/// A torrent a provider found for a release.
public struct TorrentCandidate: Codable, Hashable, Sendable, Identifiable {
    public var id: String { infoHash }
    public let name: String
    /// Uppercase hex, 40 chars.
    public let infoHash: String
    public let size: Int64
    public let seeders: Int
    public let leechers: Int
    public let fileCount: Int?
    public let provider: String
    /// The `.torrent` file, when the provider serves one (Internet Archive): its
    /// metadata at once, and its web seeds (HTTP), without waiting for peers.
    public let torrentURL: URL?
    /// Trackers and web seeds of the provider, appended to the magnet (`&tr=…&ws=…`).
    public let magnetExtras: String?

    public init(name: String, infoHash: String, size: Int64, seeders: Int, leechers: Int,
                fileCount: Int? = nil, provider: String, torrentURL: URL? = nil, magnetExtras: String? = nil) {
        self.name = name
        self.infoHash = infoHash.uppercased()
        self.size = size
        self.seeders = seeders
        self.leechers = leechers
        self.fileCount = fileCount
        self.provider = provider
        self.torrentURL = torrentURL
        self.magnetExtras = magnetExtras
    }

    public var parsed: ParsedReleaseName { ReleaseNameParser.parse(name) }

    /// A magnet with the public trackers PopcornTorrent also appends.
    public var magnet: String { MagnetLink.make(infoHash: infoHash, name: name) + (magnetExtras ?? "") }
}

public enum MagnetLink {
    /// Public trackers added to every magnet (the engine adds its own list too).
    public static let trackers: [String] = [
        "udp://tracker.opentrackr.org:1337/announce",
        "udp://open.stealth.si:80/announce",
        "udp://tracker.torrent.eu.org:451/announce",
        "udp://exodus.desync.com:6969/announce",
        "udp://tracker.openbittorrent.com:6969/announce",
        "udp://open.demonii.com:1337/announce",
        "udp://tracker.tiny-vps.com:6969/announce",
        "udp://explodie.org:6969/announce",
    ]

    public static func make(infoHash: String, name: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")
        let dn = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        let tr = trackers.map { "&tr=" + ($0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0) }.joined()
        return "magnet:?xt=urn:btih:\(infoHash.uppercased())&dn=\(dn)\(tr)"
    }
}

/// A source of music torrents (the equivalent of YTS / EZTV / apibay for PopcornTime).
public protocol MusicTorrentProvider: Sendable {
    var name: String { get }
    func search(_ query: String) async throws -> [TorrentCandidate]
}
