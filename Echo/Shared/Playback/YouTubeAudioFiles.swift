import Accelerate
import AVFoundation
import EchoKit
import Foundation
import os

private let log = Logger(subsystem: "com.monochrome", category: "youtube")

/// YouTube audio as local .m4a files, so it plays like a torrent's file:
/// equalizer tap, ReplayGain, AutoMix, crossfade, gapless, offline downloads.
///
/// The stream's HLS audio playlist is read, its segments downloaded in
/// parallel and joined (packed audio: ID3 stripped, one ADTS stream; fMP4:
/// init section then fragments), remuxed into MP4 without re-encoding
/// (passthrough export), its peak measured by decoding it, then exported
/// again with tags: title, artist, album, and ReplayGain from YouTube's
/// loudness (`ReplayGainTags.fromLoudness`), `moov` first.
///
/// Files live in Caches/Monochrome/YouTube/<videoId>.m4a (next to, not in,
/// `StreamCache.directory`, which deletes what is not a torrent folder), least
/// recently used out first beyond `limit`.
actor YouTubeAudioFiles {
    static let shared = YouTubeAudioFiles()

    enum Failure: Error, LocalizedError {
        case playlist(HLSMediaPlaylist.Failure)
        case http(status: Int)
        /// HTTP 403/410: the URLs expired, still after one refresh.
        case expired
        /// Segments that are neither ADTS (packed audio) nor fMP4 (MPEG-TS…).
        case unsupportedFormat
        case remux(String)
        case decode(String)
        /// The remuxed file has no audio track, or no length.
        case noAudio

        var errorDescription: String? {
            switch self {
            case .playlist(let failure): return "Playlist YouTube illisible (\(Self.describe(failure)))."
            case .http(let status): return "YouTube a répondu HTTP \(status)."
            case .expired: return "Les liens YouTube ont expiré."
            case .unsupportedFormat: return "Format audio YouTube non pris en charge."
            case .remux(let reason): return "Conversion en M4A impossible : \(reason)"
            case .decode(let reason): return "Lecture du fichier M4A impossible : \(reason)"
            case .noAudio: return "Le fichier YouTube ne contient pas d'audio."
            }
        }

        private static func describe(_ failure: HLSMediaPlaylist.Failure) -> String {
            switch failure {
            case .notAPlaylist: return "ce n'est pas une playlist"
            case .masterPlaylist: return "pas de piste audio seule"
            case .encrypted(let method): return "audio chiffré, \(method)"
            case .live: return "flux en direct"
            case .noSegments: return "aucun segment"
            case .unsupported: return "format non pris en charge"
            }
        }
    }

    /// Caches/Monochrome/YouTube.
    nonisolated static let directory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = caches.appendingPathComponent("Monochrome/YouTube", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// 300 MB: about 60 tracks of 5 MB (AAC 128 kbit/s).
    nonisolated static let defaultLimit: Int64 = 300 << 20
    /// Segments downloaded at once.
    nonisolated static let parallelDownloads = 6
    /// Retries per segment (after the first attempt).
    nonisolated static let retries = 2
    nonisolated static let requestTimeout: TimeInterval = 15

    /// Bytes kept on disk before the least recently used files go.
    private(set) var limit: Int64 = YouTubeAudioFiles.defaultLimit
    /// Videos playing or prepared: never pruned.
    private var inUse: Set<String> = []
    private var builds: [String: Build] = [:]

    private struct Build {
        let task: Task<URL, Error>
        /// The callers waiting: the build is cancelled when the last one is.
        var waiters: Set<UUID>
    }

    private let directory: URL
    private let session: URLSession
    /// Fresh URLs after a 403/410.
    private let refresh: @Sendable (Track) async -> YouTubeStream?

    init(directory: URL = YouTubeAudioFiles.directory,
         refresh: @escaping @Sendable (Track) async -> YouTubeStream? = { await YouTubeSource.shared.refreshedStream(for: $0) }) {
        self.directory = directory
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = Self.requestTimeout
        configuration.timeoutIntervalForResource = 120
        configuration.httpMaximumConnectionsPerHost = Self.parallelDownloads
        session = URLSession(configuration: configuration)
        self.refresh = refresh
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: Files

    /// Where a video's file is (whether or not it exists yet).
    nonisolated func fileURL(videoId: String) -> URL {
        directory.appendingPathComponent(Self.safeName(videoId)).appendingPathExtension("m4a")
    }

    /// The video's file when it is on disk, marked as just used (LRU).
    nonisolated func cachedFile(videoId: String) -> URL? {
        let url = fileURL(videoId: videoId)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    /// The track's file: the cached one, else built from `stream` (a few
    /// seconds at most). Concurrent calls for the same video share one build;
    /// it is cancelled when every caller is. On HTTP 403/410 the URLs are
    /// refreshed once (`YouTubeSource.refreshedStream`): the file is then named
    /// by the fresh stream's video id, normally the same.
    func file(for stream: YouTubeStream, track: Track) async throws -> URL {
        let id = stream.videoId
        if let cached = cachedFile(videoId: id) { return cached }
        if builds[id] == nil {
            builds[id] = Build(task: Task { try await self.build(stream, track: track) }, waiters: [])
        }
        let token = UUID()
        builds[id]?.waiters.insert(token)
        guard let task = builds[id]?.task else { throw CancellationError() }
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            Task { await self.abandon(id, token: token, task: task) }
        }
        if builds[id]?.task == task {
            builds[id] = nil
            if case .success(let url) = result { prune(keeping: [url.deletingPathExtension().lastPathComponent]) }
        }
        return try result.get()
    }

    private func abandon(_ id: String, token: UUID, task: Task<URL, Error>) {
        guard builds[id]?.task == task else { return }
        builds[id]?.waiters.remove(token)
        if builds[id]?.waiters.isEmpty == true {
            task.cancel()
            builds[id] = nil
        }
    }

    /// `file`, a video's file, tagged as `track` (title, artist, album): exported again
    /// without re-encoding, ReplayGain kept, when its tags differ (a file built for
    /// the player from a track without its album, or by another caller of the same
    /// build). The same URL; unchanged if that fails.
    func retag(_ file: URL, for track: Track) async {
        let asset = AVURLAsset(url: file)
        guard let items = try? await asset.load(.metadata) else { return }
        var current: [String] = []
        for id in [AVMetadataIdentifier.iTunesMetadataSongName, .iTunesMetadataArtist, .iTunesMetadataAlbum] {
            let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id).first
            current.append((try? await item?.load(.stringValue)) ?? "")
        }
        guard current != [track.title, track.artistLine, track.releaseTitle ?? ""] else { return }
        let head = (try? FileHandle(forReadingFrom: file)).flatMap { handle in
            defer { try? handle.close() }
            return try? handle.read(upToCount: 1 << 20)
        } ?? Data()
        let tags = ReplayGainTags.read(head) ?? ReplayGainTags()
        let work = workRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let tagged = work.appendingPathComponent("tagged.m4a")
            try await Self.export(asset, to: tagged, metadata: Self.metadata(track: track, tags: tags), fastStart: true)
            // A new file in its place: a copy linked elsewhere (a download) keeps its tags.
            _ = try FileManager.default.replaceItemAt(file, withItemAt: tagged)
            log.info("retagged \(file.deletingPathExtension().lastPathComponent, privacy: .public)")
        } catch {
            log.error("retag \(file.deletingPathExtension().lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Cache

    /// The videos playing or prepared (never pruned).
    func setInUse(_ videoIds: Set<String>) { inUse = videoIds }

    /// Sets the byte limit and prunes to it.
    func setLimit(_ bytes: Int64) {
        limit = max(0, bytes)
        prune()
    }

    /// Bytes of the files on disk (a file also linked elsewhere, e.g. into the downloads, is not counted).
    nonisolated func totalBytes() -> Int64 { entries().reduce(0) { $0 + $1.bytes } }

    /// Deletes the least recently used files until the rest fit in `limit`;
    /// never those in use, being built, or in `keeping`.
    func prune(keeping: Set<String> = []) {
        let keep = inUse.union(builds.keys).union(keeping)
        let all = entries()
        var total = all.reduce(0) { $0 + $1.bytes }
        for entry in all.sorted(by: { $0.lastUsed < $1.lastUsed }) where total > limit {
            guard !keep.contains(entry.videoId), entry.bytes > 0 else { continue }
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.bytes
            log.info("pruned \(entry.videoId, privacy: .public)")
        }
    }

    /// Deletes every file but those in use or being built.
    func clear() {
        let keep = inUse.union(builds.keys)
        for entry in entries() where !keep.contains(entry.videoId) {
            try? FileManager.default.removeItem(at: entry.url)
        }
    }

    /// At launch: removes half-built files, then prunes.
    func launchCleanup() {
        if builds.isEmpty { try? FileManager.default.removeItem(at: workRoot) }
        prune()
    }

    private struct Entry {
        let url: URL
        let videoId: String
        let bytes: Int64
        let lastUsed: Date
    }

    private nonisolated func entries() -> [Entry] {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys,
                                                                 options: .skipsHiddenFiles)) ?? []
        return urls.filter { $0.pathExtension == "m4a" }.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return nil }
            var info = stat()
            let linked = stat(url.path, &info) == 0 && info.st_nlink > 1
            return Entry(url: url, videoId: url.deletingPathExtension().lastPathComponent,
                         bytes: linked ? 0 : Int64(values.totalFileAllocatedSize ?? 0),
                         lastUsed: values.contentModificationDate ?? .distantPast)
        }
    }

    /// Video ids are [A-Za-z0-9_-]; anything else is dropped from the file name.
    private nonisolated static func safeName(_ videoId: String) -> String {
        let name = String(videoId.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
            .map(Character.init))
        return name.isEmpty ? "_" : name
    }

    // MARK: Build

    /// Hidden from `entries()`: one folder per build in progress.
    private nonisolated var workRoot: URL { directory.appendingPathComponent(".building", isDirectory: true) }

    private nonisolated func build(_ stream: YouTubeStream, track: Track) async throws -> URL {
        var stream = stream
        var refreshed = false
        while true {
            do {
                return try await assemble(stream, track: track)
            } catch Failure.expired where !refreshed {
                refreshed = true
                log.notice("\(stream.videoId, privacy: .public): URLs expired, refreshing")
                guard let fresh = await refresh(track) else { throw Failure.expired }
                try Task.checkCancellation()
                stream = fresh
            }
        }
    }

    private nonisolated func assemble(_ stream: YouTubeStream, track: Track) async throws -> URL {
        let id = stream.videoId
        let work = workRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let start = Date()

        let playlistData = try await fetch(HLSMediaPlaylist.Part(url: stream.url, duration: 0), headers: stream.headers)
        let playlist: HLSMediaPlaylist
        do {
            playlist = try HLSMediaPlaylist.parse(String(decoding: playlistData, as: UTF8.self), url: stream.url)
        } catch let failure as HLSMediaPlaylist.Failure {
            throw Failure.playlist(failure)
        }
        let parts = try await download(playlist.parts, headers: stream.headers)
        try Task.checkCancellation()
        let downloaded = Date()

        let source: URL
        var joined = Data(capacity: parts.reduce(0) { $0 + $1.count })
        if playlist.isFragmentedMP4 {
            parts.forEach { joined.append($0) }
            source = work.appendingPathComponent("source.mp4")
        } else {
            let payloads = parts.map(PackedAudio.strippingID3)
            guard let first = payloads.first(where: { !$0.isEmpty }), PackedAudio.isADTS(first) else { throw Failure.unsupportedFormat }
            payloads.forEach { joined.append($0) }
            source = work.appendingPathComponent("source.aac")
        }
        try joined.write(to: source)
        joined = Data()

        // The raw ADTS stream misreports its length: only the MP4 is measured and played.
        let plain = work.appendingPathComponent("plain.m4a")
        try await Self.export(AVURLAsset(url: source), to: plain, metadata: [], fastStart: false)
        let remuxed = Date()
        let (peak, duration) = try await Self.measure(plain)
        let measured = Date()

        let tags = ReplayGainTags.fromLoudness(stream.loudness, peak: Double(peak))
        let tagged = work.appendingPathComponent("tagged.m4a")
        try await Self.export(AVURLAsset(url: plain), to: tagged, metadata: Self.metadata(track: track, tags: tags), fastStart: true)
        try Task.checkCancellation()

        let destination = fileURL(videoId: id)
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: tagged)
        } else {
            try fm.moveItem(at: tagged, to: destination)
        }
        let bytes = (try? fm.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? 0
        let ms = { (from: Date, to: Date) in Int(to.timeIntervalSince(from) * 1000) }
        log.notice("""
            file \(id, privacy: .public): \(playlist.segments.count, privacy: .public) segments, \
            \(String(format: "%.2f", duration), privacy: .public) s (playlist \(String(format: "%.1f", playlist.duration), privacy: .public) s), \
            \(bytes, privacy: .public) B, gain \(tags.trackGain.map { ReplayGainTags.gainText($0) } ?? "none", privacy: .public), \
            peak \(ReplayGainTags.peakText(Double(peak)), privacy: .public); download \(ms(start, downloaded), privacy: .public) ms, \
            remux \(ms(downloaded, remuxed), privacy: .public) ms, peak \(ms(remuxed, measured), privacy: .public) ms, \
            total \(ms(start, Date()), privacy: .public) ms
            """)
        if abs(duration - playlist.duration) > max(3, 0.02 * playlist.duration) {
            log.error("file \(id, privacy: .public): \(duration, privacy: .public) s, its playlist says \(playlist.duration, privacy: .public) s")
        }
        return destination
    }

    /// The parts in order, `parallelDownloads` at a time.
    private nonisolated func download(_ parts: [HLSMediaPlaylist.Part], headers: [String: String]) async throws -> [Data] {
        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            var results = [Data?](repeating: nil, count: parts.count)
            var next = 0
            while next < min(Self.parallelDownloads, parts.count) {
                let index = next
                group.addTask { (index, try await self.fetch(parts[index], headers: headers)) }
                next += 1
            }
            while let (index, data) = try await group.next() {
                results[index] = data
                if next < parts.count {
                    let index = next
                    group.addTask { (index, try await self.fetch(parts[index], headers: headers)) }
                    next += 1
                }
            }
            return results.compactMap { $0 }
        }
    }

    /// One part, retried `retries` times; 403/410 is `Failure.expired` at once.
    private nonisolated func fetch(_ part: HLSMediaPlaylist.Part, headers: [String: String]) async throws -> Data {
        var lastError: Error = Failure.http(status: 0)
        for attempt in 0...Self.retries {
            try Task.checkCancellation()
            var request = URLRequest(url: part.url, timeoutInterval: Self.requestTimeout)
            headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
            if let range = part.rangeHeader { request.setValue(range, forHTTPHeaderField: "Range") }
            do {
                let (data, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 403 || status == 410 { throw Failure.expired }
                if (200..<300).contains(status), !data.isEmpty { return data }
                lastError = Failure.http(status: status)
            } catch let error as Failure {
                throw error
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
            if attempt < Self.retries { try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 300_000_000) }
        }
        throw lastError
    }

    // MARK: AVFoundation

    /// A passthrough export to M4A (no re-encoding). `fastStart`: `moov` before the audio.
    private static func export(_ asset: AVURLAsset, to url: URL, metadata: [AVMetadataItem], fastStart: Bool) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw Failure.remux("pas de session d'export")
        }
        session.metadata = metadata
        session.shouldOptimizeForNetworkUse = fastStart
        if #available(iOS 18, tvOS 18, macOS 15, *) {
            do {
                try await session.export(to: url, as: .m4a)
            } catch {
                try Task.checkCancellation()
                throw Failure.remux(error.localizedDescription)
            }
        } else {
            session.outputURL = url
            session.outputFileType = .m4a
            await withTaskCancellationHandler {
                await session.export()
            } onCancel: {
                session.cancelExport()
            }
            try Task.checkCancellation()
            guard session.status == .completed else {
                throw Failure.remux(session.error?.localizedDescription ?? "statut \(session.status.rawValue)")
            }
        }
    }

    /// The highest absolute sample (decoded to Float32) and the length.
    private static func measure(_ url: URL) async throws -> (peak: Float, duration: TimeInterval) {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw Failure.noAudio }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw Failure.noAudio }
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) } catch { throw Failure.decode(error.localizedDescription) }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw Failure.decode(reader.error?.localizedDescription ?? "startReading") }
        var peak: Float = 0
        while let buffer = output.copyNextSampleBuffer() {
            if Task.isCancelled {
                reader.cancelReading()
                throw CancellationError()
            }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let total = CMBlockBufferGetDataLength(block)
            var offset = 0
            while offset < total {
                var length = 0
                var pointer: UnsafeMutablePointer<CChar>?
                guard CMBlockBufferGetDataPointer(block, atOffset: offset, lengthAtOffsetOut: &length, totalLengthOut: nil,
                                                  dataPointerOut: &pointer) == kCMBlockBufferNoErr,
                      let pointer, length > 0 else { break }
                let count = length / MemoryLayout<Float>.size
                if count > 0 {
                    var chunkPeak: Float = 0
                    pointer.withMemoryRebound(to: Float.self, capacity: count) { vDSP_maxmgv($0, 1, &chunkPeak, vDSP_Length(count)) }
                    peak = max(peak, chunkPeak)
                }
                offset += length
            }
        }
        guard reader.status == .completed else { throw Failure.decode(reader.error?.localizedDescription ?? "status \(reader.status.rawValue)") }
        return (peak, duration)
    }

    /// Title, artist, album, and ReplayGain as iTunes freeform atoms
    /// (----:com.apple.iTunes:replaygain_track_gain…), which `ReplayGainTags` reads back.
    static func metadata(track: Track, tags: ReplayGainTags) -> [AVMetadataItem] {
        func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            return item
        }
        func freeform(_ name: String, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.keySpace = AVMetadataKeySpace(rawValue: "itlk") // iTunes long form; no SDK constant
            item.key = "com.apple.iTunes.\(name)" as NSString
            item.value = value as NSString
            return item
        }
        var items = [item(.iTunesMetadataSongName, track.title), item(.iTunesMetadataArtist, track.artistLine)]
        if let album = track.releaseTitle, !album.isEmpty { items.append(item(.iTunesMetadataAlbum, album)) }
        items += tags.fields.map { freeform($0.name, $0.value) }
        return items
    }
}
