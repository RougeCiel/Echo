import Foundation
import MonochromeKit

/// `PlayedSources` on disk (Application Support/Monochrome/played-sources.json).
@MainActor
final class PlayedSourcesStore {
    static let shared = PlayedSourcesStore()

    private(set) var sources: PlayedSources
    private var saveScheduled = false

    private nonisolated static var url: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("Monochrome", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("played-sources.json")
    }

    private init() {
        sources = (try? Data(contentsOf: Self.url)).flatMap { try? JSONDecoder().decode(PlayedSources.self, from: $0) } ?? PlayedSources()
    }

    func entry(for trackId: String) -> PlayedSources.Entry? { sources.entry(for: trackId) }

    func record(trackId: String, release: Release, listed: Track, candidate: TorrentCandidate) {
        sources.record(trackId: trackId, release: release, listed: listed, candidate: candidate)
        scheduleSave()
    }

    func forget(infoHash: String, releaseId: String) {
        sources.forget(infoHash: infoHash, releaseId: releaseId)
        scheduleSave()
    }

    /// Written a moment later, once for a burst of changes, off the main thread.
    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.saveScheduled = false
            let snapshot = self.sources
            DispatchQueue.global(qos: .utility).async {
                if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: Self.url, options: .atomic) }
            }
        }
    }
}
