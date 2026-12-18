import Foundation
import EchoKit

/// `YouTubeOnlyTracks` on disk (Application Support/Monochrome/youtube-only.json).
@MainActor
final class YouTubeOnlyStore {
    static let shared = YouTubeOnlyStore()

    private(set) var tracks: YouTubeOnlyTracks
    private var saveScheduled = false

    private nonisolated static var url: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("Monochrome", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("youtube-only.json")
    }

    private init() {
        tracks = (try? Data(contentsOf: Self.url)).flatMap { try? JSONDecoder().decode(YouTubeOnlyTracks.self, from: $0) }
            ?? YouTubeOnlyTracks()
    }

    func entry(for trackId: String) -> YouTubeOnlyTracks.Entry? { tracks.entry(for: trackId) }

    func record(trackId: String, stream: YouTubeStream) {
        tracks.record(trackId: trackId, videoId: stream.videoId, title: stream.title, codec: stream.codecLabel)
        scheduleSave()
    }

    func forget(trackId: String) {
        if tracks.forget(trackId: trackId) { scheduleSave() }
    }

    /// Written a moment later, once for a burst of changes, off the main thread.
    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.saveScheduled = false
            let snapshot = self.tracks
            DispatchQueue.global(qos: .utility).async {
                if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: Self.url, options: .atomic) }
            }
        }
    }
}
