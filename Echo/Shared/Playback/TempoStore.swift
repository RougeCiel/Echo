import EchoKit
import Foundation

/// What is known of each track's tempo, energy and key (`TempoCache`), kept
/// in Application Support/Monochrome/track-tempo.json. Filled by AutoMix's
/// analyses and AutoMix DJ's, by Deezer's track pages, asked lazily when a
/// page of tracks opens, at the mixes' pace (`MixStore.loader`), and, as
/// Deezer knows the tempo of hardly any techno, by measuring its 30 s
/// excerpts here (`listen`).
@MainActor
final class TempoStore {
    static let shared = TempoStore()

    private(set) var cache: TempoCache

    private let url: URL
    private var saveTask: Task<Void, Never>?
    private var warmTask: Task<Void, Never>?
    /// Excerpts that could not be fetched or read since launch: they would keep the others waiting.
    private var missed = Set<String>()

    init(url: URL = TempoStore.defaultURL) {
        self.url = url
        cache = TempoCache.load(from: url)
    }

    nonisolated static let defaultURL: URL =
        LibraryStore.defaultURL.deletingLastPathComponent().appendingPathComponent("track-tempo.json")

    /// Deezer pages asked per page of tracks, at most: 50 s at the mixes' pace.
    static let warmLimit = 200
    /// Asked this many at a time: what was learned is kept if the page closes.
    private static let warmChunk = 8
    /// Excerpts heard for the keys per page of tracks, and in 24 hours, at
    /// most: some 20 MB and 60 MB.
    static let keyLimit = 40
    static let dailyKeys = 120

    var tempos: [String: TrackTempo] { cache.tracks }

    /// A measure of a track's middle (AutoMix).
    func record(_ sound: TrackSound, for id: String) {
        cache.record(sound, for: id)
        scheduleSave()
    }

    /// A track's key, from its file.
    func record(_ key: TrackKey, for id: String) {
        cache.record(key, for: id)
        scheduleSave()
    }

    /// Asks Deezer for the tempo of the tracks it was never asked about,
    /// `warmLimit` at most, then listens to a few excerpts for their keys.
    /// One page at a time: a new one stops the last.
    func warm(_ tracks: [Track]) {
        var seen = Set<String>()
        let ids = Array(tracks.map(\.id).filter { cache.needsDeezer($0) && seen.insert($0).inserted }.prefix(Self.warmLimit))
        let all = tracks.map(\.id)
        guard !ids.isEmpty || all.contains(where: cache.needsKey) else { return }
        warmTask?.cancel()
        let loader = MixStore.shared.loader
        warmTask = Task { [weak self] in
            var start = 0
            while start < ids.count {
                let chunk = Array(ids[start..<min(start + Self.warmChunk, ids.count)])
                guard let facts = await loader.audioFacts(ofTracks: chunk), let self, !Task.isCancelled else { return }
                let now = Date()
                for (id, f) in facts { self.cache.record(deezerBPM: f.bpm, gain: f.gain, for: id, at: now) }
                if !facts.isEmpty { self.scheduleSave() }
                start += chunk.count
            }
            guard let self, !Task.isCancelled else { return }
            _ = await self.hear(self.cache.keysToLearn(all.filter { !self.missed.contains($0) }, limit: Self.keyLimit, daily: Self.dailyKeys, now: Date()), limit: .seconds(120))
        }
    }

    /// Asks Deezer about these now, for a mix being made; false when nothing
    /// came (offline) or cancelled.
    func learn(_ ids: [String]) async -> Bool {
        guard let facts = await MixStore.shared.loader.audioFacts(ofTracks: ids), !facts.isEmpty else { return false }
        let now = Date()
        for (id, f) in facts { cache.record(deezerBPM: f.bpm, gain: f.gain, for: id, at: now) }
        scheduleSave()
        return true
    }

    /// Measures the tempo, energy and key of these on their 30 s excerpts
    /// (some 500 KB each), on Wi-Fi only; those left when `limit` is up wait
    /// for another time. False when nothing new came.
    func listen(_ ids: [String], limit: Duration) async -> Bool {
        await hear(ids.filter(cache.needsExcerpt), limit: limit)
    }

    /// The tempos of a mix to put in order: asked of Deezer (40 at most, some
    /// 5 s), then measured on the excerpts within `limit`, on Wi-Fi and within
    /// the day's `dailyKeys`.
    func learnTempos(_ ids: [String], limit: Duration) async {
        let unasked = Array(ids.filter(cache.needsDeezer).prefix(40))
        if !unasked.isEmpty { _ = await learn(unasked) }
        guard !Task.isCancelled else { return }
        let unheard = ids.filter { cache.needsExcerpt($0) && !missed.contains($0) }
        _ = await hear(cache.keysToLearn(unheard, limit: Self.keyLimit, daily: Self.dailyKeys, now: Date()), limit: limit)
    }

    private func hear(_ wanted: [String], limit: Duration) async -> Bool {
        let network = UploadControl.shared.network
        guard !network.isExpensive, !network.isConstrained else { return false }
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        var learned = false
        var start = 0
        while start < wanted.count, clock.now < deadline, !Task.isCancelled {
            let chunk = Array(wanted[start..<min(start + Self.warmChunk, wanted.count)])
            start += chunk.count
            guard let previews = await MixStore.shared.loader.previews(ofTracks: chunk) else { break }
            await withTaskGroup(of: (String, TrackSound?, TrackKey?, Bool).self) { group in
                for (id, url) in previews {
                    group.addTask {
                        // None: not asked again. Not fetched: another time.
                        guard let url else { return (id, nil, nil, true) }
                        let heard = await Self.measure(excerpt: url)
                        return (id, heard?.sound, heard?.key, heard != nil)
                    }
                }
                for await (id, sound, key, done) in group {
                    guard done else {
                        if !Task.isCancelled { missed.insert(id) }
                        continue
                    }
                    cache.record(excerpt: sound, key: key, for: id, at: Date())
                    learned = learned || sound != nil
                }
            }
            scheduleSave()
        }
        return learned
    }

    private nonisolated static func measure(excerpt url: URL) async -> (sound: TrackSound, key: TrackKey?)? {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.allowsExpensiveNetworkAccess = false
        guard let (file, response) = try? await URLSession.shared.download(for: request) else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        // AVAudioFile goes by the extension.
        let mp3 = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp3")
        guard (try? FileManager.default.moveItem(at: file, to: mp3)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: mp3) }
        guard let heard = AudioAnalyzer.analyze(file: mp3, from: 0, seconds: 30)?.analysis, let sound = TrackSound.measure(heard) else { return nil }
        return (sound, TrackKey([heard]))
    }

    // MARK: Storage

    private func scheduleSave() {
        saveTask?.cancel()
        let snapshot = cache
        let url = url
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            try? snapshot.save(to: url)
        }
    }

    /// Writes now (the app going to the background), if a write is waiting.
    func flush() {
        guard let saveTask else { return }
        saveTask.cancel()
        self.saveTask = nil
        try? cache.save(to: url)
    }
}
