import Foundation
import MonochromeKit

/// Imports the web version's library export into `LibraryStore`.
@MainActor
@Observable
final class LibraryImporter {
    static let shared = LibraryImporter()

    struct Summary: Equatable {
        var tracks = 0, releases = 0, artists = 0, playlists = 0, folders = 0
        var missing: [String] = []
    }

    enum Phase: Equatable {
        case idle
        case matching(done: Int, total: Int)
        case finished(Summary)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    var isRunning: Bool { if case .matching = phase { return true } else { return false } }

    func start(_ url: URL) {
        guard !isRunning else { return }
        phase = .matching(done: 0, total: 0)
        Task { await run(url) }
    }

    func reset() { if !isRunning { phase = .idle } }

    private func run(_ url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let export: WebLibraryExport
        do {
            export = try WebLibraryExport.decode(try Data(contentsOf: url))
        } catch {
            phase = .failed("Ce fichier n'est pas un export de bibliothèque de Monochrome.")
            return
        }
        guard !export.isEmpty else {
            phase = .failed("La bibliothèque exportée est vide.")
            return
        }
        let result = await WebLibraryImport.run(export, catalog: Catalog.shared) { done, total in
            await MainActor.run { LibraryImporter.shared.phase = .matching(done: done, total: total) }
        }
        let store = LibraryStore.shared
        let before = store.library
        store.update {
            $0.merge(likedTracks: result.likedTracks, savedReleases: result.savedReleases, followedArtists: result.followedArtists,
                     playlists: result.playlists, folders: result.folders)
        }
        store.flush()
        let after = store.library
        phase = .finished(Summary(tracks: after.likedTracks.count - before.likedTracks.count,
                                  releases: after.savedReleases.count - before.savedReleases.count,
                                  artists: after.followedArtists.count - before.followedArtists.count,
                                  playlists: after.playlists.count - before.playlists.count,
                                  folders: after.folders.count - before.folders.count,
                                  missing: result.missing))
    }
}
