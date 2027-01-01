import Foundation
import EchoKit
import Observation
import os
import PopcornTorrent
#if os(iOS)
import UIKit
#endif

/// Releases kept on the device for offline listening.
///
/// Three releases download at once at most, each through a `PTTorrentStreamer`
/// like playback: its first track's file is "streamed", every other file of the
/// release is prefetched (`DownloadPlan`), into the stream cache's folder of
/// the torrent (so what was already played is reused). Each file, once
/// complete, is hard-linked into Downloads/<info-hash>/: it stays when the
/// cache drops the torrent, and costs no second copy meanwhile.
///
/// A torrent the player holds is not joined (a second streamer would be a
/// guest, which cannot prefetch): its download waits for playback to leave it.
///
/// Tracks no torrent has come from Bandcamp, then (the YouTube fallback on)
/// from YouTube, track by track: the .m4a `YouTubeAudioFiles` builds, linked
/// into Downloads/youtube-<release id>/. A release may mix the three. A torrent
/// that is slow to come gives way to them (`TorrentPatience`).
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
            /// The player, or another download, holds this torrent.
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
        /// On the device so far, and in all when the source says it.
        var bytes: Int64 = 0
        var totalBytes: Int64?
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

    /// Releases downloaded at once. Those waiting for playback do not count.
    private static let most = 3
    /// By release: the torrent it comes from, and its download whatever the step (torrent, Bandcamp, YouTube).
    @ObservationIgnored private var active: [String: ActiveDownload] = [:] {
        didSet { StreamCache.shared.downloading = busyHashes }
    }
    @ObservationIgnored private var runs: [String: Task<Void, Never>] = [:]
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
    var busyHashes: Set<String> { Set(active.values.map(\.infoHash)) }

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
            if active[release.id] != nil && !failed { return }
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
        active.removeValue(forKey: releaseId)?.stop()
        runs.removeValue(forKey: releaseId)?.cancel()
        jobs.removeAll { $0.id == releaseId }
        pump()
    }

    /// Deletes a downloaded release's files (a torrent folder another release
    /// still uses keeps its files).
    func remove(_ releaseId: String) {
        // Its download stops first: it would store its tracks again.
        if jobs.contains(where: { $0.id == releaseId }) { cancel(releaseId) }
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

    /// Starts the next queued jobs, `most` at once.
    private func pump() {
        #if os(iOS)
        if UIApplication.shared.applicationState == .active { BackgroundDownloads.downloadsQueued() }
        #endif
        while runs.keys.filter({ id in jobs.first { $0.id == id }?.state != .waitingForPlayback }).count < Self.most,
              let id = jobs.first(where: { $0.state == .queued && runs[$0.id] == nil })?.id {
            runs[id] = Task { [weak self] in
                await self?.run(id)
                // Cancelled: `cancel` already moved on to the next job.
                guard let self, !Task.isCancelled else { return }
                self.runs[id] = nil
                self.pump()
            }
            // Not `queued` any more: the task starts later.
            update(id) { $0.state = .searching }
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
            // Tracks this run kept, from any source.
            var got = Set<String>()
            let candidates = await resolver.candidates(for: release).map(\.candidate)
            // Another source may have the tracks: a torrent that does not come quickly gives way to it.
            let hurried = SourceSettings.shared.youtubeFallback && wanted.contains { !isDownloaded($0.id) && Self.youtubeMayStandIn(for: $0) }
            let torrents = try await downloadFromTorrents(release, only: only, among: Array(candidates.prefix(4)), hurried: hurried, job: id)
            var lastError = torrents.error ?? SourceError.noTorrent(release.title)
            // A torrent that has the release but did not come (no peers, slow, stalled): it may later.
            let torrentMayComeLater = !torrents.late.isEmpty
            got.formUnion(torrents.kept)
            var fromTorrents = torrents.kept, unfinished = hurried ? nil : torrents.unfinished
            // Tracks no torrent has: from Bandcamp, if it has them.
            let missing = wanted.filter { !got.contains($0.id) && !isDownloaded($0.id) }
            if !missing.isEmpty, var extra = try await downloadFromBandcamp(release, tracks: missing, job: id) {
                if library.release(id: release.id) != nil { extra.isPartial = true } // adds to the tracks kept
                store(extra)
                got.formUnion(extra.tracks.map(\.track.id))
                log.info("Downloaded \(release.title, privacy: .public) from Bandcamp: \(extra.tracks.count) tracks")
            }
            // The rest, last: from YouTube, track by track (each one kept as soon as it is on disk).
            var youtubeError: Error?
            let left = wanted.filter { !got.contains($0.id) && !isDownloaded($0.id) && Self.youtubeMayStandIn(for: $0) }
            if !left.isEmpty, SourceSettings.shared.youtubeFallback {
                let result = try await downloadFromYouTube(release, tracks: left, job: id)
                got.formUnion(result.kept)
                youtubeError = result.error
                log.info("Downloaded \(release.title, privacy: .public) from YouTube: \(result.kept.count)/\(left.count) tracks")
            }
            // What they lack, from the torrents left for being slow, without hurry this time.
            let wanting = Set(wanted.map(\.id).filter { !got.contains($0) && !isDownloaded($0) })
            if hurried, !wanting.isEmpty, !torrents.late.isEmpty {
                let again = try await downloadFromTorrents(release, only: wanting, among: torrents.late, hurried: false, job: id)
                got.formUnion(again.kept)
                fromTorrents.formUnion(again.kept)
                unfinished = again.unfinished
                if let error = again.error { lastError = error }
            }
            try Task.checkCancellation()
            // Whole once every track is kept; not when YouTube stood in for a torrent that may come
            // later: its album page offers the download again, the torrent's files then replace YouTube's.
            let folder = OfflineFileNames.youtubeFolder(releaseId: release.id) + "/"
            let standIns = wanted.contains { !fromTorrents.contains($0.id) && library.track(id: $0.id)?.path.hasPrefix(folder) == true }
            if torrentMayComeLater && standIns {
                log.info("\(release.title, privacy: .public): kept from YouTube while its torrent failed, left partial")
            } else if library.markWholeIfComplete(id: release.id) {
                save()
            }
            // Tracks YouTube failed to get (the network, a refusal): the job fails, its retry asks for those.
            let stillMissing = Set(wanted.map(\.id).filter { !isDownloaded($0) })
            if let youtubeError, !stillMissing.isEmpty {
                update(id) { $0.only = stillMissing }
                throw youtubeError
            }
            // A torrent left on the way still has some.
            if let unfinished, !stillMissing.isEmpty {
                update(id) { $0.only = stillMissing }
                throw unfinished
            }
            // Done when a source gave tracks (the others are not found anywhere), or every one asked for was kept before.
            guard !got.isEmpty || (!wanted.isEmpty && stillMissing.isEmpty) else {
                if !left.isEmpty, SourceSettings.shared.youtubeFallback, case SourceError.noTorrent = lastError {
                    throw DownloadFailure.nowhere(release.title)
                }
                throw lastError
            }
            jobs.removeAll { $0.id == id }
        } catch is CancellationError {
            return
        } catch {
            // Cancelled (a request failing with it): the job is gone, maybe queued again.
            guard !Task.isCancelled else { return }
            update(id) { $0.state = .failed(error.localizedDescription) }
        }
    }

    /// From the first of `torrents` that gives them all. `late`: those that
    /// have the release but did not come, or not whole; `unfinished`: why one
    /// stopped on the way; `hurried`: see `TorrentPatience`.
    private func downloadFromTorrents(_ release: Release, only: Set<String>?, among torrents: [TorrentCandidate], hurried: Bool, job id: String) async throws
        -> (kept: Set<String>, late: [TorrentCandidate], unfinished: Error?, error: Error?) {
        var late: [TorrentCandidate] = [], lastError: Error?, unfinished: Error?, lost: TimeInterval = 0
        var kept = Set<String>(), only = only
        for candidate in torrents {
            try Task.checkCancellation()
            // The others of a hurried download: after Bandcamp and YouTube.
            if hurried, lost >= TorrentPatience.lost {
                late.append(candidate)
                continue
            }
            // The player holds this torrent, or another download: wait for it to move on.
            while StreamCache.shared.inUse.contains(candidate.infoHash) || busyHashes.contains(candidate.infoHash) {
                if jobs.first(where: { $0.id == id })?.state != .waitingForPlayback {
                    update(id) { $0.state = .waitingForPlayback }
                    pump()
                }
                try await Task.sleep(nanoseconds: 5_000_000_000)
            }
            update(id) { $0.state = .connecting(peers: 0); $0.torrentName = candidate.name; $0.progress = 0; $0.bytes = 0; $0.totalBytes = nil }
            let download = ActiveDownload(release: release, only: only, candidate: candidate, hurried: hurried) { [weak self] state, progress, speed, total in
                self?.update(id) {
                    $0.state = state
                    $0.progress = progress
                    $0.speed = speed
                    $0.totalBytes = total
                    $0.bytes = Int64(Double(total ?? 0) * progress)
                }
            }
            active[id] = download
            let start = ProcessInfo.processInfo.systemUptime
            // Cancelled then asked for again: the new download's stays.
            defer { if active[id] === download { active[id] = nil } }
            do {
                let offline = try await withTaskCancellationHandler {
                    try await download.run()
                } onCancel: {
                    Task { @MainActor in download.stop() }
                }
                try Task.checkCancellation()
                store(offline)
                log.info("Downloaded \(release.title, privacy: .public): \(offline.tracks.count) tracks")
                kept.formUnion(offline.tracks.map(\.track.id))
                guard let why = download.gaveUp else { return (kept, late, nil, nil) }
                // Left on the way: what it gave is kept, the others are asked for the rest.
                lost += ProcessInfo.processInfo.systemUptime - start
                late.append(candidate)
                let rest = (only ?? Set(release.tracks.map(\.id))).subtracting(kept)
                if rest.isEmpty { return (kept, [], nil, nil) }
                unfinished = why
                only = rest
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                lost += ProcessInfo.processInfo.systemUptime - start
                if case ActiveDownload.Failure.notInTorrent = error {} else { late.append(candidate) }
                log.error("Download of \(release.title, privacy: .public) from \(candidate.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        return (kept, late, unfinished, lastError)
    }

    enum DownloadFailure: Error, LocalizedError {
        /// No torrent, no direct source, no YouTube video.
        case nowhere(String)
        /// YouTube's search or player failed (the network, a bot check): not "no video".
        case youtubeUnreachable

        var errorDescription: String? {
            switch self {
            case .nowhere(let title): return "Aucune source pour « \(title) » : ni torrent, ni YouTube."
            case .youtubeUnreachable: return "YouTube ne répond pas pour l'instant, réessayez plus tard."
            }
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

    /// `tracks` of `release` from Bandcamp (or hearthis), one file each in the
    /// release's `bandcamp-<id>` folder. nil when none streams any.
    private func downloadFromBandcamp(_ release: Release, tracks: [Track], job id: String) async throws -> OfflineRelease? {
        guard !tracks.isEmpty else { return nil }
        update(id) { $0.state = .searching; $0.torrentName = "Bandcamp"; $0.progress = 0; $0.speed = 0; $0.bytes = 0; $0.totalBytes = nil }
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
            update(id) { $0.bytes = bytes }
        }
        guard !kept.isEmpty else { return nil }
        update(id) { $0.progress = 1 }
        return OfflineRelease(release: release, infoHash: folder, torrentName: usedSources.joined(separator: " + "), tracks: kept,
                              bytes: bytes, isPartial: kept.count < release.tracks.count)
    }

    // MARK: YouTube

    /// A catalog track YouTube may stand in for: not a site's track (as for playback).
    nonisolated static func youtubeMayStandIn(for track: Track) -> Bool {
        !track.isFromSite
    }

    /// `tracks` of `release` from YouTube: one .m4a each (AAC, ReplayGain tags, see
    /// `YouTubeAudioFiles`), hard-linked from the YouTube cache into the release's
    /// `youtube-<id>` folder and kept in the library at once, so a relaunch goes on after
    /// it. Throws only when cancelled; `error`: the last failure of a track (not "no video").
    private func downloadFromYouTube(_ release: Release, tracks: [Track], job id: String) async throws
        -> (kept: Set<String>, error: Error?) {
        update(id) { $0.state = .searching; $0.torrentName = YouTubeSource.sourceName; $0.progress = 0; $0.speed = 0; $0.bytes = 0; $0.totalBytes = nil }
        let folder = OfflineFileNames.youtubeFolder(releaseId: release.id)
        var kept = Set<String>()
        var lastError: Error?
        for (n, listed) in tracks.enumerated() {
            try Task.checkCancellation()
            update(id) { $0.state = .searching; $0.progress = Double(n) / Double(tracks.count) }
            // The album in the file's tags.
            var track = listed
            if track.releaseTitle?.isEmpty ?? true { track.releaseTitle = release.title }
            do {
                guard let (path, codec) = try await keepFromYouTube(track, in: folder, building: {
                    self.update(id) { $0.state = .downloading }
                }) else {
                    log.info("No YouTube video for \(track.title, privacy: .public)")
                    continue
                }
                let url = Self.directory.appendingPathComponent(path)
                let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
                let source = [YouTubeSource.sourceName, codec].compactMap { $0 }.joined(separator: " · ")
                store(OfflineRelease(release: release, infoHash: folder, torrentName: source,
                                     tracks: [OfflineTrack(track: track, path: path)], bytes: bytes, isPartial: true))
                kept.insert(track.id)
                update(id) { $0.state = .downloading; $0.progress = Double(n + 1) / Double(tracks.count); $0.bytes += bytes }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                log.error("YouTube download of \(track.title, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                // Not answering for this track: not for the next ones either (each would wait for its timeouts).
                if case DownloadFailure.youtubeUnreachable = error { break }
            }
        }
        return (kept, lastError)
    }

    /// One track's YouTube file linked to `folder`/"03 Title.m4a": the cache's file when
    /// YouTube's match of it was built before (played), else built now (`building` called
    /// first). nil when YouTube has no video of it; `codec` nil for a reused file.
    private func keepFromYouTube(_ track: Track, in folder: String, building: () -> Void) async throws
        -> (path: String, codec: String?)? {
        var path = folder + "/" + OfflineFileNames.youtubeFile(track)
        // Two tracks of the release with the same name.
        if library.usesFile(path) { path = folder + "/" + OfflineFileNames.youtubeFile(track, distinct: true) }
        let destination = Self.directory.appendingPathComponent(path)
        let files = YouTubeAudioFiles.shared
        for attempt in 0..<2 {
            let file: URL
            let codec: String?
            if attempt == 0, let match = await YouTubeSource.shared.match(for: track), let cached = files.cachedFile(videoId: match.videoId) {
                file = cached
                codec = nil
            } else {
                try Task.checkCancellation()
                let stream = await YouTubeSource.shared.stream(for: track)
                try Task.checkCancellation()
                guard let stream else {
                    // No video, or YouTube not answering (then the job fails, to be retried).
                    if await YouTubeSource.shared.knowsNoVideo(of: track) { return nil }
                    throw DownloadFailure.youtubeUnreachable
                }
                building()
                file = try await files.file(for: stream, track: track)
                codec = stream.codecLabel
            }
            try Task.checkCancellation()
            // Built for the player (without the album) or by another caller: this track's tags.
            await files.retag(file, for: track)
            do {
                // A hard link: the cache's copy may play meanwhile, or be pruned (the download keeps its file).
                try await Task.detached(priority: .utility) {
                    try? FileManager.default.removeItem(at: destination) // a leftover no release uses
                    try ActiveDownload.link(file, to: destination)
                }.value
                // Cancelled meanwhile (the release deleted, the job cancelled): not kept.
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: destination)
                    throw CancellationError()
                }
                return (path, codec)
            } catch {
                // Pruned from the cache meanwhile: built again.
                guard attempt == 0, !FileManager.default.fileExists(atPath: file.path) else {
                    throw ActiveDownload.Failure.disk(error.localizedDescription)
                }
            }
        }
        return nil
    }

    /// Writes the library off the main thread, in order: a serial queue, so that an
    /// older snapshot never lands after a newer one.
    private func save() {
        let library = self.library
        Self.saveQueue.async { try? library.save(to: Self.libraryURL) }
    }

    private nonisolated static let saveQueue = DispatchQueue(label: "com.monochrome.downloads.save", qos: .utility)
}

private let log = Logger(subsystem: "com.monochrome", category: "downloads")

// MARK: - One download

/// One release from one torrent: started, its files prefetched, each one
/// linked out once complete; the sheets of disc images read at the end.
@MainActor
private final class ActiveDownload {
    enum Failure: Error, LocalizedError {
        case noPeers, notInTorrent, slow, stalled, engine(String), disk(String)
        var errorDescription: String? {
            switch self {
            case .noPeers: return "Aucun pair ne répond pour ce torrent."
            case .notInTorrent: return "Le torrent ne contient pas cet album."
            case .slow: return "Le torrent est trop lent."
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
    /// State, progress, speed, size in all once known.
    private let report: (DownloadManager.Job.State, Double, Int, Int64?) -> Void
    /// Another source waits behind this torrent.
    private let hurried: Bool
    private var patience = TorrentPatience()
    private var plan: DownloadPlan?
    private var linked: [Int: String] = [:] // file index → path under Downloads
    private var timer: Timer?
    private var continuation: CheckedContinuation<OfflineRelease, Error>?
    private var started = ProcessInfo.processInfo.systemUptime
    private var lastProgress = ProcessInfo.processInfo.systemUptime
    private var lastBytes: Int64 = 0
    private var restarts = 0
    /// Received from the peers, by the speed seen at each tick: the engine only counts the streamed file.
    private var received = 0.0
    private var lastTick: TimeInterval?
    /// Left before the end, for being slow or stalled: only the tracks complete by then.
    private(set) var gaveUp: Failure?

    /// Metadata within this, else the next torrent.
    static let metadataTimeout: TimeInterval = 60
    /// No new byte for this long: the next torrent.
    static let stallTimeout: TimeInterval = 240
    /// Streamed file complete and nothing new for this long: the torrent finished early.
    static let finishedTimeout: TimeInterval = 20

    init(release: Release, only: Set<String>?, candidate: TorrentCandidate, hurried: Bool,
         report: @escaping (DownloadManager.Job.State, Double, Int, Int64?) -> Void) {
        self.hurried = hurried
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
            report(.connecting(peers: Int(status.peers)), 0, Int(status.downloadSpeed), nil)
            if now - started > (hurried ? TorrentPatience.metadata : Self.metadataTimeout) { fail(.noPeers) }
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
        let speed = Double(status.downloadSpeed)
        received += speed * (now - (lastTick ?? now))
        lastTick = now
        if downloaded > lastBytes || speed > 10_000 { lastBytes = max(lastBytes, downloaded); lastProgress = now }
        let progress = plan.totalBytes > 0 ? Double(downloaded) / Double(plan.totalBytes) : 0
        report(.downloading, min(progress, 0.999), Int(status.downloadSpeed), plan.totalBytes)

        if linked.count == plan.fileIndices.count {
            complete(plan: plan, names: names, sizes: fileSizes)
        } else if let next = plan.fileIndices.first(where: { linked[$0] == nil }),
                  streamer.streamedFileIndex >= 0, linked[Int(streamer.streamedFileIndex)] != nil,
                  // Hurried, before its patience is over.
                  now - lastProgress > (hurried ? TorrentPatience.window * 0.7 : Self.finishedTimeout), restarts < (hurried ? 1 : 3) {
            // The streamed file is complete and nothing else comes: the torrent finished
            // (paused for good) before the other files were asked for, which the engine does not
            // undo. Started again on a missing file, from its resume data.
            restart(selecting: next)
        } else if now - lastProgress > Self.stallTimeout {
            fail(.stalled)
        } else if hurried, patience.isOver(at: now, received: Int64(received), left: plan.totalBytes - downloaded) {
            fail(.slow)
        }
    }

    private func restart(selecting index: Int?) {
        restarts += 1
        patience = TorrentPatience()
        lastTick = nil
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
                guard let path = linked[audio], gaveUp == nil || linked[cue] != nil else { continue }
                if sheets[cue] == nil, let cuePath = linked[cue],
                   let data = try? Data(contentsOf: DownloadManager.directory.appendingPathComponent(cuePath)) {
                    sheets[cue] = CueSheet.decode(data)
                }
                let range = TrackRange.inImage(wanted: .init(track), sheet: sheets[cue], releaseTracks: release.tracks)
                tracks.append(OfflineTrack(track: track, path: path, start: range.start, end: range.end))
            }
        }
        let bytes = linked.keys.reduce(Int64(0)) { $0 + (sizes.indices.contains($1) ? sizes[$1] : 0) }
        report(.downloading, 1, 0, plan.totalBytes)
        streamer.cancelStreamingAndDeleteData(false)
        finish(.success(OfflineRelease(release: release, infoHash: infoHash, torrentName: candidate.name,
                                       tracks: tracks, bytes: gaveUp != nil ? bytes : plan.totalBytes, isPartial: gaveUp != nil || only != nil)))
    }

    private func fail(_ failure: Failure) {
        switch failure {
        case .slow, .stalled:
            // The tracks already there stay.
            if let plan, plan.entries.contains(where: { $0.location.fileIndices.allSatisfy { linked[$0] != nil } }) {
                gaveUp = failure
                return complete(plan: plan, names: streamer.torrentFileNames, sizes: sizes.withLock { $0 })
            }
        default: break
        }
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
