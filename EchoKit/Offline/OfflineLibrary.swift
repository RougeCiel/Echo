import Foundation

/// A track kept on the device: its file (a path relative to the downloads
/// folder) and, for a disc image, its time range in it.
public struct OfflineTrack: Codable, Hashable, Sendable {
    public var track: Track
    public var path: String
    public var start: TimeInterval?
    public var end: TimeInterval?

    public init(track: Track, path: String, start: TimeInterval? = nil, end: TimeInterval? = nil) {
        self.track = track
        self.path = path
        self.start = start
        self.end = end
    }

    /// The range to play in an image; nil for a track in its own file.
    public var range: (start: TimeInterval, end: TimeInterval?)? {
        guard let start else { return nil }
        return (start, end)
    }
}

/// A release kept on the device, with the torrent it came from.
public struct OfflineRelease: Codable, Hashable, Sendable, Identifiable {
    public var release: Release
    public var infoHash: String
    public var torrentName: String
    public var addedAt: Date
    public var tracks: [OfflineTrack]
    /// On disk, every file counted once.
    public var bytes: Int64
    /// Only some of its tracks were asked for (a playlist's): the album
    /// itself still offers to download.
    public var isPartial: Bool

    public var id: String { release.id }

    public init(release: Release, infoHash: String, torrentName: String, addedAt: Date = Date(), tracks: [OfflineTrack], bytes: Int64,
                isPartial: Bool = false) {
        self.release = release
        self.infoHash = infoHash
        self.torrentName = torrentName
        self.addedAt = addedAt
        self.tracks = tracks
        self.bytes = bytes
        self.isPartial = isPartial
    }

    enum CodingKeys: String, CodingKey { case release, infoHash, torrentName, addedAt, tracks, bytes, isPartial }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        release = try c.decode(Release.self, forKey: .release)
        infoHash = try c.decode(String.self, forKey: .infoHash)
        torrentName = try c.decode(String.self, forKey: .torrentName)
        addedAt = try c.decode(Date.self, forKey: .addedAt)
        tracks = try c.decode([OfflineTrack].self, forKey: .tracks)
        bytes = try c.decode(Int64.self, forKey: .bytes)
        isPartial = try c.decodeIfPresent(Bool.self, forKey: .isPartial) ?? false
    }

    /// This release with the tracks of a later download of it added (theirs
    /// replace the same tracks here).
    public func merging(_ newer: OfflineRelease) -> OfflineRelease {
        let replaced = Set(newer.tracks.map(\.track.id))
        var merged = newer
        merged.tracks = tracks.filter { !replaced.contains($0.track.id) } + newer.tracks
        merged.isPartial = isPartial && newer.isPartial
        // The whole album replaces every track (the files it replaced are
        // deleted, see `orphans`).
        merged.bytes = newer.isPartial ? bytes + newer.bytes : newer.bytes
        merged.addedAt = addedAt
        return merged
    }

    /// Files of this release no longer used once `newer` is merged in.
    public func orphans(mergingIn newer: OfflineRelease) -> Set<String> {
        Set(tracks.map(\.path)).subtracting(merging(newer).tracks.map(\.path))
    }

    /// The torrent folders its files are in (several when its tracks came
    /// from different downloads).
    public var folders: Set<String> {
        Set(tracks.compactMap { $0.path.split(separator: "/").first.map(String.init) })
    }

    /// The release's tracks that are kept, in its order.
    public var playableTracks: [Track] {
        let kept = Set(tracks.map(\.track.id))
        let ordered = release.tracks.filter { kept.contains($0.id) }
        return ordered.isEmpty ? tracks.map(\.track) : ordered
    }
}

/// Every release kept on the device, saved as JSON next to the files.
public struct OfflineLibrary: Codable, Equatable, Sendable {
    public private(set) var releases: [OfflineRelease] = []

    public init(releases: [OfflineRelease] = []) { self.releases = releases }

    public func release(id: String) -> OfflineRelease? { releases.first { $0.id == id } }

    public func track(id: String) -> OfflineTrack? {
        for release in releases { if let t = release.tracks.first(where: { $0.track.id == id }) { return t } }
        return nil
    }

    public var totalBytes: Int64 { releases.reduce(0) { $0 + $1.bytes } }

    /// Adds or replaces, newest first.
    public mutating func upsert(_ release: OfflineRelease) {
        releases.removeAll { $0.id == release.id }
        releases.insert(release, at: 0)
    }

    @discardableResult
    public mutating func remove(id: String) -> OfflineRelease? {
        guard let i = releases.firstIndex(where: { $0.id == id }) else { return nil }
        return releases.remove(at: i)
    }

    /// A release kept in parts (a playlist's tracks, then YouTube's one by one)
    /// whose every track is now kept: whole, its album page no longer offers to
    /// download it. True when it changed.
    @discardableResult
    public mutating func markWholeIfComplete(id: String) -> Bool {
        guard let i = releases.firstIndex(where: { $0.id == id }), releases[i].isPartial else { return false }
        let kept = Set(releases[i].tracks.map(\.track.id))
        let all = releases[i].release.tracks
        guard !all.isEmpty, all.allSatisfy({ kept.contains($0.id) }) else { return false }
        releases[i].isPartial = false
        return true
    }

