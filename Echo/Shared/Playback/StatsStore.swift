import EchoKit
import Foundation
import Observation

/// The listening recap's numbers: time heard and listens, fed by the player
/// as it plays, saved next to the library. Nothing leaves the device.
@MainActor
@Observable
final class StatsStore {
    static let shared = StatsStore()

    /// What the views show: the live numbers as of the last save, so that a
    /// view on screen is not redrawn at every tick of the player.
    private(set) var stats: ListeningStats

    @ObservationIgnored private var live: ListeningStats
    /// What the other devices heard (`SyncCenter`), added to what is shown.
    @ObservationIgnored private var others: ListeningStats?
    @ObservationIgnored private let url: URL
    @ObservationIgnored private var current: Track?
    @ObservationIgnored private var heardCurrent: TimeInterval = 0
    @ObservationIgnored private var counted = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init(url: URL = StatsStore.defaultURL) {
        self.url = url
        live = ListeningStats.load(from: url)
        stats = live
    }

    nonisolated static let defaultURL: URL =
        LibraryStore.defaultURL.deletingLastPathComponent().appendingPathComponent("listening-stats.json")

    /// Adds the library's history once, so the recap starts with something.
    func seedIfNeeded() {
        guard !live.seeded else { return }
        live.seed(from: LibraryStore.shared.library.history)
        flush()
    }

    // MARK: Playback

    func trackStarted(_ track: Track) {
        current = track
        heardCurrent = 0
        counted = false
    }

    /// Heard time while playing (seeks excluded by the caller).
    func heard(_ seconds: TimeInterval) {
        guard let track = current, seconds > 0 else { return }
        let now = Date()
        live.heard(track, seconds: seconds, at: now)
        heardCurrent += seconds
        if !counted, heardCurrent >= ListeningStats.threshold(for: track.duration) {
            counted = true
            live.countPlay(track, at: now)
        }
        scheduleSave()
    }

    /// What a DJ transition left out of a track: not a sign of dislike.
    func mixedOut(_ track: Track, seconds: TimeInterval) {
        live.mixedOut(track, seconds: seconds, at: Date())
        scheduleSave()
    }

    /// What this device heard itself: what it hands the others.
    var own: ListeningStats { live }

    func setOthers(_ stats: ListeningStats?) {
        guard stats != others else { return }
        others = stats
        self.stats = stats.map { live.adding($0) } ?? live
    }

    func reset() {
        live.reset()
        current = nil
        flush()
    }

    // MARK: Storage

    /// A save a few seconds after the first change: the player ticks often.
    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Shows and writes the numbers now (the recap opening, the app leaving).
    /// `synchronously` writes before returning: at quit a detached task may never run.
    func flush(synchronously: Bool = false) {
        saveTask?.cancel()
        saveTask = nil
        stats = others.map { live.adding($0) } ?? live
        let snapshot = live
        let url = url
        if synchronously {
            try? snapshot.save(to: url)
        } else {
            Task.detached(priority: .utility) { try? snapshot.save(to: url) }
        }
    }
}
