import Foundation
import MonochromeKit
import PopcornTorrent

/// The torrent streams of the player: the one playing, and at most one
/// prepared for the next track when it lives in another torrent. Main thread only.
///
/// - Next track in the same torrent (an album): switch files in place
///   (`switchToFile`, same peers and metadata), prefetched while the current
///   one plays.
/// - Next track in another torrent: a second streamer is started ahead of time
///   under a rate limit (lifted once the current file is complete), then
///   promoted when the track comes up: often already ready.
///
/// Like PopcornTime, a streamer is never reused for another torrent. Unlike it,
/// the data stays on disk after playback (`StreamCache`, quota, least recently
/// played out first).
@MainActor
final class TorrentStreamSession {
    struct Status: Equatable {
        var hasMetadata = false
        var bufferingProgress: Float = 0
        var totalProgress: Float = 0
        var downloadSpeed = 0
        var seeds = 0
        var peers = 0
    }

    enum StreamError: Error, LocalizedError {
        case notInTorrent
        case timedOut
        case engine(String)

        var errorDescription: String? {
            switch self {
            case .notInTorrent: return "Le torrent ne contient pas ce titre."
            case .timedOut: return "Aucun pair ne répond pour ce torrent."
            case .engine(let message): return message
            }
        }
    }

    /// Rate limit of a prepared stream while the current file still downloads.
    static let preparedRateLimit: Int32 = 512 * 1024

    private(set) var current: Stream?
    private(set) var prepared: Stream?
    private var limitTimer: Timer?

    var streamer: PTTorrentStreamer? { current?.streamer }

    // MARK: Playing

    /// Streams the file of `matcher`'s track from the torrent and returns the
    /// local URL for AVPlayer (`http://127.0.0.1:<port>/<file name>`). Fails with
    /// `.notInTorrent` when the torrent lacks the track, `.timedOut` when its
    /// metadata never arrives.
    func start(magnet: String, infoHash: String, matcher: TrackFileMatcher, metadataTimeout: TimeInterval = 25,
               onStatus: @escaping (Status) -> Void) async throws -> URL {
        let hash = infoHash.uppercased()

        // 1. Same torrent as the one playing: switch files in place.
        if let current, current.infoHash == hash, current.streamer.hasMetadata {
            current.onStatus = onStatus
            if let url = try await current.switchFile(matcher: matcher) { return url }
        }

        // 2. The torrent prepared ahead of time: promote it.
        if let prepared, prepared.infoHash == hash, prepared.failure == nil {
            self.prepared = nil
            replaceCurrent(with: prepared)
            prepared.onStatus = onStatus
            prepared.streamer.downloadRateLimit = 0
            if prepared.matches(matcher) {
                return try await prepared.waitUntilReady()
            }
            if prepared.streamer.hasMetadata, let url = try await prepared.switchFile(matcher: matcher) { return url }
        }

        // 3. A new stream. The previous one goes first: the same torrent added
        // twice would join it as a guest instead.
        current?.cancel(deleteData: false)
        current = nil
        if prepared?.infoHash == hash {
            prepared?.cancel(deleteData: false)
            prepared = nil
        }
        let stream = Stream(magnet: magnet, infoHash: hash, matcher: matcher, metadataTimeout: metadataTimeout)
        stream.onStatus = onStatus
        current = stream
        cacheChanged()
        return try await withTaskCancellationHandler {
            try await stream.waitUntilReady()
        } onCancel: {
            Task { @MainActor in stream.cancel(deleteData: false) }
        }
    }

    /// Starts the stream of an upcoming track ahead of time. In the torrent
    /// playing: prefetches its file. In another one: a rate-limited second
    /// streamer (replacing an earlier prepared one).
    func prepare(magnet: String, infoHash: String, matcher: TrackFileMatcher) {
        let hash = infoHash.uppercased()
        if let current, current.infoHash == hash {
            current.prefetch(matcher: matcher)
            return
        }
        if let prepared, prepared.infoHash == hash, prepared.matches(matcher) { return }
        prepared?.cancel(deleteData: false)
        let stream = Stream(magnet: magnet, infoHash: hash, matcher: matcher, metadataTimeout: 25,
                            rateLimit: currentFileComplete ? 0 : Self.preparedRateLimit)
        prepared = stream
        cacheChanged()
        startLimitWatch()
    }

    func cancel(deleteData: Bool) {
        current?.cancel(deleteData: deleteData)
        prepared?.cancel(deleteData: deleteData)
        current = nil
        prepared = nil
        limitTimer?.invalidate()
        limitTimer = nil
        StreamCache.shared.inUse = []
    }

