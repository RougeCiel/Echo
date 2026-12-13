import Foundation

/// A link into the app: `echo://album/302127` (or `monochrome://`), or a
/// Deezer page link (`https://www.deezer.com/fr/album/302127`), pasted in
/// the search field or opened from elsewhere.
public enum DeepLink: Hashable, Sendable {
    case album(String)
    case artist(String)
    case track(String)
    case playlist(String)
    case search(String)

    public static let schemes: Set<String> = ["echo", "monochrome"]

    public init?(url: URL) {
        guard let scheme = url.scheme?.lowercased(),
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var parts: [String]
        if Self.schemes.contains(scheme) {
            // echo://album/1: the host is the first part.
            parts = [url.host].compactMap { $0 } + url.pathComponents.filter { $0 != "/" }
        } else if scheme == "https" || scheme == "http",
                  let host = url.host?.lowercased(), host == "deezer.com" || host.hasSuffix(".deezer.com") {
            parts = url.pathComponents.filter { $0 != "/" }
            // A language prefix: /fr/album/1, /en/artist/2.
            if let first = parts.first, first.count == 2, !["album", "artist", "track", "playlist"].contains(first) { parts.removeFirst() }
        } else {
            return nil
        }
        guard let kind = parts.first?.lowercased() else { return nil }
        if kind == "search" {
            let q = comps.queryItems?.first { $0.name == "q" }?.value ?? parts.dropFirst().first
            guard let q, !q.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            self = .search(q)
            return
        }
        guard parts.count >= 2, let id = Int64(parts[1]), id > 0 else { return nil }
        switch kind {
        case "album": self = .album(String(id))
        case "artist": self = .artist(String(id))
        case "track": self = .track(String(id))
        case "playlist": self = .playlist(String(id))
        default: return nil
        }
    }

    /// A link typed or pasted as text (search field); plain words are not links.
    public init?(text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains(" "), let url = URL(string: t.hasPrefix("www.") || t.hasPrefix("deezer.com") ? "https://" + t : t) else { return nil }
        self.init(url: url)
    }

    /// The app's own link.
    public var url: URL {
        switch self {
        case .album(let id): return URL(string: "echo://album/\(id)")!
        case .artist(let id): return URL(string: "echo://artist/\(id)")!
        case .track(let id): return URL(string: "echo://track/\(id)")!
        case .playlist(let id): return URL(string: "echo://playlist/\(id)")!
        case .search(let q):
            var c = URLComponents(string: "echo://search")!
            c.queryItems = [URLQueryItem(name: "q", value: q)]
            return c.url!
        }
    }

    /// A page anyone can open, with or without the app: what sharing sends.
    public var webURL: URL? {
        switch self {
        case .album(let id): return URL(string: "https://www.deezer.com/album/\(id)")
        case .artist(let id): return URL(string: "https://www.deezer.com/artist/\(id)")
        case .track(let id): return URL(string: "https://www.deezer.com/track/\(id)")
        case .playlist(let id): return URL(string: "https://www.deezer.com/playlist/\(id)")
        case .search: return nil
        }
    }
}
