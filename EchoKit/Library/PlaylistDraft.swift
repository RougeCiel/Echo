import Foundation

/// A playlist being made (« Nouvelle playlist »): its name, description and
/// tracks until « Créer ». `id` seeds its generated cover.
public struct PlaylistDraft: Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var notes: String
    public var tracks: [Track]

    public init(id: UUID = UUID(), name: String = "", notes: String = "", tracks: [Track] = []) {
        self.id = id
        self.name = name
        self.notes = notes
        self.tracks = tracks
    }

    public func contains(_ track: Track) -> Bool { tracks.contains { $0.id == track.id } }

    /// Adds the track at the end, or removes every copy of it; returns
    /// whether it is now in.
    @discardableResult
    public mutating func toggle(_ track: Track) -> Bool {
        if contains(track) {
            tracks.removeAll { $0.id == track.id }
            return false
        }
        tracks.append(track)
        return true
    }

    public mutating func remove(at index: Int) {
        guard tracks.indices.contains(index) else { return }
        tracks.remove(at: index)
    }

    public mutating func move(from source: IndexSet, to destination: Int) {
        let moving = source.sorted().filter { tracks.indices.contains($0) }
        let items = moving.map { tracks[$0] }
        let target = destination - moving.filter { $0 < destination }.count
        for i in moving.reversed() { tracks.remove(at: i) }
        tracks.insert(contentsOf: items, at: min(max(target, 0), tracks.count))
    }

    public var artworkURLs: [URL] { Playlist.covers(of: tracks) }
    public var duration: TimeInterval { tracks.reduce(0) { $0 + $1.duration } }

    /// Something would be lost by leaving: a name, a description or tracks.
    public var hasContent: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !tracks.isEmpty
    }

    /// The name typed, else `fallback` (« Playlist 3 »).
    public func displayName(default fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }
}

/// Tracks to suggest while filling a playlist.
public enum PlaylistSuggestions {
    /// The lists taken in turn (one from each, then the next one…), each
    /// song once across its releases, without `excluding` (ids), up to `limit`.
    public static func merge(_ lists: [[Track]], excluding: Set<String> = [], limit: Int) -> [Track] {
        var seen = Set<String>()
        var result: [Track] = []
        let longest = lists.map(\.count).max() ?? 0
        for i in 0..<longest {
            for list in lists where i < list.count {
                let track = list[i]
                guard !excluding.contains(track.id),
                      seen.insert(TextNormalizer.songKey(title: track.title, artist: track.primaryArtist)).inserted
                else { continue }
                result.append(track)
                if result.count == limit { return result }
            }
        }
        return result
    }
}