    private func replaceCurrent(with stream: Stream) {
        if let current, current !== stream { current.cancel(deleteData: false) }
        current = stream
        cacheChanged()
    }

    /// Keeps the cache's "in use" set and its quota up to date.
    private func cacheChanged() {
        let cache = StreamCache.shared
        cache.inUse = Set([current?.infoHash, prepared?.infoHash].compactMap { $0 })
        cache.inUse.forEach(cache.touch)
        cache.prune(inUse: cache.inUse)
    }

    // MARK: Gapless

    /// The file of `matcher`'s track on disk, once complete: from the torrent
    /// playing (prefetched) or the one prepared. nil for a CUE track (a range
    /// of an image) or a file not all there yet.
    func localFileURL(for matcher: TrackFileMatcher, infoHash: String) -> URL? {
        let hash = infoHash.uppercased()
        for stream in [current, prepared].compactMap({ $0 }) where stream.infoHash == hash {
            let streamer = stream.streamer
            guard streamer.hasMetadata else { continue }
            let names = streamer.torrentFileNames
            guard let index = matcher.fileIndex(fileNames: names, fileSizes: names.map { _ in 0 }),
                  case .file = matcher.location(streaming: index, fileNames: names),
                  let url = streamer.localURLOfCompleteFile(at: Int32(index)) else { continue }
            return url
        }
        return nil
    }

    // MARK: CUE sheets

    private var sheets: [String: CueSheet] = [:]

    /// Where `matcher`'s track is in the torrent playing: its own file, or a
    /// range of the image streamed (with the sheet's file index).
    func location(of matcher: TrackFileMatcher) -> TrackFileMatcher.Location? {
        guard let streamer = current?.streamer, streamer.hasMetadata, streamer.streamedFileIndex >= 0 else { return nil }
        return matcher.location(streaming: Int(streamer.streamedFileIndex), fileNames: streamer.torrentFileNames)
    }

    /// The CUE sheet at `index` of the torrent playing, fetched at once next to
    /// the stream (kept per torrent once read). nil when it cannot be read.
    func cueSheet(at index: Int, timeout: TimeInterval = 15) async -> CueSheet? {
        guard let current else { return nil }
        let key = "\(current.infoHash)#\(index)"
        if let sheet = sheets[key] { return sheet }
        let data: Data? = await withCheckedContinuation { continuation in
            current.streamer.fetchFile(at: Int32(index), timeout: timeout) { continuation.resume(returning: $0) }
        }
        guard let sheet = data.flatMap(CueSheet.decode) else { return nil }
        sheets[key] = sheet
        return sheet
    }

    private var currentFileComplete: Bool { current?.streamer.isFileComplete ?? true }

    /// Lifts the prepared stream's rate limit once the current file is complete.
    private func startLimitWatch() {
        limitTimer?.invalidate()
        limitTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, let prepared = self.prepared else { timer.invalidate(); return }
                if self.currentFileComplete, prepared.streamer.downloadRateLimit != 0 {
                    prepared.streamer.downloadRateLimit = 0
                    timer.invalidate()
                }
            }
        }
    }

    // MARK: URLs and cache

    /// The streamer answers `http://0.0.0.0:<port>/`; AVPlayer wants a
    /// loopback host and the file's extension in the path.
    nonisolated static func playableLocalURL(serverURL: URL, filePath: URL) -> URL {
        var comps = URLComponents(url: serverURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        comps.scheme = "http"
        comps.host = "127.0.0.1"
        comps.path = "/" + filePath.lastPathComponent
        return comps.url ?? serverURL
    }

}

// MARK: - One stream

extension TorrentStreamSession {
    /// One `PTTorrentStreamer`, started at once; its readiness can be awaited
    /// later (a prepared stream is awaited only when its track comes up).
    @MainActor
    final class Stream {
        let streamer = PTTorrentStreamer()
        let infoHash: String
        private(set) var matcher: TrackFileMatcher
        private(set) var readyURL: URL?
        private(set) var failure: Error?
        var onStatus: ((Status) -> Void)?
        private var waiters: [CheckedContinuation<URL, Error>] = []

