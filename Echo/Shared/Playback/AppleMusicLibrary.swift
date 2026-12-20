#if os(iOS)
import EchoKit
import Foundation
import MediaPlayer

/// The Music app's library on this device, read with MediaPlayer: no
/// account, no entitlement, only the listener's permission.
enum AppleMusicLibrary {
    static func authorize() async -> Bool {
        switch MPMediaLibrary.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { c in
                MPMediaLibrary.requestAuthorization { c.resume(returning: $0 == .authorized) }
            }
        default: return false
        }
    }

    /// Loved songs ("J'aime"), the listener's own playlists (not the smart
    /// ones the app keeps: recently added, most played, favourites), albums
    /// with three of their songs or all of them, every other song in a
    /// playlist « Autres titres d'Apple Music », and the artists of two
    /// loved songs or albums at least.
    static func export() -> WebLibraryExport {
        var export = WebLibraryExport()
        let songs = MPMediaQuery.songs().items ?? []

        // Loved: MediaPlayer's `likedState` (2 loved, 3 "suggest less").
        let loved = songs.filter(isLoved)
        export.tracks = loved.compactMap(track).sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }

        var folders: [UInt64: (name: String, children: [String])] = [:]
        var parents: [(child: String, parent: UInt64)] = []
        for case let playlist as MPMediaPlaylist in MPMediaQuery.playlists().collections ?? [] {
            guard let name = playlist.name?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { continue }
            let attributes = playlist.playlistAttributes
            if attributes.contains(.smart) || attributes.contains(.genius) {
                // The favourites' list, when `likedState` is missing from this system.
                if ServiceExport.isLikedList(name), export.tracks.isEmpty { export.tracks = playlist.items.compactMap(track) }
                continue
            }
            let id = stableId(playlist.persistentID)
            if (playlist.value(forProperty: "isFolder") as? Bool) == true {
                folders[playlist.persistentID] = (name, [])
                continue
            }
            let tracks = playlist.items.compactMap(track)
            guard !tracks.isEmpty else { continue }
            let notes = playlist.descriptionText.flatMap { $0.isEmpty ? nil : $0 } ?? "Importée depuis Apple Music"
            export.playlists.append(WebPlaylist(id: id, name: name, tracks: tracks, notes: notes))
            if let parent = (playlist.value(forProperty: "parentPersistentID") as? NSNumber)?.uint64Value, parent != 0 {
                parents.append((id, parent))
            }
        }
        for (child, parent) in parents { folders[parent]?.children.append(child) }
        export.folders = folders.compactMap { pid, folder in
            folder.children.isEmpty ? nil : WebFolder(id: stableId(pid), name: folder.name, playlistIds: folder.children)
        }

        var covered = Set(loved.map(\.persistentID))
        for case let playlist as MPMediaPlaylist in MPMediaQuery.playlists().collections ?? []
        where !playlist.playlistAttributes.contains(.smart) && !playlist.playlistAttributes.contains(.genius) {
            covered.formUnion(playlist.items.map(\.persistentID))
        }
        for album in MPMediaQuery.albums().collections ?? [] {
            guard let item = album.representativeItem, let title = item.albumTitle, !title.isEmpty,
                  !item.isCompilation else { continue }
            let count = album.items.count, total = item.albumTrackCount
            guard count >= 3 || (total > 1 && count >= total) else { continue }
            let added = album.items.map(\.dateAdded).max()
            // Its songs come along: kept as a playlist when the catalog lacks the album.
            let songs = album.items.sorted { ($0.discNumber, $0.albumTrackNumber) < ($1.discNumber, $1.albumTrackNumber) }
            export.albums.append(WebAlbum(id: "apple-album:\(album.persistentID)", title: title,
                                          artistName: item.albumArtist ?? item.artist, addedAt: added,
                                          tracks: songs.compactMap(track)))
            covered.formUnion(album.items.map(\.persistentID))
        }
        export.albums.sort { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }

        // The rest of the library (a song or two of an album, compilations):
        // nothing left behind.
        let others = songs.filter { !covered.contains($0.persistentID) }
            .sorted { $0.dateAdded > $1.dateAdded }
            .compactMap(track)
        if !others.isEmpty {
            export.playlists.append(WebPlaylist(id: WebLibraryImport.appleOtherSongsPlaylistId, name: "Autres titres d'Apple Music",
                                                tracks: others, notes: WebLibraryImport.appleOtherSongsNotes))
        }

        export.followArtistsLovedAtLeast = 2
        return export
    }

    private static func isLoved(_ item: MPMediaItem) -> Bool {
        (item.value(forProperty: "likedState") as? NSNumber)?.intValue == 2
    }

    /// The same id at each import, so a second one finds the first's playlists.
    static func stableId(_ persistentID: MPMediaEntityPersistentID) -> String {
        let hex = String(format: "%016llx", persistentID)
        return "A11E0000-0000-4000-\(hex.prefix(4))-\(hex.dropFirst(4))".uppercased()
    }

    private static func track(_ item: MPMediaItem) -> WebTrack? {
        guard let title = item.title, !title.isEmpty,
              item.mediaType.contains(.music) || item.mediaType.contains(.musicVideo) else { return nil }
        let line = item.artist ?? item.albumArtist ?? ""
        // The whole credit first ("Simon & Garfunkel"), then each name.
        let credits = WebLibraryImport.credits(line)
        let artists = line.isEmpty ? [] : [line] + (credits.count > 1 ? credits : [])
        // Its own id: two songs of one name and artist (two albums' "Intro") stay two.
        var song = WebTrack(id: "apple:\(item.persistentID)", title: title, artistName: artists.first,
                            otherArtists: Array(artists.dropFirst()),
                            duration: item.playbackDuration > 0 ? item.playbackDuration : nil, addedAt: item.dateAdded)
        song.releaseTitle = item.albumTitle.flatMap { $0.isEmpty ? nil : $0 }
        return song
    }
}
#endif
