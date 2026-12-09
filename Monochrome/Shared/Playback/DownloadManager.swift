import Foundation
import MonochromeKit
import Observation
import os
import PopcornTorrent
#if os(iOS)
import UIKit
#endif

/// Releases kept on the device for offline listening.
///
/// One release downloads at a time, through a `PTTorrentStreamer` like
/// playback: its first track's file is "streamed", every other file of the
/// release is prefetched (`DownloadPlan`), into the stream cache's folder of
/// the torrent (so what was already played is reused). Each file, once
/// complete, is hard-linked into Downloads/<info-hash>/: it stays when the
/// cache drops the torrent, and costs no second copy meanwhile.
///
/// A torrent the player holds is not joined (a second streamer would be a
/// guest, which cannot prefetch): its download waits for playback to leave it.
@MainActor
@Observable
final class DownloadManager {
    static let shared = DownloadManager()

    /// Application Support/Monochrome/Downloads, kept out of backups.
    nonisolated static let directory: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = support.appendingPathComponent("Monochrome/Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }()

    private nonisolated static var libraryURL: URL { directory.appendingPathComponent("library.json") }

    struct Job: Identifiable, Equatable {
        enum State: Equatable {
            case queued
            /// The player holds this torrent.
            case waitingForPlayback
            case searching
            case connecting(peers: Int)
            case downloading
            case failed(String)
        }

        let release: Release
        /// The tracks wanted (a playlist's), else the whole release.
        var only: Set<String>? = nil
        var state: State = .queued
        /// 0…1, by bytes.
        var progress: Double = 0
        var speed = 0
        var torrentName: String?

        var id: String { release.id }
        var isActive: Bool {
            switch state {
            case .searching, .connecting, .downloading: return true
            default: return false
            }
        }
    }

    enum Status: Equatable {
        case none
        case pending(Job.State, Double)
        case done
    }

    private(set) var library: OfflineLibrary
    private(set) var jobs: [Job] = [] {
        didSet {
            // Saved when the queue changes, not at every progress tick.
            func pending(_ list: [Job]) -> [SavedJob] {
                list.filter { if case .failed = $0.state { return false } else { return true } }
                    .map { SavedJob(release: $0.release, only: $0.only) }
            }
            let now = pending(jobs)
            guard now != pending(oldValue) else { return }
            if let data = try? JSONEncoder().encode(now) { UserDefaults.standard.set(data, forKey: Self.queueKey) }
        }
    }
    private static let queueKey = "downloads.queue"

    /// A queued job as saved between launches.
    private struct SavedJob: Codable, Equatable {
        let release: Release
        let only: Set<String>?
    }

    @ObservationIgnored private var active: ActiveDownload?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private let resolver: SourceResolver
    @ObservationIgnored private let catalog: any MusicCatalog

    private init(resolver: SourceResolver = .shared, catalog: any MusicCatalog = Catalog.shared) {
        self.resolver = resolver
        self.catalog = catalog
        library = OfflineLibrary.load(from: Self.libraryURL)
        // The queue of the last launch goes on (a torrent resumes from its data on disk).
        let data = UserDefaults.standard.data(forKey: Self.queueKey)
        let saved = data.flatMap { try? JSONDecoder().decode([SavedJob].self, from: $0) }
            // Saved before playlist downloads: whole releases.
            ?? data.flatMap { try? JSONDecoder().decode([Release].self, from: $0) }?.map { SavedJob(release: $0, only: nil) }
            ?? []
        let lib = library
        jobs = saved.filter { lib.release(id: $0.release.id)?.isPartial ?? true }.map { Job(release: $0.release, only: $0.only) }
    }

    /// Jobs queued or running (not failed).
    var hasPendingWork: Bool {
        jobs.contains { if case .failed = $0.state { return false } else { return true } }
    }

    /// The pending jobs' mean progress, 0…1.
    var overallProgress: Double {
        let pending = jobs.filter { if case .failed = $0.state { return false } else { return true } }
        guard !pending.isEmpty else { return 1 }
        return pending.reduce(0) { $0 + $1.progress } / Double(pending.count)
    }

    /// At launch: starts the saved queue.
    func resume() { pump() }

    // MARK: Queries

    /// A release's download, as its album page shows it: some of its tracks
    /// kept for a playlist do not count as downloaded.
    func status(of releaseId: String) -> Status {
        if let job = jobs.first(where: { $0.id == releaseId }) { return .pending(job.state, job.progress) }
        if let kept = library.release(id: releaseId), !kept.isPartial { return .done }
        return .none
    }

    /// A list of tracks' downloads (a playlist): how many are kept, how many
    /// are queued or downloading, and whether one of their downloads failed.
    func status(of tracks: [Track]) -> (kept: Int, pending: Int, failed: Bool) {
        var kept = 0, pending = 0, failed = false
        for track in tracks {
            if isDownloaded(track.id) { kept += 1; continue }
            guard let job = jobs.first(where: { $0.id == track.releaseId }), job.only?.contains(track.id) ?? true else { continue }
            if case .failed = job.state { failed = true } else { pending += 1 }
        }
        return (kept, pending, failed)
    }

    /// A downloaded track's file and its range in it (a disc image).
    func localTrack(id: String) -> (url: URL, range: (start: TimeInterval, end: TimeInterval?)?)? {
        guard let track = library.track(id: id) else { return nil }
        let url = Self.directory.appendingPathComponent(track.path)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (url, track.range)
    }

    func isDownloaded(_ trackId: String) -> Bool { library.track(id: trackId) != nil }

    /// Torrents a download holds: the stream cache keeps them.
    var busyHashes: Set<String> { active.map { [$0.infoHash] } ?? [] }

    // MARK: Actions

    /// Queues a release (its track list fetched when missing), or only some
    /// of its tracks (`only`, a playlist's). Tracks asked for again join the
    /// release's queued download.
    func download(_ release: Release, only: Set<String>? = nil) {
        let kept = Set(library.release(id: release.id)?.tracks.map(\.track.id) ?? [])
        if let only, only.subtracting(kept).isEmpty { return }
        if only == nil, status(of: release.id) == .done { return }
        let wanted = only.map { $0.subtracting(kept) }
        if let i = jobs.firstIndex(where: { $0.id == release.id }) {
            let failed: Bool
            if case .failed = jobs[i].state { failed = true } else { failed = false }
            // A running download keeps the files it was started with.
            if active?.releaseId == release.id && !failed { return }
            jobs[i].only = jobs[i].only.flatMap { current in wanted.map { current.union($0) } }
            if failed { jobs[i].state = .queued; jobs[i].progress = 0 }
        } else {
            jobs.append(Job(release: release, only: wanted))
        }
        pump()
    }

    /// Queues the tracks not yet kept (a playlist, the liked tracks): from
    /// each one's release, only its file.
    func download(tracks: [Track]) {
        var order: [String] = []
        var byRelease: [String: [Track]] = [:]
        for track in tracks where !isDownloaded(track.id) {
            guard let id = track.releaseId else { continue }
            if byRelease[id] == nil { order.append(id) }
            byRelease[id, default: []].append(track)
        }
        for id in order {
            let list = byRelease[id] ?? []
            guard let first = list.first else { continue }
            // Its track list is fetched when the job starts.
            let stub = Release(id: id, title: first.releaseTitle ?? first.title, artists: first.artists, artworkURL: first.artworkURL)
            download(stub, only: Set(list.map(\.id)))
        }
    }

    /// Cancels the queued downloads of these tracks' releases that were
    /// started for tracks only.
    func cancel(tracks: [Track]) {
        let ids = Set(tracks.compactMap(\.releaseId))
        for job in jobs where ids.contains(job.id) && job.only != nil { cancel(job.id) }
    }

    func cancel(_ releaseId: String) {
        if active?.releaseId == releaseId {
            active?.stop()
            active = nil
            runTask?.cancel()
            runTask = nil
            StreamCache.shared.downloading = []
        }
        jobs.removeAll { $0.id == releaseId }
        pump()
    }

    /// Deletes a downloaded release's files (a torrent folder another release
    /// still uses keeps its files).
    func remove(_ releaseId: String) {
        guard let removed = library.remove(id: releaseId) else { return }
        save()
        // Per torrent folder: its files only when another release uses it too.
        let folders = removed.folders.map { folder in
            (folder, library.isFolderShared(folder, except: releaseId), removed.tracks.map(\.path).filter { $0.hasPrefix(folder + "/") })
        }
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            for (folder, shared, paths) in folders {
                if shared {
                    for path in paths { try? fm.removeItem(at: Self.directory.appendingPathComponent(path)) }
                } else {
                    try? fm.removeItem(at: Self.directory.appendingPathComponent(folder))
                }
            }
        }
    }

