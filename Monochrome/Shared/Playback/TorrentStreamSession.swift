import Foundation
import MonochromeKit
import PopcornTorrent

/// One torrent stream at a time, PopcornTime style: every stream gets a NEW
/// `PTTorrentStreamer` (a streamer keeps its selected file for good and must
/// never be reused), and starting one cancels the previous. Main thread only.
///
/// The next track of the same album switches files inside the running torrent
/// (`switchToFile`: same peers, same metadata) instead of adding it again, and
/// is prefetched while the current one plays.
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
        case cancelled
        case engine(String)

        var errorDescription: String? {
            switch self {
            case .notInTorrent: return "Le torrent ne contient pas ce titre."
            case .timedOut: return "Aucun pair ne répond pour ce torrent."
            case .cancelled: return "Lecture annulée."
            case .engine(let message): return message
            }
        }
    }

    private(set) var streamer: PTTorrentStreamer?
    /// Info-hash of the torrent `streamer` runs.
    private(set) var currentInfoHash: String?

    /// Where torrent data goes: Caches/Monochrome/Streams on every platform.
    static let storageDirectory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = caches.appendingPathComponent("Monochrome/Streams", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// Streams the file of `wanted` from `magnet` and returns the local URL to
    /// give AVPlayer (`http://127.0.0.1:<port>/<file name>`, so AVFoundation
    /// sees the extension). Fails with `.notInTorrent` when the torrent does
    /// not hold the track, `.timedOut` when its metadata never arrives.
    func start(magnet: String, infoHash: String, matcher: TrackFileMatcher, metadataTimeout: TimeInterval = 25,
               onStatus: @escaping (Status) -> Void) async throws -> URL {
        // Same torrent (the album's next track): switch files in place.
        if let streamer, currentInfoHash == infoHash.uppercased(), streamer.hasMetadata,
           let url = try await switchFile(of: streamer, matcher: matcher) {
            return url
        }
        cancel(deleteData: false)
        let streamer = PTTorrentStreamer()
        streamer.downloadDirectoryOverride = Self.storageDirectory.path
        self.streamer = streamer
        currentInfoHash = infoHash.uppercased()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                var finished = false
                let finish: (Result<URL, Error>) -> Void = { result in
                    guard !finished else { return }
                    finished = true
                    continuation.resume(with: result)
                }

                // No metadata (no peers) after the timeout: give up on this torrent.
                DispatchQueue.main.asyncAfter(deadline: .now() + metadataTimeout) { [weak streamer] in
                    guard let streamer, !finished, !streamer.hasMetadata else { return }
                    streamer.cancelStreamingAndDeleteData(true)
                    finish(.failure(StreamError.timedOut))
                }

                streamer.startStreaming(
                    fromMultiTorrentFileOrMagnetLink: magnet,
                    progress: { [weak streamer] status in
                        let hasMetadata = streamer?.hasMetadata ?? false
                        DispatchQueue.main.async {
                            onStatus(Status(hasMetadata: hasMetadata,
                                            bufferingProgress: status.bufferingProgress,
                                            totalProgress: status.totalProgress,
                                            downloadSpeed: Int(status.downloadSpeed),
                                            seeds: Int(status.seeds), peers: Int(status.peers)))
                        }
                    },
                    readyToPlay: { serverURL, filePath in
                        DispatchQueue.main.async {
                            finish(.success(Self.playableLocalURL(serverURL: serverURL, filePath: filePath)))
                        }
                    },
                    failure: { error in
                        DispatchQueue.main.async {
                            let ns = error as NSError
                            if ns.domain == PTTorrentStreamerErrorDomain, ns.code == PTTorrentStreamerError.noFileSelected.rawValue {
                                finish(.failure(StreamError.notInTorrent))
                            } else {
                                finish(.failure(StreamError.engine(ns.localizedDescription)))
                            }
                        }
                    },
                    selectFileToStream: { fileNames, fileSizes in
                        // libtorrent's alerts thread: pure matcher only.
                        let sizes = fileSizes.map { $0.int64Value }
                        if let index = matcher.fileIndex(fileNames: fileNames, fileSizes: sizes) {
                            return Int32(index)
                        }
                        return PTTorrentStreamerNoFileIndex
                    })
            }
        } onCancel: {
            Task { @MainActor [weak streamer] in streamer?.cancelStreamingAndDeleteData(false) }
        }
    }

    /// Switches the running streamer to the track's file. nil when the engine
    /// refuses the switch for another reason than a missing file: start afresh.
    private func switchFile(of streamer: PTTorrentStreamer, matcher: TrackFileMatcher) async throws -> URL? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL?, Error>) in
            var finished = false
            let finish: (Result<URL?, Error>) -> Void = { result in
                guard !finished else { return }
                finished = true
                continuation.resume(with: result)
            }
            do {
                try streamer.switchToFile(
                    selection: { fileNames, fileSizes in
                        let sizes = fileSizes.map { $0.int64Value }
                        return matcher.fileIndex(fileNames: fileNames, fileSizes: sizes).map { Int32($0) } ?? PTTorrentStreamerNoFileIndex
                    },
                    readyToPlay: { serverURL, filePath in
                        DispatchQueue.main.async { finish(.success(Self.playableLocalURL(serverURL: serverURL, filePath: filePath))) }
                    },
                    failure: { error in
                        DispatchQueue.main.async { finish(.failure(StreamError.engine(error.localizedDescription))) }
                    })
            } catch {
                let ns = error as NSError
                if ns.domain == PTTorrentStreamerErrorDomain, ns.code == PTTorrentStreamerError.noFileSelected.rawValue {
                    finish(.failure(StreamError.notInTorrent))
                } else {
                    finish(.success(nil))
                }
            }
        }
    }

    /// Downloads the file of an upcoming track of the running torrent at low
    /// priority, so the switch to it starts from data on disk.
    func prefetch(matcher: TrackFileMatcher, infoHash: String) {
        guard let streamer, currentInfoHash == infoHash.uppercased(), streamer.hasMetadata else { return }
        let names = streamer.torrentFileNames
        guard let index = matcher.fileIndex(fileNames: names, fileSizes: names.map { _ in 0 }),
              Int32(index) != streamer.streamedFileIndex else { return }
        streamer.prefetchFile(at: Int32(index))
    }

    func cancel(deleteData: Bool) {
        streamer?.cancelStreamingAndDeleteData(deleteData)
        streamer = nil
        currentInfoHash = nil
    }

    /// The streamer answers `http://0.0.0.0:<port>/`; AVPlayer wants a
    /// loopback host and the file's extension in the path.
    nonisolated static func playableLocalURL(serverURL: URL, filePath: URL) -> URL {
        var comps = URLComponents(url: serverURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        comps.scheme = "http"
        comps.host = "127.0.0.1"
        comps.path = "/" + filePath.lastPathComponent
        return comps.url ?? serverURL
    }

    /// Deletes the stream data left by earlier runs: rename aside, then delete
    /// in the background (PopcornTime's two-phase purge, never blocks launch).
    static func purgeLeftovers() {
        let fm = FileManager.default
        let dir = storageDirectory
        let aside = dir.deletingLastPathComponent().appendingPathComponent("purged-\(UUID().uuidString)")
        guard let items = try? fm.contentsOfDirectory(atPath: dir.path), !items.isEmpty,
              (try? fm.moveItem(at: dir, to: aside)) != nil else { return }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        DispatchQueue.global(qos: .background).async {
            try? FileManager.default.removeItem(at: aside)
            // Older purges interrupted by a quit.
            let parent = aside.deletingLastPathComponent()
            for name in (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? [] where name.hasPrefix("purged-") {
                try? FileManager.default.removeItem(at: parent.appendingPathComponent(name))
            }
        }
    }
}
