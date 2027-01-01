import Foundation

/// AutoMix DJ's analyses on disk: a file per track, named by its sound (`DJSound`), about
/// 60 KB each, the least recently used out first beyond the limit.
public struct DJAnalyses: Sendable {
    public let directory: URL

    /// How many are kept, 0 for all of them. By default more than a big
    /// playlist holds: some 60 MB.
    public static let choices = [100, 500, 1000, 3000, 0]
    public static let defaultLimit = 1000

    /// Told apart from those named by their file's path: « s » is no hexadecimal digit.
    static let soundPrefix = "track-s"

    /// Made without the voice detector: named apart, never sent, until a whole one takes its place.
    static let voicelessPrefix = "track-v"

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
        let place = place(for: url), file = FileManager.default.fileExists(atPath: place.path) ? place : Self.voiceless(place)
        guard let data = try? Data(contentsOf: file), let track = try? JSONDecoder().decode(DJTrack.self, from: data),
              track.version == DJTrack.version, !track.voiceless || !hears() else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return track
    }

    /// Where the analysis of a file is, or goes. By its path when its sound cannot be read, as all were before:
    /// one of those found then takes its new name.
    func place(for url: URL) -> URL {
        let old = directory.appendingPathComponent(DJAnalyzer.name(of: url))
        guard let name = DJSound.name(of: url) else { return old }
        let place = directory.appendingPathComponent(name), fm = FileManager.default
        guard fm.fileExists(atPath: old.path) else { return place }
        // Another device's came first, under its sound: the same analysis twice.
        if fm.fileExists(atPath: place.path) {
            try? fm.removeItem(at: old)
        } else if let data = try? Data(contentsOf: old) {
            let hasNoVoice = (try? JSONDecoder().decode(DJTrack.self, from: data))?.voiceless == true
            try? fm.moveItem(at: old, to: hasNoVoice ? Self.voiceless(place) : place)
        }
        return place
    }

    /// Once: the analyses named by a path take the name of their sound when
    /// their file is one of `files`; those of a sound that is there twice go.
    public func tidy(files: [URL]) {
        func old() -> [URL] { Self.files(in: directory).filter { !$0.lastPathComponent.hasPrefix(Self.soundPrefix) && !$0.lastPathComponent.hasPrefix(Self.voicelessPrefix) } }
        let named = Set(old().map(\.lastPathComponent))
        guard !named.isEmpty else { return }
        for file in files where named.contains(DJAnalyzer.name(of: file)) { _ = place(for: file) }
        let left = old()
        guard !left.isEmpty else { return }
        func track(_ url: URL) -> DJTrack? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(DJTrack.self, from: $0) } }
        // The file moved or went since: told by its sound, whose length is exact.
        let kept = Dictionary(grouping: Self.files(in: directory).filter { $0.lastPathComponent.hasPrefix(Self.soundPrefix) }.compactMap(track)) { Int(($0.duration * $0.sampleRate).rounded()) }
        for url in left {
            guard let one = track(url), let same = kept[Int((one.duration * one.sampleRate).rounded())] else { continue }
            if same.contains(where: { $0.version == one.version && $0.sampleRate == one.sampleRate && abs($0.peak - one.peak) < 0.0005
                && abs($0.bpm - one.bpm) < 0.01 && abs($0.musicEnd - one.musicEnd) < 0.005 }) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// The name of one without its voice; the same for those named by their path.
    static func voiceless(_ place: URL) -> URL {
        let name = place.lastPathComponent
        guard name.hasPrefix(soundPrefix) else { return place }
        return place.deletingLastPathComponent().appendingPathComponent(voicelessPrefix + name.dropFirst(soundPrefix.count))
    }

    /// The disk takes no analysis: full, most likely.
    struct NotKept: Error {}

    /// Throws `NotKept` when it cannot be written.
    func keep(_ track: DJTrack, for url: URL) throws {
        let data = try JSONEncoder().encode(track)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let place = place(for: url)
            try data.write(to: track.voiceless ? Self.voiceless(place) : place, options: .atomic)
            if !track.voiceless, Self.voiceless(place) != place { try? FileManager.default.removeItem(at: Self.voiceless(place)) }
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
