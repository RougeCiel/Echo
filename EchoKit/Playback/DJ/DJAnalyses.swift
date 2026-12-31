import Foundation

/// AutoMix DJ's analyses on disk: a file per track (`DJAnalyzer.name`), about
/// 60 KB each, the least recently used out first beyond the limit.
public struct DJAnalyses: Sendable {
    public let directory: URL

    /// How many are kept, 0 for all of them. By default more than a big
    /// playlist holds: some 60 MB.
    public static let choices = [100, 500, 1000, 3000, 0]
    public static let defaultLimit = 1000

    /// `old`: where they were kept before; what it holds is moved here.
    public init(directory: URL, movingFrom old: URL? = nil) {
        self.directory = directory
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        // Worked out again if lost: not worth a backup.
        var folder = directory, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        guard let old, old.standardizedFileURL != directory.standardizedFileURL else { return }
        for file in Self.files(in: old) {
            let place = directory.appendingPathComponent(file.lastPathComponent)
            // The same name is the same analysis.
            if fm.fileExists(atPath: place.path) { try? fm.removeItem(at: file) } else { try? fm.moveItem(at: file, to: place) }
        }
        if (try? fm.contentsOfDirectory(atPath: old.path))?.isEmpty == true { try? fm.removeItem(at: old) }
    }

    private static func files(in directory: URL, _ keys: [URLResourceKey] = []) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("track-") }
    }

    /// The analysis of the file at `url`, as playback looks for it, marked as
    /// just used. nil: none, or one made without the voice detector while it runs now.
    public func track(for url: URL) -> DJTrack? { track(for: url, hears: DJVocals.works) }

    func track(for url: URL, hears: () -> Bool) -> DJTrack? {
        let file = directory.appendingPathComponent(DJAnalyzer.name(of: url))
        guard let data = try? Data(contentsOf: file), let track = try? JSONDecoder().decode(DJTrack.self, from: data),
              track.version == DJTrack.version, !track.voiceless || !hears() else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return track
    }

    /// The disk takes no analysis: full, most likely.
    struct NotKept: Error {}

    /// Throws `NotKept` when it cannot be written.
    func keep(_ track: DJTrack, for url: URL) throws {
        let data = try JSONEncoder().encode(track)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent(DJAnalyzer.name(of: url)), options: .atomic)
        } catch { throw NotKept() }
    }

    /// Deletes the least recently used ones beyond `limit`; none when it is 0.
    public func prune(to limit: Int) {
        guard limit > 0 else { return }
        let files = Self.files(in: directory, [.contentModificationDateKey])
        guard files.count > limit else { return }
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        for old in files.map({ ($0, date($0)) }).sorted(by: { $0.1 > $1.1 }).dropFirst(limit) { try? FileManager.default.removeItem(at: old.0) }
    }

    /// Deletes those of another version of the analysis, never read again.
    public func removeOutdated() {
        struct Header: Decodable { let version: Int }
        for file in Self.files(in: directory) {
            guard let data = try? Data(contentsOf: file) else { continue }
            if (try? JSONDecoder().decode(Header.self, from: data))?.version != DJTrack.version { try? FileManager.default.removeItem(at: file) }
        }
    }

    public func removeAll() {
        for file in Self.files(in: directory) { try? FileManager.default.removeItem(at: file) }
    }

    /// How many there are, and the room they take on disk.
    public func usage() -> (count: Int, bytes: Int64) {
        let files = Self.files(in: directory, [.totalFileAllocatedSizeKey])
        return (files.count, files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0) })
    }
}