    func removeAll() {
        for release in library.releases { remove(release.id) }
    }

    // MARK: Running

    /// Starts the first queued job when none runs.
    private func pump() {
        #if os(iOS)
        if UIApplication.shared.applicationState == .active { BackgroundDownloads.downloadsQueued() }
        #endif
        guard runTask == nil, let job = jobs.first(where: { $0.state == .queued || $0.state == .waitingForPlayback }) else { return }
        let id = job.id
        runTask = Task { [weak self] in
            await self?.run(id)
            guard let self else { return }
            self.runTask = nil
            self.pump()
        }
    }

    private func update(_ id: String, _ change: (inout Job) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[i])
    }

    private func run(_ id: String) async {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        var release = job.release
        let only = job.only
        update(id) { $0.state = .searching }
        do {
            if release.tracks.isEmpty { release = try await catalog.release(id: release.id) }
            let wanted = release.tracks.filter { only?.contains($0.id) ?? true }
            let candidates = await resolver.candidates(for: release).map(\.candidate)
            var lastError: Error = SourceError.noTorrent(release.title)
            for candidate in candidates.prefix(4) {
                try Task.checkCancellation()
                // The player holds this torrent: wait for it to move on.
                while StreamCache.shared.inUse.contains(candidate.infoHash) {
                    update(id) { $0.state = .waitingForPlayback }
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                }
                update(id) { $0.state = .connecting(peers: 0); $0.torrentName = candidate.name; $0.progress = 0 }
                let download = ActiveDownload(release: release, only: only, candidate: candidate) { [weak self] state, progress, speed in
                    self?.update(id) { $0.state = state; $0.progress = progress; $0.speed = speed }
                }
                active = download
                StreamCache.shared.downloading = [candidate.infoHash]
                do {
                    let offline = try await withTaskCancellationHandler {
                        try await download.run()
                    } onCancel: {
                        Task { @MainActor in download.stop() }
                    }
                    active = nil
                    StreamCache.shared.downloading = []
                    store(offline)
                    // Tracks the torrent lacks: from Bandcamp, if it has them.
                    let got = Set(offline.tracks.map(\.track.id))
                    let missing = wanted.filter { !got.contains($0.id) }
                    if !missing.isEmpty, var extra = try await downloadFromBandcamp(release, tracks: missing, job: id) {
                        extra.isPartial = true // adds to the torrent's tracks
                        store(extra)
                    }
                    jobs.removeAll { $0.id == id }
                    log.info("Downloaded \(release.title, privacy: .public): \(offline.tracks.count) tracks")
                    return
                } catch is CancellationError {
                    active = nil
                    StreamCache.shared.downloading = []
                    return
                } catch {
                    active = nil
                    StreamCache.shared.downloading = []
                    lastError = error
                    log.error("Download of \(release.title, privacy: .public) from \(candidate.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            // No torrent: Bandcamp, if it streams the tracks.
            if let offline = try await downloadFromBandcamp(release, tracks: wanted, job: id) {
                store(offline)
                jobs.removeAll { $0.id == id }
                log.info("Downloaded \(release.title, privacy: .public) from Bandcamp: \(offline.tracks.count) tracks")
                return
            }
            throw lastError
        } catch is CancellationError {
            return
        } catch {
            update(id) { $0.state = .failed(error.localizedDescription) }
        }
    }

    /// Adds a download to the library; the files of tracks it replaced go.
    private func store(_ offline: OfflineRelease) {
        let previous = library.release(id: offline.id)
        library.upsert(previous?.merging(offline) ?? offline)
        let orphans = (previous?.orphans(mergingIn: offline) ?? []).filter { !library.usesFile($0) }
        if !orphans.isEmpty {
            DispatchQueue.global(qos: .utility).async {
                for path in orphans { try? FileManager.default.removeItem(at: Self.directory.appendingPathComponent(path)) }
            }
        }
        save()
    }

    static let bandcampSourceName = "Bandcamp · MP3 128 kbit/s"

    /// `tracks` of `release` from Bandcamp or SoundCloud (MP3 128), one file each
    /// in the release's `bandcamp-<id>` folder. nil when neither streams any.
    private func downloadFromBandcamp(_ release: Release, tracks: [Track], job id: String) async throws -> OfflineRelease? {
        guard !tracks.isEmpty else { return nil }
        update(id) { $0.state = .searching; $0.torrentName = "Bandcamp, SoundCloud"; $0.progress = 0; $0.speed = 0 }
        let folder = OfflineFileNames.bandcampFolder(releaseId: release.id)
        var kept: [OfflineTrack] = []
        var bytes: Int64 = 0
        var usedSources: [String] = []
        for (n, track) in tracks.enumerated() {
            try Task.checkCancellation()
            guard let hit = await DirectSources.stream(for: track, in: release, forDownload: true) else { continue }
            let url = hit.url
            if !usedSources.contains(hit.source) { usedSources.append(hit.source) }
            update(id) { $0.state = .downloading; $0.progress = Double(n) / Double(tracks.count) }
            guard let (temp, response) = try? await URLSession.shared.download(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
            try Task.checkCancellation()
            let path = folder + "/" + OfflineFileNames.bandcampFile(track)
            let destination = Self.directory.appendingPathComponent(path)
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.removeItem(at: destination)
                try fm.moveItem(at: temp, to: destination)
            } catch {
                continue
            }
            bytes += (try? fm.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? 0
            kept.append(OfflineTrack(track: track, path: path))
        }
        guard !kept.isEmpty else { return nil }
        update(id) { $0.progress = 1 }
        return OfflineRelease(release: release, infoHash: folder, torrentName: usedSources.joined(separator: " + "), tracks: kept,
                              bytes: bytes, isPartial: kept.count < release.tracks.count)
    }

    private func save() {
        let library = self.library
        DispatchQueue.global(qos: .utility).async { try? library.save(to: Self.libraryURL) }
    }
}

private let log = Logger(subsystem: "com.monochrome", category: "downloads")

// MARK: - One download

/// One release from one torrent: started, its files prefetched, each one
/// linked out once complete; the sheets of disc images read at the end.
@MainActor
private final class ActiveDownload {
    enum Failure: Error, LocalizedError {
        case noPeers, notInTorrent, stalled, engine(String), disk(String)
        var errorDescription: String? {
            switch self {
            case .noPeers: return "Aucun pair ne répond pour ce torrent."
            case .notInTorrent: return "Le torrent ne contient pas cet album."
            case .stalled: return "Le téléchargement n'avance plus."
            case .engine(let message): return message
            case .disk(let message): return "Écriture impossible : \(message)"
            }
        }
    }

    let release: Release
    let only: Set<String>?
    let candidate: TorrentCandidate
    var releaseId: String { release.id }
    var infoHash: String { candidate.infoHash }

    private var streamer = PTTorrentStreamer()
    private let sizes = OSAllocatedUnfairLock<[Int64]>(initialState: [])
    private let report: (DownloadManager.Job.State, Double, Int) -> Void
    private var plan: DownloadPlan?
    private var linked: [Int: String] = [:] // file index → path under Downloads
    private var timer: Timer?
    private var continuation: CheckedContinuation<OfflineRelease, Error>?
    private var started = ProcessInfo.processInfo.systemUptime
    private var lastProgress = ProcessInfo.processInfo.systemUptime
    private var lastBytes: Int64 = 0
    private var restarts = 0

    /// Metadata within this, else the next torrent.
    static let metadataTimeout: TimeInterval = 60
    /// No new byte for this long: the next torrent.
    static let stallTimeout: TimeInterval = 240
    /// Streamed file complete and nothing new for this long: the torrent finished early.
    static let finishedTimeout: TimeInterval = 20

    init(release: Release, only: Set<String>?, candidate: TorrentCandidate, report: @escaping (DownloadManager.Job.State, Double, Int) -> Void) {
        self.release = release
        self.only = only
        self.candidate = candidate
        self.report = report
    }

    func run() async throws -> OfflineRelease {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            start(selecting: nil)
        }
    }

    /// `index`: the file to stream, else the plan's first.
    private func start(selecting index: Int?) {
        streamer.downloadDirectoryOverride = StreamCache.directory.path
        streamer.directoryName = StreamCache.folderName(for: infoHash)
        Self.forgetResumeState(in: StreamCache.directory.appendingPathComponent(StreamCache.folderName(for: infoHash)))
        let release = self.release
        let only = self.only
        let sizes = self.sizes
        let current = streamer
        streamer.startStreaming(
            fromMultiTorrentFileOrMagnetLink: StreamCache.localTorrentFileOrMagnet(for: candidate),
            progress: { _ in },
            readyToPlay: { _, _ in },
            failure: { [weak self] error in
                let ns = error as NSError
                let failure: Failure = ns.domain == PTTorrentStreamerErrorDomain && ns.code == PTTorrentStreamerError.noFileSelected.rawValue
                    ? .notInTorrent : .engine(ns.localizedDescription)
                DispatchQueue.main.async {
                    guard let self, self.streamer === current else { return }
                    if case .engine = failure, self.restarts < 3 {
                        // A file error from the torrent's previous state: started again from the files on disk.
                        log.error("Download of \(self.release.title, privacy: .public): \(ns.localizedDescription, privacy: .public), restarting")
                        self.restart(selecting: self.plan?.fileIndices.first { self.linked[$0] == nil })
                    } else {
                        self.finish(.failure(failure))
                    }
                }
            },
            selectFileToStream: { fileNames, fileSizes in
                let list = fileSizes.map { $0.int64Value }
                sizes.withLock { $0 = list }
                if let index, TrackFileMatcher.isFetchable(index, in: fileNames) { return Int32(index) }
                let plan = DownloadPlan(release: release, fileNames: fileNames, fileSizes: list, only: only)
                return plan.firstFile.map { Int32($0) } ?? PTTorrentStreamerNoFileIndex
            })
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        streamer.cancelStreamingAndDeleteData(false)
        finish(.failure(CancellationError()))
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let status = streamer.torrentStatus
        guard streamer.hasMetadata else {
            report(.connecting(peers: Int(status.peers)), 0, Int(status.downloadSpeed))
            if now - started > Self.metadataTimeout { fail(.noPeers) }
            return
        }
        let names = streamer.torrentFileNames
        let fileSizes = sizes.withLock { $0 }
        if plan == nil {
            let made = DownloadPlan(release: release, fileNames: names, fileSizes: fileSizes, only: only)
            guard !made.entries.isEmpty else { return fail(.notInTorrent) }
            plan = made
        }
        guard let plan else { return }
        // Asked for at every tick once the stream picked its file: its setup sets every other
        // file to "do not download" (asked for before, they would be reset), and a small file
        // can complete within seconds, finishing the torrent (paused for good) before the
        // others are wanted. A stream joining this torrent also drives its priorities while it
        // plays. A file already wanted is left as it is.
        if streamer.streamedFileIndex >= 0 { prefetchMissing() }

        for index in plan.fileIndices where linked[index] == nil {
            guard let source = streamer.localURLOfCompleteFile(at: Int32(index)) else { continue }
            let relative = "\(infoHash)/\(names[index])"
            do {
                try Self.link(source, to: DownloadManager.directory.appendingPathComponent(relative))
                linked[index] = relative
            } catch {
                return fail(.disk(error.localizedDescription))
            }
        }

        let done = plan.fileIndices.reduce(Int64(0)) { $0 + (linked[$1] != nil && fileSizes.indices.contains($1) ? fileSizes[$1] : 0) }
        let downloaded = max(done, min(streamer.totalDownloaded.longLongValue, plan.totalBytes))
        if downloaded > lastBytes { lastBytes = downloaded; lastProgress = now }
        let progress = plan.totalBytes > 0 ? Double(downloaded) / Double(plan.totalBytes) : 0
        report(.downloading, min(progress, 0.999), Int(status.downloadSpeed))

        if linked.count == plan.fileIndices.count {
            complete(plan: plan, names: names, sizes: fileSizes)
        } else if let next = plan.fileIndices.first(where: { linked[$0] == nil }),
                  streamer.streamedFileIndex >= 0, linked[Int(streamer.streamedFileIndex)] != nil,
                  now - lastProgress > Self.finishedTimeout, restarts < 3 {
            // The streamed file is complete and nothing else comes: the torrent finished
            // (paused for good) before the other files were asked for, which the engine does not
            // undo. Started again on a missing file, from its resume data.
            restart(selecting: next)
        } else if now - lastProgress > Self.stallTimeout {
            fail(.stalled)
        }
    }

    private func restart(selecting index: Int?) {
        restarts += 1
        log.info("Download of \(self.release.title, privacy: .public): restarting on file \(index ?? -1)")
        timer?.invalidate()
        timer = nil
        streamer.cancelStreamingAndDeleteData(false)
        streamer = PTTorrentStreamer()
        // The previous torrent leaves the session first (added again at once, it would race
        // its removal and its part file).
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.continuation != nil else { return }
            self.started = ProcessInfo.processInfo.systemUptime
            self.lastProgress = self.started
            self.start(selecting: index)
        }
    }

    /// Without its resume data and part file, the torrent is checked against the files on disk
    /// when added again. Resumed, it would first set the files asked for before back to
    /// "do not download", which moves their data into the part file and fails on any file
    /// not written yet.
    static func forgetResumeState(in folder: URL) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name == "resumeData.fastresume" || (name.hasPrefix(".") && name.hasSuffix(".parts")) {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    private func prefetchMissing() {
        guard let plan else { return }
        let names = streamer.torrentFileNames
        for index in plan.fileIndices where linked[index] == nil && Int32(index) != streamer.streamedFileIndex
            && TrackFileMatcher.isFetchable(index, in: names) {
            streamer.prefetchFile(at: Int32(index))
        }
    }

    private func complete(plan: DownloadPlan, names: [String], sizes: [Int64]) {
        timer?.invalidate()
        timer = nil
        var tracks: [OfflineTrack] = []
        var sheets: [Int: CueSheet] = [:]
        for entry in plan.entries {
            guard let track = release.tracks.first(where: { $0.id == entry.trackId }) else { continue }
            switch entry.location {
            case .file(let i):
                guard let path = linked[i] else { continue }
                tracks.append(OfflineTrack(track: track, path: path))
            case .image(let audio, let cue):
                guard let path = linked[audio] else { continue }
                if sheets[cue] == nil, let cuePath = linked[cue],
                   let data = try? Data(contentsOf: DownloadManager.directory.appendingPathComponent(cuePath)) {
                    sheets[cue] = CueSheet.decode(data)
                }
                let range = TrackRange.inImage(wanted: .init(track), sheet: sheets[cue], releaseTracks: release.tracks)
                tracks.append(OfflineTrack(track: track, path: path, start: range.start, end: range.end))
            }
        }
        report(.downloading, 1, 0)
        streamer.cancelStreamingAndDeleteData(false)
        finish(.success(OfflineRelease(release: release, infoHash: infoHash, torrentName: candidate.name,
                                       tracks: tracks, bytes: plan.totalBytes, isPartial: only != nil)))
    }

    private func fail(_ failure: Failure) {
        timer?.invalidate()
        timer = nil
        streamer.cancelStreamingAndDeleteData(false)
        finish(.failure(failure))
    }

    private func finish(_ result: Result<OfflineRelease, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
    }

    /// A hard link (same volume: no second copy), else a copy.
    nonisolated static func link(_ source: URL, to destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) { return }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try fm.linkItem(at: source, to: destination)
        } catch {
            try fm.copyItem(at: source, to: destination)
        }
    }
}
