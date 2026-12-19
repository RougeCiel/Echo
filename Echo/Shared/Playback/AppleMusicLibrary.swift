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

    /// Its playlists (the favourite songs' as liked tracks), and its albums
    /// with three of their songs or all of them, as in a Mac's export.
    static func export() -> WebLibraryExport {
        var export = WebLibraryExport()
        for case let playlist as MPMediaPlaylist in MPMediaQuery.playlists().collections ?? [] {
            guard !playlist.playlistAttributes.contains(.genius), let name = playlist.name, !name.isEmpty else { continue }
            let tracks = playlist.items.compactMap(track)
            guard !tracks.isEmpty else { continue }
            if ServiceExport.isLikedList(name) {
                export.tracks += tracks
            } else {
                let notes = playlist.descriptionText.flatMap { $0.isEmpty ? nil : $0 }
                export.playlists.append(WebPlaylist(name: name, tracks: tracks, notes: notes))
            }
        }
        for album in MPMediaQuery.albums().collections ?? [] {
            guard let item = album.representativeItem, let title = item.albumTitle, !title.isEmpty,
                  !item.isCompilation else { continue }
            let count = album.items.count, total = item.albumTrackCount
            guard count >= 3 || (total > 1 && count >= total) else { continue }
            let added = album.items.map(\.dateAdded).max()
            export.albums.append(WebAlbum(title: title, artistName: item.albumArtist ?? item.artist, addedAt: added))
        }
        export.albums.sort { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }
        return export
    }

    private static func track(_ item: MPMediaItem) -> WebTrack? {
        guard let title = item.title, !title.isEmpty, item.mediaType.contains(.music) else { return nil }
        let artist = item.artist ?? item.albumArtist
        return WebTrack(title: title, artists: artist.map { [$0] } ?? [],
                        duration: item.playbackDuration > 0 ? item.playbackDuration : nil, addedAt: item.dateAdded)
    }
}
#endif
