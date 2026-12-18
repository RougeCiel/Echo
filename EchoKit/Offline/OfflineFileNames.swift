import Foundation

/// File names of downloads that do not come from a torrent (Bandcamp, YouTube).
public enum OfflineFileNames {
    /// The folder of a release's Bandcamp tracks, next to the torrent folders.
    public static func bandcampFolder(releaseId: String) -> String { "bandcamp-\(releaseId)" }

    /// "03 Title.mp3": the track number when known, no path separators or
    /// characters a file system refuses, a title of at most 110 bytes.
    public static func bandcampFile(_ track: Track) -> String {
        numbered(track) + ".mp3"
    }

    /// The folder of a release's YouTube tracks, next to the torrent folders.
    public static func youtubeFolder(releaseId: String) -> String { "youtube-\(releaseId)" }

    /// "03 Title.m4a"; `distinct`: "03 Title (id).m4a", for a track whose
    /// name another track of the release already has.
    public static func youtubeFile(_ track: Track, distinct: Bool = false) -> String {
        numbered(track) + (distinct ? " (\(safe(track.id, fallback: "-", limit: 40)))" : "") + ".m4a"
    }

    /// "03 Title": the track number when known, a safe title.
    private static func numbered(_ track: Track) -> String {
        let number = track.trackNumber.map { String(format: "%02d ", $0) } ?? ""
        return number + safe(track.title, fallback: track.id)
    }

    /// A name a file system accepts: no separators or reserved characters, no
    /// leading or trailing dots, at most `limit` bytes in UTF-8 (file names are
    /// limited to 255 bytes: 85 characters of Chinese or Japanese), cut between
    /// characters.
    public static func safe(_ name: String, fallback: String, limit: Int = 110) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        var out = name.unicodeScalars.map { forbidden.contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        // The fallback (a track id) made safe too.
        if out.isEmpty { out = fallback == "-" ? fallback : safe(fallback, fallback: "-", limit: limit) }
        while out.utf8.count > limit { out.removeLast() }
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
