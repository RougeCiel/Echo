import Foundation

/// File names of downloads that do not come from a torrent.
public enum OfflineFileNames {
    /// The folder of a release's Bandcamp tracks, next to the torrent folders.
    public static func bandcampFolder(releaseId: String) -> String { "bandcamp-\(releaseId)" }

    /// "03 Title.mp3": the track number when known, no path separators or
    /// characters a file system refuses, at most 120 characters.
    public static func bandcampFile(_ track: Track) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        var title = track.title.unicodeScalars.map { forbidden.contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if title.isEmpty { title = track.id }
        if title.count > 110 { title = String(title.prefix(110)) }
        let number = track.trackNumber.map { String(format: "%02d ", $0) } ?? ""
        return number + title + ".mp3"
    }
}
