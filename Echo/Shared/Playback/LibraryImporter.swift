import Foundation
import EchoKit

/// Brings music from elsewhere into `LibraryStore`: a library exported from
/// Spotify, Apple Music, YouTube Music or the web version (files), or a
/// playlist or album shared as a link. Every song is looked up in the
/// catalog, else on YouTube or SoundCloud: none is left out. Nothing needs
/// an account.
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
        /// Distinct songs by where they play from.
        var sources: [WebLibraryImport.Source: Int] = [:]
        /// Songs found nowhere yet, kept all the same.
        var unverified: [String] = []
        /// Playlists already there, brought up to date.
        var updated = 0
        /// Albums the catalog lacks, kept as playlists.
        var albumsAsPlaylists = 0
        /// The catalog stopped answering: nothing was added.
        var catalogFailed = false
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
            // Removed or private: YouTube no longer tells what they were.
            summary.unreadable.append(missingVideos == 1 ? "1 vidéo YouTube supprimée ou privée" : "\(missingVideos) vidéos YouTube supprimées ou privées")
        }
        summary.unreadable = read.unreadable + summary.unreadable
        phase = .finished(summary)
    }

    /// Looks the export up (catalog, then YouTube and SoundCloud), then adds
    /// it: the playlists an earlier import added are brought up to date,
    /// not added twice.
    private func match(_ export: WebLibraryExport) async -> Summary {
        let result = await lookUp(export)
        guard !result.catalogFailed else { return Self.catalogFailed }
        let (before, after, refreshed) = await apply(result)
        // What is new (a like replaced, an album playlist giving way are not losses).
        func added<T>(_ a: [T], _ b: [T], _ id: (T) -> String) -> Int { Set(a.map(id)).subtracting(b.map(id)).count }
        return Summary(tracks: added(after.likedTracks, before.likedTracks) { $0.item.id },
                       releases: added(after.savedReleases, before.savedReleases) { $0.item.id },
                       artists: added(after.followedArtists, before.followedArtists) { $0.item.id },
                       playlists: added(after.playlists, before.playlists) { $0.id.uuidString },
                       folders: added(after.folders, before.folders) { $0.id.uuidString },
                       missing: result.missing, sources: result.sources, unverified: result.unverified,
                       updated: refreshed, albumsAsPlaylists: result.albumsAsPlaylists)
    }

    /// Every item looked up: the catalog, then YouTube and SoundCloud.
    private func lookUp(_ export: WebLibraryExport) async -> WebLibraryImport {
        phase = .working("Recherche des titres", done: 0, total: 0)
        return await WebLibraryImport.run(export, catalog: Catalog.shared, fallback: ImportSources.fallback()) { done, total in
            await MainActor.run { LibraryImporter.shared.phase = .working("Recherche des titres", done: done, total: total) }
        }
    }

    /// Its songs would be taken for songs it lacks: nothing is added.
    private static let catalogFailed = Summary(title: "Le catalogue ne répond pas",
                                               note: "Rien n'a été ajouté. Réessayez dans un moment.", catalogFailed: true)

    /// Adds what an import found. A playlist an earlier import added is
    /// brought up to date (only added to when changed in Echo since); an
    /// album kept as a playlist that the catalog has now gives way to it,
    /// unless it was changed in Echo, as does an earlier copy of a playlist
    /// its service rewrites. Returns the library before and after,
    /// and how many playlists were updated.
    @discardableResult
    private func apply(_ found: WebLibraryImport) async -> (before: UserLibrary, after: UserLibrary, refreshed: Int) {
        let store = LibraryStore.shared
        let before = store.library
        phase = .working("Ajout à la bibliothèque", done: 0, total: 0)
        // Compared with a library of thousands of songs: away from the screen.
        let (result, refreshes, superseded) = await Task.detached(priority: .userInitiated) {
            var result = found
            result.adoptEarlierCopies(in: before)
            return (result, result.playlistsToRefresh(in: before), result.supersededPlaylists(in: before))
        }.value
        var refreshed = 0
        let offCatalog = Set(before.folders.first { $0.id == WebLibraryImport.offCatalogFolderId }?.playlistIds ?? [])
        let outdated = result.outdatedAlbumPlaylists.filter { id in
            offCatalog.contains(id) && before.playlists.contains { $0.id == id && !$0.isEditedSinceImport }
        }
        store.update {
            $0.mergeImported(likedTracks: result.likedTracks)
            $0.merge(savedReleases: result.savedReleases, followedArtists: result.followedArtists,
                     playlists: result.playlists, folders: result.folders)
            for r in refreshes where $0.refreshImported(r.id, with: r.tracks, addingOnly: r.addingOnly, foundSince: result.foundSince) { refreshed += 1 }
            for id in outdated + superseded { $0.deletePlaylist(id) }
            $0.adoptAddedDates(from: result.playlists)
        }
        store.flush()
        // What was just brought in tells new tastes: the mixes follow.
        MixStore.shared.tastesChanged()
        return (before, store.library, refreshed)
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
            note = "\(link.service.name) n'a montré que \(Format.number(page.tracks.count)) titres sur \(Format.number(declared))."
        }
        let tracks = page.tracks.map { song -> WebTrack in
            var track = WebTrack(title: song.title, artists: song.artists, duration: song.duration)
            track.videoId = song.videoId
            return track
        }

        // An album: saved as one when the catalog has it, else kept as a
        // playlist with the other albums it lacks.
        if link.kind == .album, let artist = page.author ?? page.tracks.first?.artists.first {
            let album = WebAlbum(id: "\(link.service.rawValue):\(link.id)", title: page.name, artistName: artist, tracks: tracks)
            let result = await lookUp(WebLibraryExport(albums: [album]))
            guard !result.catalogFailed else { return Self.catalogFailed }
            if let release = result.savedReleases.first?.item {
                // The songs the catalog's edition lacks are kept too.
                // An earlier import's playlist of it gives way.
                await apply(WebLibraryImport.only(playlistsOf: result))
                return save(release)
            }
            guard let kept = result.playlists.first, !kept.tracks.isEmpty else {
                return Summary(title: "Aucun titre de « \(page.name) » n'a été trouvé", found: 0, total: tracks.count, note: note)
            }
            let (before, _, refreshed) = await apply(result)
            let existed = before.playlists.contains { $0.id == kept.id } || refreshed > 0
            return Summary(title: existed ? "« \(page.name) » a été mis à jour" : "« \(page.name) » est dans vos albums hors catalogue",
                           playlists: existed ? 0 : 1, found: kept.tracks.count, total: tracks.count, playlistId: kept.id,
                           note: note, sources: result.sources, unverified: result.unverified)
        }

        // A playlist.
        let id = link.playlistId
        let export = WebLibraryExport(playlists: [WebPlaylist(id: id.uuidString, name: page.name, tracks: tracks,
                                                              notes: "Importée depuis \(link.service.name)")])
        let result = await lookUp(export)
        guard !result.catalogFailed else { return Self.catalogFailed }
        guard let found = result.playlists.first, !found.tracks.isEmpty else {
            return Summary(title: "Aucun titre de « \(page.name) » n'a été trouvé", found: 0, total: tracks.count,
                           note: note, missing: result.missing)
        }
        let (before, _, _) = await apply(result)
        let existing = before.playlists.contains { $0.id == id }
        return Summary(title: existing ? "« \(page.name) » a été mise à jour" : "« \(page.name) » est dans votre bibliothèque",
                       playlists: existing ? 0 : 1, found: found.tracks.count, total: tracks.count, playlistId: id,
                       note: note, missing: result.missing, sources: result.sources, unverified: result.unverified)
    }
}
