import Foundation
import EchoKit

/// Brings music from elsewhere into `LibraryStore`: a library exported from
/// Spotify, Apple Music, YouTube Music or the web version (files), or a
/// playlist or album shared as a link. Every song is looked up in the
/// catalog; nothing needs an account.
@MainActor
@Observable
final class LibraryImporter {
    static let shared = LibraryImporter()

    struct Summary: Equatable {
        /// « « Soirée » est dans votre bibliothèque » for a link.
        var title: String?
        var tracks = 0, releases = 0, artists = 0, playlists = 0, folders = 0
        /// Songs found for the one playlist a link brought (of `total`).
        var found: Int?
        var total: Int?
        /// The playlist a link made or updated, to open it.
        var playlistId: UUID?
        /// What the service did not show (Spotify: 100 tracks at most).
        var note: String?
        var missing: [String] = []
        var unreadable: [String] = []
    }

    enum Phase: Equatable {
        case idle
        /// What is being done, and how far along when it counts.
        case working(String, done: Int, total: Int)
        case finished(Summary)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    /// The import sheet is shown.
    var isPresented = false
    /// « Voir la playlist »: the Bibliothèque opens it once the sheet is gone.
    var playlistToOpen: UUID?
    var isRunning: Bool { if case .working = phase { return true } else { return false } }

    private let reader = ServiceLinkReader()

    /// Opens the sheet on its choices (a finished import is cleared).
    func present() {
        if !isRunning { phase = .idle }
        isPresented = true
    }

    func reset() { if !isRunning { phase = .idle } }

    // MARK: Files

    func importFiles(_ urls: [URL]) {
        guard !isRunning, !urls.isEmpty else { return }
        phase = .working("Lecture des fichiers", done: 0, total: 0)
        Task { await runFiles(urls) }
    }

    private func runFiles(_ urls: [URL]) async {
        let files = urls.compactMap { url -> ServiceExport.File? in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return (try? Data(contentsOf: url)).map { ServiceExport.File(name: url.lastPathComponent, data: $0) }
        }
        var read = ServiceExport.read(files)
        guard !read.export.isEmpty else {
            phase = .failed(files.count > 1
                ? "Aucun de ces fichiers n'est un export reconnu. Les formats lus sont décrits sous « Comment exporter »."
                : "Ce fichier n'est pas un export reconnu. Les formats lus sont décrits sous « Comment exporter ».")
            return
        }
        var missingVideos = 0
        let ids = Array(read.videoIds)
        if !ids.isEmpty {
            phase = .working("Lecture des titres YouTube", done: 0, total: ids.count)
            let titles = await YouTubeTitles().titles(for: ids) { done, total in
                await MainActor.run { LibraryImporter.shared.phase = .working("Lecture des titres YouTube", done: done, total: total) }
            }
            (read.export, missingVideos) = ServiceExport.naming(read.export, with: titles)
        }
        var summary = await match(read.export)
        if missingVideos > 0 {
            summary.missing.append(missingVideos == 1 ? "1 vidéo YouTube indisponible" : "\(missingVideos) vidéos YouTube indisponibles")
        }
        summary.unreadable = read.unreadable
        phase = .finished(summary)
    }

    /// Looks the export up in the catalog, then adds what was found.
    private func match(_ export: WebLibraryExport) async -> Summary {
        phase = .working("Recherche dans le catalogue", done: 0, total: 0)
        let result = await WebLibraryImport.run(export, catalog: Catalog.shared) { done, total in
            await MainActor.run { LibraryImporter.shared.phase = .working("Recherche dans le catalogue", done: done, total: total) }
        }
        let store = LibraryStore.shared
        let before = store.library
        store.update {
            $0.merge(likedTracks: result.likedTracks, savedReleases: result.savedReleases, followedArtists: result.followedArtists,
                     playlists: result.playlists, folders: result.folders)
        }
        store.flush()
        let after = store.library
        return Summary(tracks: after.likedTracks.count - before.likedTracks.count,
                       releases: after.savedReleases.count - before.savedReleases.count,
                       artists: after.followedArtists.count - before.followedArtists.count,
                       playlists: after.playlists.count - before.playlists.count,
                       folders: after.folders.count - before.folders.count,
                       missing: result.missing)
    }

    // MARK: Apple Music on this device

    #if os(iOS)
    /// The Music app's library on this iPhone or iPad: its playlists, its
    /// albums and its favourite songs, looked up in the catalog.
    func importAppleMusic() {
        guard !isRunning else { return }
        phase = .working("Accès à la bibliothèque Apple Music", done: 0, total: 0)
        Task {
            guard await AppleMusicLibrary.authorize() else {
                phase = .failed("Echo n'a pas accès à votre bibliothèque Apple Music. Autorisez-le dans Réglages › Apps › Echo › Contenus multimédias et Apple Music, puis réessayez.")
                return
            }
            phase = .working("Lecture de la bibliothèque Apple Music", done: 0, total: 0)
            let export = await Task.detached(priority: .userInitiated) { AppleMusicLibrary.export() }.value
            guard !export.isEmpty else {
                phase = .failed("La bibliothèque Apple Music de cet appareil ne contient ni playlist ni album. Avec la synchronisation de la bibliothèque activée dans Réglages › Apps › Musique, ceux de votre compte y apparaissent.")
                return
            }
            phase = .finished(await match(export))
        }
    }
    #endif

