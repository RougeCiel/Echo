import Foundation

/// What the Apple TV Top Shelf shows of the library, written by the app into
/// the shared App Group container.
public struct TopShelfSnapshot: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var imageURL: URL?
        /// The app's own link: opens the album, plays the track.
        public var link: URL
    }

    public struct Section: Codable, Equatable, Sendable {
        public var title: String
        public var items: [Item]
    }

    public var sections: [Section]

    public static var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: NowPlayingSnapshot.appGroup)?
            .appendingPathComponent("top-shelf.json")
    }

    public static func load() -> TopShelfSnapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(TopShelfSnapshot.self, from: data)
    }

    /// Saves it; returns whether it changed.
    @discardableResult
    public func save() -> Bool {
        guard let url = Self.fileURL, self != Self.load(), let data = try? JSONEncoder().encode(self) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    /// Albums recently listened to, liked tracks and saved albums.
    public static func make(from library: UserLibrary, perSection: Int = 12) -> TopShelfSnapshot {
        var seen = Set<String>()
        var recent: [Item] = []
        for entry in library.history {
            let t = entry.track
            guard let releaseId = t.releaseId, seen.insert(releaseId).inserted else { continue }
            recent.append(Item(id: releaseId, title: t.releaseTitle ?? t.title, imageURL: t.artworkURL,
                               link: DeepLink.album(releaseId).url))
            if recent.count == perSection { break }
        }
        // Catalog songs: a deep link opens those only.
        let liked = library.likedTracks.filter { !$0.item.id.contains(":") }.prefix(perSection).map {
            Item(id: $0.item.id, title: "\($0.item.title) · \($0.item.artistLine)", imageURL: $0.item.artworkURL,
                 link: DeepLink.track($0.item.id).url)
        }
        let saved = library.savedReleases.prefix(perSection).map {
            Item(id: $0.item.id, title: $0.item.title, imageURL: $0.item.artworkURL, link: DeepLink.album($0.item.id).url)
        }
        let sections = [Section(title: "Écoutés récemment", items: recent),
                        Section(title: "Titres aimés", items: Array(liked)),
                        Section(title: "Albums", items: Array(saved))]
        return TopShelfSnapshot(sections: sections.filter { !$0.items.isEmpty })
    }
}
