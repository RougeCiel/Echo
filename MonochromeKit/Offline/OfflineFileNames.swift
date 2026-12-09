import Foundation

/// File names of downloads that do not come from a torrent.
public enum OfflineFileNames {
    /// The folder of a release's Bandcamp tracks, next to the torrent folders.
    public static func bandcampFolder(releaseId: String) -> String { "bandcamp-\(releaseId)" }

    /// "03 Title.mp3": the track number when known, no path separators or
    /// characters a file system refuses, at most 120 characters.
    public static func bandcampFile(_ track: Track) -> String {
        let number = track.trackNumber.map { String(format: "%02d ", $0) } ?? ""
        return number + safe(track.title, fallback: track.id) + ".mp3"
    }

    /// A name a file system accepts: no separators or reserved characters, no
    /// leading or trailing dots, at most `limit` characters.
    public static func safe(_ name: String, fallback: String, limit: Int = 110) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        var out = name.unicodeScalars.map { forbidden.contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if out.isEmpty { out = fallback }
        if out.count > limit { out = String(out.prefix(limit)) }
        return out
    }

    /// An exported release's folder: "Artist - Album (Year)".
    public static func exportFolder(_ release: Release) -> String {
        safe("\(release.artistLine) - \(release.title)" + (release.year.map { " (\($0))" } ?? ""), fallback: release.id, limit: 150)
    }

    /// An exported track's file: "03 Title.flac", "2-03 Title.flac" on a
    /// release of several discs.
    public static func exportFile(_ track: Track, ext: String, discCount: Int) -> String {
        var number = track.trackNumber.map { String(format: "%02d ", $0) } ?? ""
        if discCount > 1, let disc = track.discNumber, !number.isEmpty { number = "\(disc)-" + number }
        return number + safe(track.title, fallback: track.id) + "." + ext.lowercased()
    }
}
