import Foundation
import EchoKit
import Observation

/// The torrents kept on disk after playback: one folder per torrent, named by
/// its info-hash (`PTTorrentStreamer.directoryName`), with its resume data, so an
/// album played again starts from disk, without peers or metadata lookup.
/// Least recently played out first beyond the quota (`StreamCachePolicy`).
///
/// No seeding outside playback: a torrent is in the session only while it plays
/// (or is prepared).
///
/// The quota also covers the YouTube files (`YouTubeAudioFiles`, next to this
/// folder): they may take a tenth of it (`YouTubeFilePolicy.cacheLimit`), the
/// torrents what they leave, and "Vider le cache" empties both.
@MainActor
@Observable
final class StreamCache {
    static let shared = StreamCache()

    /// Caches/Monochrome/Streams: the system may empty it when space runs low,
    /// which only costs a new download.
    nonisolated static let directory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = caches.appendingPathComponent("Monochrome/Streams", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static let quotaKey = "streamCache.quotaBytes"
    private static let lastUsedKey = "streamCache.lastUsed"

    /// Bytes on disk, as of the last `refresh()`: torrents and YouTube files.
    private(set) var totalBytes: Int64 = 0
    private(set) var torrentCount = 0
    /// YouTube files on disk (their bytes are in `totalBytes`).
    private(set) var youtubeCount = 0

    var quota: Int64 {
        didSet {
            UserDefaults.standard.set(quota, forKey: Self.quotaKey)
            prune(inUse: inUse)
        }
    }

    /// Info-hashes of the torrents playing or prepared: never deleted.
    @ObservationIgnored var inUse: Set<String> = []
    /// The torrent an offline download fills (DownloadManager): never deleted either.
    @ObservationIgnored var downloading: Set<String> = []

    private init() {
        #if os(macOS)
        let fallback = StreamCachePolicy.defaultQuota(isMac: true, isTV: false)
        #elseif os(tvOS)
        let fallback = StreamCachePolicy.defaultQuota(isMac: false, isTV: true)
        #else
        let fallback = StreamCachePolicy.defaultQuota(isMac: false, isTV: false)
        #endif
        let stored = Int64(UserDefaults.standard.integer(forKey: Self.quotaKey))
        quota = stored > 0 ? stored : fallback
    }

    /// Whether a torrent is on disk with its resume data: it starts from there,
    /// without the providers' search or the peers' metadata.
    nonisolated static func isCached(_ infoHash: String) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(folderName(for: infoHash))
            .appendingPathComponent("resumeData.fastresume").path)
    }

    /// Caches/Monochrome/Torrents: `.torrent` files fetched from providers that serve them.
    nonisolated static let torrentFilesDirectory: URL = {
        let dir = directory.deletingLastPathComponent().appendingPathComponent("Torrents", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// What to start a candidate's stream from: its `.torrent` file when the
    /// provider serves one and the torrent is not on disk yet (metadata at once,
    /// web seeds), else its magnet (the resume data then holds the metadata).
    /// The candidate's `.torrent` file if fetched before, else its magnet.
    nonisolated static func localTorrentFileOrMagnet(for candidate: TorrentCandidate) -> String {
        let local = torrentFilesDirectory.appendingPathComponent(folderName(for: candidate.infoHash) + ".torrent")
        return FileManager.default.fileExists(atPath: local.path) ? local.path : candidate.magnet
    }

    nonisolated static func startLink(for candidate: TorrentCandidate) async -> String {
        guard let remote = candidate.torrentURL, !isCached(candidate.infoHash) else { return candidate.magnet }
        let local = torrentFilesDirectory.appendingPathComponent(folderName(for: candidate.infoHash) + ".torrent")
        if FileManager.default.fileExists(atPath: local.path) { return local.path }
        var request = URLRequest(url: remote)
        request.timeoutInterval = 10
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.first == UInt8(ascii: "d"),
              (try? data.write(to: local, options: .atomic)) != nil else { return candidate.magnet }
        return local.path
    }

    /// The folder name of a torrent's data.
    nonisolated static func folderName(for infoHash: String) -> String { infoHash.uppercased() }

    /// A torrent was played (or prepared) now.
    func touch(_ infoHash: String) {
        var dates = UserDefaults.standard.dictionary(forKey: Self.lastUsedKey) as? [String: Double] ?? [:]
        dates[Self.folderName(for: infoHash)] = Date().timeIntervalSince1970
        UserDefaults.standard.set(dates, forKey: Self.lastUsedKey)
    }

    /// At launch: removes what is not a torrent folder (older layouts, half
    /// purges), then fits the cache in its quota.
    func launchCleanup() {
        let quota = self.quota
        Task {
            await YouTubeAudioFiles.shared.setLimit(YouTubeFilePolicy.cacheLimit(quota: quota))
            await YouTubeAudioFiles.shared.launchCleanup()
        }
        let dir = Self.directory
        // Listed now: one rendered since the launch stays.
        let transitions = (try? FileManager.default.contentsOfDirectory(atPath: DJTransition.directory.path)) ?? []
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !Self.isTorrentFolder(name) {
                try? fm.removeItem(at: dir.appendingPathComponent(name))
            }
            let parent = dir.deletingLastPathComponent()
            for name in (try? fm.contentsOfDirectory(atPath: parent.path)) ?? [] where name.hasPrefix("purged-") {
                try? fm.removeItem(at: parent.appendingPathComponent(name))
            }
            // AutoMix DJ's transitions of the last launch: none is played again.
            for name in transitions { try? fm.removeItem(at: DJTransition.directory.appendingPathComponent(name)) }
            Task { @MainActor in self.prune(inUse: []) }
        }
    }

    /// Fits the YouTube files in their share of the quota, then deletes least
    /// recently played torrents until the cache fits the rest.
    func prune(inUse: Set<String>) {
        let quota = self.quota
        let dates = UserDefaults.standard.dictionary(forKey: Self.lastUsedKey) as? [String: Double] ?? [:]
        let busy = Set(inUse.union(downloading).map(Self.folderName(for:)))
        Task {
            await YouTubeAudioFiles.shared.setLimit(YouTubeFilePolicy.cacheLimit(quota: quota))
            DispatchQueue.global(qos: .utility).async {
                let youtube = Self.youtubeUsage()
                let entries = Self.scan(dates: dates)
                let torrentQuota = YouTubeFilePolicy.torrentQuota(quota: quota, youtubeBytes: youtube.bytes)
                let doomed = StreamCachePolicy.evictions(entries: entries, quota: torrentQuota, inUse: busy)
                for hash in doomed { Self.delete(folder: hash) }
                let kept = entries.filter { !doomed.contains($0.infoHash) }
                Task { @MainActor in self.pruned(kept: kept, doomed: doomed, youtube: youtube) }
            }
        }
    }

    private func pruned(kept: [StreamCachePolicy.Entry], doomed: [String], youtube: (bytes: Int64, count: Int)) {
        totalBytes = kept.reduce(0) { $0 + $1.bytes } + youtube.bytes
        torrentCount = kept.count
        youtubeCount = youtube.count
        guard !doomed.isEmpty else { return }
        var d = UserDefaults.standard.dictionary(forKey: Self.lastUsedKey) as? [String: Double] ?? [:]
        doomed.forEach { d[$0] = nil }
        UserDefaults.standard.set(d, forKey: Self.lastUsedKey)
    }

    /// Empties the cache, except the torrents in use and the YouTube files
    /// playing, prepared or being built.
    func clear() {
        let busy = Set(inUse.union(downloading).map(Self.folderName(for:)))
        Task {
            await YouTubeAudioFiles.shared.clear()
            DispatchQueue.global(qos: .utility).async {
                let entries = Self.scan(dates: [:])
                for e in entries where !busy.contains(e.infoHash) { Self.delete(folder: e.infoHash) }
                Task { @MainActor in self.prune(inUse: busy) }
            }
        }
    }

    func refresh() { prune(inUse: inUse) }

    // MARK: File work (background)

    nonisolated static func isTorrentFolder(_ name: String) -> Bool {
        name.count == 40 && name.allSatisfy { $0.isHexDigit }
    }

    nonisolated static func scan(dates: [String: Double]) -> [StreamCachePolicy.Entry] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).filter(isTorrentFolder).map { name in
            let folder = directory.appendingPathComponent(name)
            let lastUsed = dates[name].map { Date(timeIntervalSince1970: $0) }
                ?? ((try? fm.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date) ?? .distantPast
            return StreamCachePolicy.Entry(infoHash: name, bytes: allocatedSize(of: folder), lastUsed: lastUsed)
        }
    }

    /// The YouTube files' bytes and count; a file also linked into the downloads
    /// counts there (as in `allocatedSize(of:)`).
    nonisolated static func youtubeUsage() -> (bytes: Int64, count: Int) {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: YouTubeAudioFiles.directory, includingPropertiesForKeys: keys,
                                                                 options: .skipsHiddenFiles)) ?? []
        var usage: (bytes: Int64, count: Int) = (0, 0)
        for url in urls where url.pathExtension == "m4a" {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            var info = stat()
            if stat(url.path, &info) == 0, info.st_nlink > 1 { continue }
            usage.bytes += Int64(values.totalFileAllocatedSize ?? 0)
            usage.count += 1
        }
        return usage
    }

    nonisolated static func allocatedSize(of folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            // A file also linked into the downloads is counted there: deleting it here frees nothing.
            var info = stat()
            if stat(url.path, &info) == 0, info.st_nlink > 1 { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    /// Rename aside, then delete (PopcornTime's two-phase purge).
    nonisolated static func delete(folder name: String) {
        let fm = FileManager.default
        let source = directory.appendingPathComponent(name)
        let aside = directory.deletingLastPathComponent().appendingPathComponent("purged-\(UUID().uuidString)")
        if (try? fm.moveItem(at: source, to: aside)) != nil {
            try? fm.removeItem(at: aside)
        } else {
            try? fm.removeItem(at: source)
        }
    }
}