        init(magnet: String, infoHash: String, matcher: TrackFileMatcher, metadataTimeout: TimeInterval,
             rateLimit: Int32 = 0) {
            self.infoHash = infoHash
            self.matcher = matcher
            streamer.downloadDirectoryOverride = StreamCache.directory.path
            // One folder per torrent whatever magnet names it: the cache finds it again.
            streamer.directoryName = StreamCache.folderName(for: infoHash)
            streamer.downloadRateLimit = rateLimit
            // Audio: a small ready head, the tail only where the format keeps its index there.
            streamer.streamProfile = .audio

            DispatchQueue.main.asyncAfter(deadline: .now() + metadataTimeout) { [weak self] in
                guard let self, self.readyURL == nil, self.failure == nil, !self.streamer.hasMetadata else { return }
                self.streamer.cancelStreamingAndDeleteData(true)
                self.finish(.failure(StreamError.timedOut))
            }

            streamer.startStreaming(
                fromMultiTorrentFileOrMagnetLink: magnet,
                progress: { [weak self] status in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.onStatus?(Status(hasMetadata: self.streamer.hasMetadata,
                                              bufferingProgress: status.bufferingProgress,
                                              totalProgress: status.totalProgress,
                                              downloadSpeed: Int(status.downloadSpeed),
                                              seeds: Int(status.seeds), peers: Int(status.peers)))
                    }
                },
                readyToPlay: { [weak self] serverURL, filePath in
                    DispatchQueue.main.async {
                        self?.finish(.success(TorrentStreamSession.playableLocalURL(serverURL: serverURL, filePath: filePath)))
                    }
                },
                failure: { [weak self] error in
                    DispatchQueue.main.async { self?.finish(.failure(Self.mapped(error))) }
                },
                selectFileToStream: Self.selection(matcher))
        }

        /// Whether this stream streams (or will stream) `other`'s track.
        func matches(_ other: TrackFileMatcher) -> Bool { matcher.wanted == other.wanted }

        func waitUntilReady() async throws -> URL {
            if let readyURL { return readyURL }
            if let failure { throw failure }
            return try await withCheckedThrowingContinuation { waiters.append($0) }
        }

        /// Switches to the track's file inside this torrent. nil when the engine
        /// refuses for another reason than a missing file: start afresh.
        func switchFile(matcher: TrackFileMatcher) async throws -> URL? {
            // Another range of the image streamed (CUE): nothing to switch.
            if let readyURL, streamer.streamedFileIndex >= 0 {
                let names = streamer.torrentFileNames
                if let index = matcher.fileIndex(fileNames: names, fileSizes: names.map { _ in 0 }),
                   Int32(index) == streamer.streamedFileIndex,
                   case .image = matcher.location(streaming: index, fileNames: names) {
                    self.matcher = matcher
                    return readyURL
                }
            }
            let previous = (readyURL, failure)
            readyURL = nil
            failure = nil
            do {
                try streamer.switchToFile(
                    selection: Self.selection(matcher),
                    readyToPlay: { [weak self] serverURL, filePath in
                        DispatchQueue.main.async {
                            self?.finish(.success(TorrentStreamSession.playableLocalURL(serverURL: serverURL, filePath: filePath)))
                        }
                    },
                    failure: { [weak self] error in
                        DispatchQueue.main.async { self?.finish(.failure(Self.mapped(error))) }
                    })
            } catch {
                (readyURL, failure) = previous // the current file still streams
                let mapped = Self.mapped(error)
                if case StreamError.notInTorrent = mapped { throw mapped }
                return nil
            }
            self.matcher = matcher
            return try await waitUntilReady()
        }

        /// Downloads an upcoming track's file of this torrent at low priority.
        func prefetch(matcher: TrackFileMatcher) {
            guard streamer.hasMetadata else { return }
            let names = streamer.torrentFileNames
            guard let index = matcher.fileIndex(fileNames: names, fileSizes: names.map { _ in 0 }),
                  Int32(index) != streamer.streamedFileIndex else { return }
            streamer.prefetchFile(at: Int32(index))
        }

        func cancel(deleteData: Bool) {
            streamer.cancelStreamingAndDeleteData(deleteData)
            if readyURL == nil, failure == nil { finish(.failure(CancellationError())) }
        }

        private func finish(_ result: Result<URL, Error>) {
            switch result {
            case .success(let url): readyURL = url
            case .failure(let error): failure = error
            }
            let pending = waiters
            waiters.removeAll()
            pending.forEach { $0.resume(with: result) }
        }

        /// The selection block: runs on libtorrent's alerts thread, pure matcher only.
        nonisolated static func selection(_ matcher: TrackFileMatcher) -> PTTorrentStreamerSelection {
            { fileNames, fileSizes in
                let sizes = fileSizes.map { $0.int64Value }
                return matcher.fileIndex(fileNames: fileNames, fileSizes: sizes).map { Int32($0) } ?? PTTorrentStreamerNoFileIndex
            }
        }

        nonisolated static func mapped(_ error: Error) -> Error {
            let ns = error as NSError
            if ns.domain == PTTorrentStreamerErrorDomain, ns.code == PTTorrentStreamerError.noFileSelected.rawValue {
                return StreamError.notInTorrent
            }
            return StreamError.engine(ns.localizedDescription)
        }
    }
}