    /// A release another device keeps whole, every track it has of it now here. True when it changed.
    @discardableResult
    public mutating func markWhole(id: String) -> Bool {
        guard let i = releases.firstIndex(where: { $0.id == id }), releases[i].isPartial else { return false }
        releases[i].isPartial = false
        return true
    }

    /// Whether a release uses this file (hard links share paths across releases).
    public func usesFile(_ path: String) -> Bool {
        releases.contains { $0.tracks.contains { $0.path == path } }
    }

    /// Whether another release still uses the files under `path`'s torrent folder.
    public func isFolderShared(_ folder: String, except id: String) -> Bool {
        releases.contains { $0.id != id && $0.tracks.contains { $0.path.hasPrefix(folder + "/") } }
    }

    public static func load(from url: URL) -> OfflineLibrary {
        guard let data = try? Data(contentsOf: url) else { return OfflineLibrary() }
        return (try? JSONDecoder.offline.decode(OfflineLibrary.self, from: data)) ?? OfflineLibrary()
    }

    public func save(to url: URL) throws {
        try JSONEncoder.offline.encode(self).write(to: url, options: .atomic)
    }
}

private extension JSONEncoder {
    static var offline: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }
}

private extension JSONDecoder {
    static var offline: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }
}

/// Which files of a torrent hold a release's tracks: what an album download
/// fetches, and where each track ends up.
public struct DownloadPlan: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let trackId: String
        public let location: TrackFileMatcher.Location
    }

    public let entries: [Entry]
    /// Every file to fetch: tracks' files, images and their sheets.
    public let fileIndices: [Int]
    /// The release's tracks the torrent lacks.
    public let missing: [String]
    public let totalBytes: Int64

    /// `only`: the tracks wanted (a playlist's), else every one.
    public init(release: Release, fileNames: [String], fileSizes: [Int64], only: Set<String>? = nil) {
        var entries: [Entry] = []
        var missing: [String] = []
        var files: [Int] = []
        for track in release.tracks where only?.contains(track.id) ?? true {
            let matcher = TrackFileMatcher(wanted: .init(track, release: release.title), discCount: release.discCount ?? 1)
            guard let location = matcher.locate(fileNames: fileNames, fileSizes: fileSizes),
                  location.fileIndices.allSatisfy({ TrackFileMatcher.isFetchable($0, in: fileNames) }) else {
                missing.append(track.id)
                continue
            }
            entries.append(Entry(trackId: track.id, location: location))
            switch location {
            case .file(let i): files.append(i)
            case .image(let audio, let cue): files += [audio, cue]
            }
        }
        // Two tracks matched to one file (a bad match) keep the first only.
        var seen = Set<Int>()
        var kept: [Entry] = []
        for entry in entries {
            if case .file(let i) = entry.location {
                guard seen.insert(i).inserted else { missing.append(entry.trackId); continue }
            }
            kept.append(entry)
        }
        var unique: [Int] = []
        for i in files where !unique.contains(i) { unique.append(i) }
        self.entries = kept
        self.missing = missing
        self.fileIndices = unique
        self.totalBytes = unique.reduce(0) { $0 + (fileSizes.indices.contains($1) ? fileSizes[$1] : 0) }
    }

    /// The file to start the torrent with: the first track's.
    public var firstFile: Int? { entries.first?.location.audioIndex }
}

public enum TrackRange {
    /// A track's range in its disc's image: from the sheet (by number, or by
    /// title when the sheet is numbered differently), else estimated from the
    /// catalog's durations of the tracks before it on the same disc.
    public static func inImage(wanted: TrackFileMatcher.Wanted, sheet: CueSheet?, releaseTracks: [Track]) -> (start: TimeInterval, end: TimeInterval?) {
        let range = inImageWithSource(wanted: wanted, sheet: sheet, releaseTracks: releaseTracks)
        return (range.start, range.end)
    }

    /// `inImage`, and whether the range comes from the sheet (exact) rather than
    /// the catalog's durations (an estimate, off by seconds).
    public static func inImageWithSource(wanted: TrackFileMatcher.Wanted, sheet: CueSheet?,
                                         releaseTracks: [Track]) -> (start: TimeInterval, end: TimeInterval?, fromSheet: Bool) {
        if let sheet {
            var number = wanted.trackNumber
            if let n = number, let title = sheet.range(ofTrack: n)?.file.tracks.first(where: { $0.number == n })?.title,
               TextNormalizer.normalize(title) != TextNormalizer.normalize(TextNormalizer.strippingEditionNoise(wanted.title)),
               let byTitle = sheet.trackNumber(matching: wanted.title) {
                number = byTitle
            }
            if number == nil { number = sheet.trackNumber(matching: wanted.title) }
            if let n = number, let range = sheet.range(ofTrack: n) { return (range.start, range.end, true) }
        }
        let disc = wanted.discNumber ?? 1
        let before = releaseTracks.filter { ($0.discNumber ?? 1) == disc && ($0.trackNumber ?? 0) < (wanted.trackNumber ?? 0) }
        let start = before.reduce(0) { $0 + $1.duration }
        return (start, wanted.duration > 0 ? start + wanted.duration : nil, false)
    }
}
