import EchoKit
import Foundation

/// What is known of each track's tempo and energy (`TempoCache`), kept in
/// Application Support/Monochrome/track-tempo.json. Filled by AutoMix's
/// analyses of track middles, and by Deezer's track pages, asked lazily
/// when a page of tracks opens, at the mixes' pace (`MixStore.loader`).
@MainActor
final class TempoStore {
    static let shared = TempoStore()

    private(set) var cache: TempoCache

    private let url: URL
    private var saveTask: Task<Void, Never>?
    private var warmTask: Task<Void, Never>?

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

    var tempos: [String: TrackTempo] { cache.tracks }

    /// A measure of a track's middle (AutoMix).
    func record(_ sound: TrackSound, for id: String) {
        cache.record(sound, for: id)
        scheduleSave()
    }

    /// Asks Deezer for the tempo of the tracks it was never asked about,
    /// `warmLimit` at most. One page at a time: a new one stops the last.
    func warm(_ tracks: [Track]) {
        var seen = Set<String>()
        let ids = Array(tracks.map(\.id).filter { cache.needsDeezer($0) && seen.insert($0).inserted }.prefix(Self.warmLimit))
        guard !ids.isEmpty else { return }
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
