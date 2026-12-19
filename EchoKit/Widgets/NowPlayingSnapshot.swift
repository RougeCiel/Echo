import Foundation

/// What the widgets show of the player, written by the app into the shared
/// App Group container.
public struct NowPlayingSnapshot: Codable, Equatable, Sendable {
    /// The App Group of this build (Config/Signing.xcconfig), given to the
    /// app and its extensions in their Info.plist.
    public static let appGroup = Bundle.main.object(forInfoDictionaryKey: "EchoAppGroup") as? String ?? "group.com.monochrome"
    public static let widgetKind = "NowPlaying"

    public var title: String
    public var artist: String
    public var album: String?
    public var isPlaying: Bool
    /// A small JPEG of the cover.
    public var artwork: Data?

    public init(title: String, artist: String, album: String?, isPlaying: Bool, artwork: Data?) {
        self.title = title
        self.artist = artist
        self.album = album
        self.isPlaying = isPlaying
        self.artwork = artwork
    }

    /// nil when the container is not there (an unsigned build).
    public static var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("now-playing.json")
    }

    public static func load() -> NowPlayingSnapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(NowPlayingSnapshot.self, from: data)
    }

    /// Saves it, or removes it with nil. Returns whether anything changed.
    @discardableResult
    public static func save(_ snapshot: NowPlayingSnapshot?) -> Bool {
        guard let url = fileURL else { return false }
        guard snapshot != load() else { return false }
        if let snapshot, let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: url, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
        return true
    }
}
