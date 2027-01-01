import EchoKit
import Foundation
import Observation
#if !os(macOS)
import UIKit
#endif

/// « Préparer pour le DJ »: analyses in advance the tracks of a playlist
/// whose complete file is on the device. Also where AutoMix DJ's analyses
/// are, how many are kept, and the room they take.
@MainActor
@Observable
final class DJPreparation {
    static let shared = DJPreparation()

    /// Application Support/Monochrome/DJAnalyses: neither the system nor
    /// « Vider le cache » empties it. An Apple TV lets apps keep files in
    /// Caches only: there, the system may delete them when space runs low.
    nonisolated static let analyses: DJAnalyses = {
        let old = DJTransition.directory.appendingPathComponent("analysis", isDirectory: true)
        #if os(tvOS)
        return DJAnalyses(directory: old)
        #else
        let support = LibraryStore.defaultURL.deletingLastPathComponent()
        return DJAnalyses(directory: support.appendingPathComponent("DJAnalyses", isDirectory: true), movingFrom: old)
        #endif
    }()

    private nonisolated static let limitKey = "dj.analysesKept"
    /// 0: all of them.
    nonisolated static var storedLimit: Int { UserDefaults.standard.object(forKey: limitKey) as? Int ?? DJAnalyses.defaultLimit }

    var limit = DJPreparation.storedLimit {
        didSet {
            UserDefaults.standard.set(limit, forKey: Self.limitKey)
            refresh()
        }
    }

    /// On disk, as of the last `refresh()`.
    private(set) var usage: (count: Int, bytes: Int64) = (0, 0)
    /// The playlist prepared last.
    private(set) var playlist: UUID?
    let preparer: DJPreparer
    @ObservationIgnored private var search: Task<Void, Never>?

    private init() {
        preparer = DJPreparer(
            kept: { url in await Task.detached(priority: .utility) { Self.analyses.track(for: url) }.value },
            analyse: { try await DJAnalyzer.prepared($0, in: Self.analyses, limit: Self.storedLimit) },
            wait: {
                #if !os(macOS)
                // The voice detector is refused there, and iOS closes an app that computes for long.
                if UIApplication.shared.applicationState == .background { return .hidden }
                #endif
                return DJTransition.isHot ? .hot : nil
            })
    }

    // MARK: A playlist

    /// How the playlist's preparation goes, or went.
    func progress(of id: UUID) -> DJPreparer.Progress? { playlist == id ? preparer.progress : nil }

    func isPreparing(_ id: UUID) -> Bool { playlist == id && (search != nil || preparer.isRunning) }

    func prepare(_ list: Playlist) {
        stop()
        playlist = list.id
        search = Task {
            let found = await files(of: list.tracks)
            guard !Task.isCancelled else { return }
            search = nil
            keepAwake(true)
            preparer.start(found.items, limit: limit, left: found.left, missing: found.missing) { id, track in
                if let key = track.key { TempoStore.shared.record(TrackKey(whole: key, seconds: track.duration), for: id) }
            } over: { progress in
                self.keepAwake(false)
                self.refresh()
                guard !progress.isNotKept else {
                    ToastCenter.shared.show("Analyses impossibles à enregistrer", symbol: "exclamationmark.circle")
                    return
                }
                ToastCenter.shared.show(progress.ready > 0 ? "Playlist prête pour le DJ" : "Aucun titre à préparer",
                                        symbol: progress.ready > 0 ? "checkmark" : "exclamationmark.circle")
            }
        }
    }

    func stop() {
        search?.cancel()
        search = nil
        preparer.stop()
        playlist = nil
        keepAwake(false)
        refresh()
    }

    /// The library changed, here or by the sync: a playlist deleted meanwhile
    /// has no page left to stop its preparation from.
    func follow(_ library: UserLibrary) {
        guard let playlist, isPreparing(playlist), !library.playlists.contains(where: { $0.id == playlist }) else { return }
        stop()
    }

