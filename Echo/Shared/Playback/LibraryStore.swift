import Foundation
#if os(tvOS)
import TVServices
#endif
import EchoKit
import Observation

/// The listener's library (`UserLibrary`), kept in Application
/// Support/Monochrome/library.json. Saved shortly after each change.
@MainActor
@Observable
final class LibraryStore {
    static let shared = LibraryStore()

    private(set) var library: UserLibrary
    /// Tracks waiting for a playlist to be picked (the sheet at the root).
    var pendingPlaylistTracks: [Track]?
    /// The name « Nouvelle playlist » suggests for them (an album's title).
    var pendingPlaylistName: String?
    /// « Importer » chosen in the playlist editor: the Bibliothèque opens its file picker.
    var requestsImport = false

    @ObservationIgnored private let url: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init(url: URL = LibraryStore.defaultURL) {
        self.url = url
        library = UserLibrary.load(from: url)
    }

    nonisolated static let defaultURL: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("Monochrome", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("user-library.json")
    }()

    func update(_ change: (inout UserLibrary) -> Void) {
        change(&library)
        scheduleSave()
    }

    func isLiked(_ track: Track) -> Bool { library.isLiked(track.id) }
    func toggleLike(_ track: Track) { update { $0.toggleLike(track) } }

    /// Opens the playlist picker; `name` is suggested for a new playlist.
    func addToPlaylist(_ tracks: [Track], name: String? = nil) {
        pendingPlaylistName = name
        pendingPlaylistTracks = tracks
    }

    /// The library merged with other devices' (`SyncCenter`).
    func replace(with synced: UserLibrary) {
        guard synced != library else { return }
        library = synced
        scheduleSave()
    }

    private func scheduleSave() {
        SyncCenter.shared.localChanged()
        DJPreparation.shared.follow(library)
        saveTask?.cancel()
        let snapshot = library
        let url = url
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            try? snapshot.save(to: url)
            #if os(tvOS)
            if TopShelfSnapshot.make(from: snapshot).save() { TVTopShelfContentProvider.topShelfContentDidChange() }
            #endif
        }
    }

    /// Writes now (the app going to the background). On iOS and macOS only
    /// if a write is waiting: the Mac flushes both on leaving the active
    /// phase and at quit, and the library is large.
    func flush() {
        #if !os(tvOS)
        guard saveTask != nil else { return }
        #endif
        saveTask?.cancel()
        saveTask = nil
        try? library.save(to: url)
        #if os(tvOS)
        if TopShelfSnapshot.make(from: library).save() { TVTopShelfContentProvider.topShelfContentDidChange() }
        #endif
    }
}
