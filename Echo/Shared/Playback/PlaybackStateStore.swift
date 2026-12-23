import Foundation
import EchoKit

/// The queue and position (`PlaybackSnapshot`) in Application
/// Support/Monochrome/playback-state.json: not in Caches, which the system
/// may empty, nor in UserDefaults, too small on tvOS for a long queue.
@MainActor
final class PlaybackStateStore {
    static let shared = PlaybackStateStore()

    /// Serial: an older write never lands after a newer one.
    private let io = DispatchQueue(label: "Echo.playbackState", qos: .utility)

    private nonisolated static let url: URL =
        LibraryStore.defaultURL.deletingLastPathComponent().appendingPathComponent("playback-state.json")

    /// What was saved last time (at launch, before anything plays).
    func load() -> PlaybackSnapshot? {
        (try? Data(contentsOf: Self.url)).flatMap(PlaybackSnapshot.decode)
    }

    /// Writes `snapshot` off the main thread (`synchronously` at quit); nil
    /// removes the file: nothing to come back.
    func save(_ snapshot: PlaybackSnapshot?, synchronously: Bool = false) {
        let write: @Sendable () -> Void = {
            let url = Self.url
            guard let snapshot else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? snapshot.encoded() { try? data.write(to: url, options: .atomic) }
        }
        if synchronously { io.sync(execute: write) } else { io.async(execute: write) }
    }

    /// Waits for the writes under way (at quit).
    func finishWrites() { io.sync {} }
}