    // MARK: Links

    func importLink(_ text: String) {
        guard !isRunning else { return }
        phase = .working("Lecture du lien", done: 0, total: 0)
        Task { await runLink(text) }
    }

    private func runLink(_ text: String) async {
        do {
            var link = ServiceLink(text: text)
            if link == nil, let short = ServiceLink.isShortLink(text) { link = try await reader.resolve(short: short) }
            guard let link else {
                phase = .failed("Ce lien n'est pas celui d'une playlist ou d'un album Spotify, Apple Music, YouTube Music ou Deezer.")
                return
            }
            phase = .finished(link.service == .deezer ? try await deezer(link) : try await service(link))
        } catch ServiceLinkError.offline {
            phase = .failed("Pas de connexion. Réessayez une fois en ligne.")
        } catch {
            phase = .failed("Ce lien n'a pas pu être lu. La playlist est peut-être privée : rendez-la publique, ou exportez-la en fichier.")
        }
    }

    /// The catalog's own playlist or album: nothing to look up.
    private func deezer(_ link: ServiceLink) async throws -> Summary {
        let catalog = Catalog.shared
        do {
            if link.kind == .album { return save(try await catalog.release(id: link.id)) }
            let playlist = try await catalog.playlist(id: link.id)
            let tracks = try await catalog.playlistTracks(id: link.id)
            let store = LibraryStore.shared
            var saved: Playlist?
            store.update { saved = $0.save(playlist, tracks: tracks) }
            store.flush()
            return Summary(title: "« \(playlist.title) » est dans votre bibliothèque", found: saved?.tracks.count,
                           total: tracks.count, playlistId: saved?.id)
        } catch let error as URLError where error.code == .notConnectedToInternet {
            throw ServiceLinkError.offline
        }
    }

    private func save(_ release: Release) -> Summary {
        let store = LibraryStore.shared
        let had = store.library.isSaved(release: release.id)
        store.update { $0.merge(savedReleases: [Saved(release, addedAt: Date())]) }
        store.flush()
        return Summary(title: had ? "« \(release.title) » était déjà dans vos albums" : "« \(release.title) » est dans vos albums",
                       releases: had ? 0 : 1)
    }

    /// Another service's page, read, then looked up song by song.
    private func service(_ link: ServiceLink) async throws -> Summary {
        let page = try await reader.read(link)
        var note: String?
        if link.service == .spotify, page.tracks.count >= 100 {
            note = "Sans compte, Spotify ne montre que les 100 premiers titres. Pour une playlist plus longue, importez-la en fichier."
        } else if let declared = page.declaredCount, declared > page.tracks.count {
            note = "\(link.service.name) n'a montré que \(page.tracks.count) titres sur \(declared)."
        }
        let tracks = page.tracks.map { WebTrack(title: $0.title, artists: $0.artists, duration: $0.duration) }

        // An album: saved as one when the catalog has it.
        if link.kind == .album, let artist = page.author ?? page.tracks.first?.artists.first {
            phase = .working("Recherche dans le catalogue", done: 0, total: 0)
            if let release = try? await Catalog.shared.matchRelease(title: page.name, artist: artist) { return save(release) }
        }

        // A playlist (or an album the catalog does not have as one).
        let id = link.playlistId
        let export = WebLibraryExport(playlists: [WebPlaylist(id: id.uuidString, name: page.name, tracks: tracks,
                                                              notes: "Importée depuis \(link.service.name)")])
        phase = .working("Recherche dans le catalogue", done: 0, total: tracks.count)
        let result = await WebLibraryImport.run(export, catalog: Catalog.shared) { done, total in
            await MainActor.run { LibraryImporter.shared.phase = .working("Recherche dans le catalogue", done: done, total: total) }
        }
        guard let found = result.playlists.first, !found.tracks.isEmpty else {
            return Summary(title: "Aucun titre de « \(page.name) » n'a été trouvé", found: 0, total: tracks.count,
                           note: note, missing: result.missing)
        }
        let store = LibraryStore.shared
        let existing = store.library.playlists.contains { $0.id == id }
        store.update {
            // Imported again: its tracks are brought up to date.
            if existing { $0.replaceTracks(of: id, with: found.tracks) } else { $0.merge(playlists: [found]) }
        }
        store.flush()
        return Summary(title: existing ? "« \(page.name) » a été mise à jour" : "« \(page.name) » est dans votre bibliothèque",
                       playlists: existing ? 0 : 1, found: found.tracks.count, total: tracks.count, playlistId: id,
                       note: note, missing: result.missing)
    }
}