    /// Locked, the device would stop the work.
    private func keepAwake(_ on: Bool) {
        #if !os(macOS)
        UIApplication.shared.isIdleTimerDisabled = on
        #endif
    }

    /// The file each track would play from, in the order the player picks
    /// them (`PlayerController.load`), when it is complete on the device.
    /// `left`: no DJ transition for them, whatever their file.
    private func files(of tracks: [Track]) async -> (items: [DJPreparer.Item], left: Int, missing: Int) {
        var items: [DJPreparer.Item] = [], left = 0, missing = 0, seen = Set<String>()
        var torrents: [String: TorrentResume?] = [:]
        func video(_ id: String?) -> URL? {
            guard let id else { return nil }
            let file = YouTubeAudioFiles.shared.fileURL(videoId: id)
            return FileManager.default.fileExists(atPath: file.path) ? file : nil
        }
        for track in tracks where seen.insert(track.id).inserted {
            guard !Task.isCancelled else { break }
            var file: URL?
            let youtube = SourceSettings.shared.youtubeFallback && !track.isFromSite
            if track.isDJSet || (track.duration > 0 && !DJSchedule.lengths.contains(track.duration)) {
                left += 1
                continue
            } else if let id = SoundCloudTrack.id(of: track) {
                file = video(SoundCloudSource.fileName(id: id))
            } else if let offline = DownloadManager.shared.localTrack(id: track.id) {
                // A range of a disc image.
                if offline.range != nil {
                    left += 1
                    continue
                }
                file = offline.url
            } else if youtube, let cached = video(YouTubeOnlyStore.shared.entry(for: track.id)?.videoId) {
                file = cached
            } else if let known = PlayedSourcesStore.shared.entry(for: track.id), StreamCache.isCached(known.candidate.infoHash) {
                let folder = StreamCache.directory.appendingPathComponent(StreamCache.folderName(for: known.candidate.infoHash))
                let resume: TorrentResume?
                if let read = torrents[folder.path] { resume = read } else {
                    resume = await Task.detached(priority: .utility) {
                        (try? Data(contentsOf: folder.appendingPathComponent("resumeData.fastresume"))).flatMap(TorrentResume.init)
                    }.value
                    torrents[folder.path] = .some(resume)
                }
                let matcher = TrackFileMatcher(wanted: .init(known.listed, release: known.release.title), discCount: known.release.discCount ?? 1)
                let found = resume?.file(for: matcher, in: folder)
                if found?.inImage == true {
                    left += 1
                    continue
                }
                file = found?.url
            } else if youtube {
                file = video(YouTubeSource.videoId(of: track))
                if file == nil { file = video(await YouTubeSource.shared.knownVideo(of: track)) }
            }
            if let file { items.append(.init(id: track.id, url: file)) } else { missing += 1 }
        }
        return (items, left, missing)
    }

    // MARK: On disk

    /// Fits them in the limit, then counts them.
    func refresh() {
        let limit = limit
        Task {
            usage = await Task.detached(priority: .utility) {
                Self.analyses.prune(to: limit)
                return Self.analyses.usage()
            }.value
        }
    }

    private nonisolated static let erasedKey = "dj.analysesErasedAt"
    /// The other devices do not send back what was erased before.
    nonisolated static var erasedAt: Date { UserDefaults.standard.object(forKey: erasedKey) as? Date ?? .distantPast }

    func removeAll() {
        stop()
        UserDefaults.standard.set(Date(), forKey: Self.erasedKey)
        Task {
            await Task.detached(priority: .utility) { Self.analyses.removeAll() }.value
            refresh()
        }
    }

    /// At launch, once per version of the analysis: the older ones are never read again.
    nonisolated static func removeOutdated() {
        let key = "dj.analysesVersion"
        guard UserDefaults.standard.integer(forKey: key) != DJTrack.version else { return }
        analyses.removeOutdated()
        UserDefaults.standard.set(DJTrack.version, forKey: key)
    }
}
