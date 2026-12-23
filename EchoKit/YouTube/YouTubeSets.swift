import Foundation

/// A DJ set, mix or live recording on YouTube, found by the WEB search with
/// its "over 20 minutes" filter. Played from its HLS audio rendition, streamed:
/// never built as a file (`YouTubeAudioFiles`), never from a torrent.
public struct YouTubeSet: Hashable, Sendable, Identifiable, Codable {
    /// The video id.
    public let id: String
    public let title: String
    public let channel: String
    public let duration: TimeInterval
    public let views: Int?
    public let artworkURL: URL?

    public init(id: String, title: String, channel: String, duration: TimeInterval, views: Int?, artworkURL: URL?) {
        self.id = id
        self.title = title
        self.channel = channel
        self.duration = duration
        self.views = views
        self.artworkURL = artworkURL
    }

    public static let idPrefix = "ytset:"
    /// Shorter is a track, not a set (as on hearthis).
    public static let minimumLength: TimeInterval = 20 * 60
    /// Longer is a 10-hour loop or a whole stream, not a set; a set also stays
    /// within the life of its URLs (about 6 h).
    public static let maximumLength: TimeInterval = 6 * 3600

    public var pageURL: URL { URL(string: "https://www.youtube.com/watch?v=\(id)")! }

    /// The set as a track of the queue: played from YouTube, never from a torrent.
    public var track: Track {
        Track(id: Self.idPrefix + id, title: title, artists: [ArtistRef(id: "", name: channel)],
              artworkURL: artworkURL ?? URL(string: "https://i.ytimg.com/vi/\(id)/mqdefault.jpg"),
              duration: duration, releaseTitle: "YouTube")
    }

    /// The set's video when `track` is one.
    public static func videoId(of track: Track) -> String? {
        track.id.hasPrefix(idPrefix) ? String(track.id.dropFirst(idPrefix.count)) : nil
    }

    /// The results long enough to be sets (live streams have no length), each
    /// video once, in YouTube's order. Also guards against a wrong filter.
    static func sets(from results: [YouTubeSearch.Result]) -> [YouTubeSet] {
        var seen = Set<String>()
        return results.compactMap { r in
            guard let duration = r.duration, (minimumLength...maximumLength).contains(duration),
                  seen.insert(r.videoId).inserted else { return nil }
            return YouTubeSet(id: r.videoId, title: r.title, channel: r.channel, duration: duration,
                              views: r.views, artworkURL: r.thumbnail)
        }
    }
}
