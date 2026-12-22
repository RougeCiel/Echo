import Foundation

/// A liked track, a saved release or a followed artist, with when it was added.
public struct Saved<Item: Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
    public var item: Item
    public var addedAt: Date

    public init(_ item: Item, addedAt: Date = Date()) {
        self.item = item
        self.addedAt = addedAt
    }
}

/// A followed artist: enough to show a card and open the page.
public struct FollowedArtist: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var avatarURL: URL?

    public init(id: String, name: String, avatarURL: URL? = nil) {
        self.id = id
        self.name = name
        self.avatarURL = avatarURL
    }
}

/// A track that was played, and when.
public struct HistoryEntry: Codable, Hashable, Sendable {
    public var track: Track
    public var playedAt: Date

    public init(track: Track, playedAt: Date = Date()) {
        self.track = track
        self.playedAt = playedAt
    }
}

/// Where a playlist came from when it was not made by hand. Every field is optional and
/// unknown keys are ignored: it must stay a struct of optionals (never an enum with payloads),
/// or a file written by a later build would make `UserLibrary.load` set the whole library aside.
public struct PlaylistSource: Codable, Hashable, Sendable {
    /// The catalog playlist it is a copy of.
    public var catalogId: String?
    public var curator: String?
    public var pictureURL: URL?
    /// The mix it was saved from (`PersonalMix.Kind` raw value, or "wish").
    public var mix: String?

    public init(catalogId: String? = nil, curator: String? = nil, pictureURL: URL? = nil, mix: String? = nil) {
        self.catalogId = catalogId
        self.curator = curator
        self.pictureURL = pictureURL
        self.mix = mix
    }
}

/// A playlist made in the app. A track may appear more than once.
public struct Playlist: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var tracks: [Track]
    public var createdAt: Date
    public var updatedAt: Date
    /// nil: made by hand, as is every playlist of older files. Synthesized
    /// Codable leaves a nil source out, so those are written as before.
    public var source: PlaylistSource?
    /// The listener's description (« Description » in the app); nil when
    /// there is none, as in every older file. Synthesized Codable leaves it
    /// out when nil, and older builds ignore the key.
    public var notes: String?

    /// When an import last wrote it (nil: never). Edited since: the
    /// listener's, an import only adds to it.
    public var importedAt: Date?
    /// The songs its source had at the last import: a song the listener
    /// removed since is not added back.
    public var importedTrackIds: [String]?
    /// When each song joined the library it was imported from, by track id;
    /// nil when its source did not say (or an older build imported it).
    public var addedDates: [String: Date]?

    public init(id: UUID = UUID(), name: String, notes: String? = nil, tracks: [Track] = [], createdAt: Date = Date(),
                source: PlaylistSource? = nil) {
        self.id = id
        self.name = name
        self.notes = notes
        self.tracks = tracks
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.source = source
    }

    /// The catalog's cover of a saved catalog playlist; nil: show `artworkURLs`.
    public var coverURL: URL? { source?.pictureURL }
    public var isHandMade: Bool { source == nil }
    /// The year a playlist sums up, from its name (« Replay 2026 », « 2024 »,
    /// « Été 2019 »); the last one of several, nil when it names none.
    public func year(now: Date = Date()) -> Int? {
        let current = Calendar(identifier: .gregorian).component(.year, from: now)
        return name.split(whereSeparator: { !$0.isNumber })
            .compactMap { $0.count == 4 ? Int($0) : nil }
            .filter { (2000...current).contains($0) }.max()
    }
    /// Changed in Echo since its last import (or never imported).
    public var isEditedSinceImport: Bool { importedAt.map { updatedAt.timeIntervalSince($0) > 1 } ?? true }

    /// The covers to show for it: the first distinct ones, up to four.
    public var artworkURLs: [URL] { Self.covers(of: tracks) }

    public var duration: TimeInterval { tracks.reduce(0) { $0 + $1.duration } }

    /// The first distinct covers of `tracks`, up to four (a 2×2 mosaic).
    public static func covers(of tracks: [Track]) -> [URL] {
        var seen = Set<URL>()
        return tracks.compactMap(\.artworkURL).filter { seen.insert($0).inserted }.prefix(4).map { $0 }
    }

    /// The initials of a generated cover: the first letter or digit of the
    /// first two words that have one, uppercased (« Les titres du moment »
    /// → « LT », « 🎉 Soirée » → « S »); empty for a blank name.
    public static func initials(of name: String) -> String {
        let words = name.split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "·" })
        let letters = words.compactMap { $0.first { $0.isLetter || $0.isNumber } }
        return letters.prefix(2).map { String($0).uppercased() }.joined()
    }

    /// Text kept as a description: trimmed, nil when blank.
    static func cleanNotes(_ notes: String?) -> String? {
        guard let trimmed = notes?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// How the library's playlists are listed.
public enum PlaylistOrder: String, CaseIterable, Sendable {
    /// Last changed first (made, added to, renamed).
    case recent
    /// By name, as Finder sorts (« énergie » with the E).
    case name
    /// Last made first.
    case created
}

/// A folder or a playlist, as the library lists them.
public enum LibraryEntry: Identifiable, Hashable, Sendable {
    case folder(PlaylistFolder)
    case playlist(Playlist)

    public var id: UUID {
        switch self {
        case .folder(let f): return f.id
        case .playlist(let p): return p.id
        }
    }

    public var playlist: Playlist? {
        if case .playlist(let p) = self { return p }
        return nil
    }
}

/// A folder of playlists. A playlist is in one folder at most.
public struct PlaylistFolder: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var playlistIds: [UUID]
    public var createdAt: Date
    /// Its last rename or change of playlists; nil in older files (its
    /// creation then). The latest copy wins a synchronisation.
    public var updatedAt: Date?

    public init(id: UUID = UUID(), name: String, playlistIds: [UUID] = [], createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.playlistIds = playlistIds
        self.createdAt = createdAt
    }

    public var modifiedAt: Date { updatedAt ?? createdAt }
}

/// The listener's own library: liked tracks, saved releases, followed artists,
/// listening history and playlists. Newest first everywhere, saved as JSON.
public struct UserLibrary: Codable, Equatable, Sendable {
    public static let historyLimit = 500
    /// Playing the same track again within this time does not add a new entry.
    public static let historyMergeWindow: TimeInterval = 30 * 60

    public private(set) var likedTracks: [Saved<Track>] = []
    public private(set) var savedReleases: [Saved<Release>] = []
    public private(set) var followedArtists: [Saved<FollowedArtist>] = []
    public private(set) var history: [HistoryEntry] = []
    public private(set) var playlists: [Playlist] = []
    /// Newest first.
    public private(set) var folders: [PlaylistFolder] = []
    /// Pinned playlists and folders, shown first; latest pin first.
    public private(set) var pinned: [UUID] = []
    /// When `pinned` last changed (nil: never, or an older file).
    public private(set) var pinsUpdatedAt: Date?
    /// What was removed, and when, so a synchronisation does not bring it
    /// back from another device: "track:<id>", "release:<id>",
    /// "artist:<id>", "playlist:<uuid>", "folder:<uuid>".
    public private(set) var removed: [String: Date] = [:]
    /// The history was cleared then: older plays from other devices stay out.
    public private(set) var historyClearedAt: Date?

    public init() {}

    // MARK: Likes

    public func isLiked(_ trackId: String) -> Bool { likedTracks.contains { $0.item.id == trackId } }

    /// Likes or unlikes; returns whether the track is now liked.
    @discardableResult
    public mutating func toggleLike(_ track: Track, at date: Date = Date()) -> Bool {
        if let i = likedTracks.firstIndex(where: { $0.item.id == track.id }) {
            likedTracks.remove(at: i)
            removed["track:\(track.id)"] = date
            return false
        }
        likedTracks.insert(Saved(track, addedAt: date), at: 0)
        return true
    }

    // MARK: Releases

    public func isSaved(release id: String) -> Bool { savedReleases.contains { $0.item.id == id } }

    /// Saves without the track list (the page fetches it again).
    @discardableResult
    public mutating func toggleSave(_ release: Release, at date: Date = Date()) -> Bool {
        if let i = savedReleases.firstIndex(where: { $0.item.id == release.id }) {
            savedReleases.remove(at: i)
            removed["release:\(release.id)"] = date
            return false
        }
        var stored = release
        stored.tracks = []
        savedReleases.insert(Saved(stored, addedAt: date), at: 0)
        return true
    }

    // MARK: Artists

    public func isFollowing(_ artistId: String) -> Bool { followedArtists.contains { $0.item.id == artistId } }

    @discardableResult
    public mutating func toggleFollow(_ artist: FollowedArtist, at date: Date = Date()) -> Bool {
        if let i = followedArtists.firstIndex(where: { $0.item.id == artist.id }) {
            followedArtists.remove(at: i)
            removed["artist:\(artist.id)"] = date
            return false
        }
        followedArtists.insert(Saved(artist, addedAt: date), at: 0)
        return true
    }

    // MARK: History

    /// Adds a play at the top. The same track played again shortly after its
    /// last entry moves that entry up instead of adding one.
    public mutating func recordPlay(_ track: Track, at date: Date = Date()) {
        if let i = history.firstIndex(where: { $0.track.id == track.id }),
           date.timeIntervalSince(history[i].playedAt) < Self.historyMergeWindow {
            history.remove(at: i)
        }
        history.insert(HistoryEntry(track: track, playedAt: date), at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
    }

    public mutating func clearHistory(at date: Date = Date()) {
        history.removeAll()
        historyClearedAt = date
    }

    /// Gives a cover to the saved copies of a track kept without one (liked,
    /// history, playlists); true when one changed.
    @discardableResult
    public mutating func fillArtwork(_ url: URL, forTrack id: String) -> Bool {
        var changed = false
        for i in likedTracks.indices where likedTracks[i].item.id == id && likedTracks[i].item.artworkURL == nil {
            likedTracks[i].item = likedTracks[i].item.withArtwork(url); changed = true
        }
        for i in history.indices where history[i].track.id == id && history[i].track.artworkURL == nil {
            history[i].track = history[i].track.withArtwork(url); changed = true
        }
        for p in playlists.indices {
            for t in playlists[p].tracks.indices where playlists[p].tracks[t].id == id && playlists[p].tracks[t].artworkURL == nil {
                playlists[p].tracks[t] = playlists[p].tracks[t].withArtwork(url); changed = true
            }
        }
        return changed
    }

    /// The latest plays, each track once.
    public func recentTracks(limit: Int) -> [Track] {
        var seen = Set<String>()
        var result: [Track] = []
        for entry in history where seen.insert(entry.track.id).inserted {
            result.append(entry.track)
            if result.count == limit { break }
        }
        return result
    }

    // MARK: Playlists

    public func playlist(id: UUID) -> Playlist? { playlists.first { $0.id == id } }

    /// The saved copy of a catalog playlist, if any.
    public func playlist(catalogId: String) -> Playlist? { playlists.first { $0.source?.catalogId == catalogId } }

    /// `notes`: the description, trimmed; blank, none. `id`: the draft's, so
    /// the generated cover keeps its colour (a fresh one if already taken).
    @discardableResult
    public mutating func createPlaylist(id: UUID = UUID(), named name: String, notes: String? = nil, tracks: [Track] = [],
                                        source: PlaylistSource? = nil, at date: Date = Date()) -> Playlist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let freeId = self.playlist(id: id) == nil ? id : UUID()
        let playlist = Playlist(id: freeId, name: trimmed.isEmpty ? defaultPlaylistName : trimmed,
                                notes: Playlist.cleanNotes(notes), tracks: tracks, createdAt: date, source: source)
        playlists.insert(playlist, at: 0)
        return playlist
    }

    /// New name and description (« Modifier la playlist »): a blank name
    /// keeps the old one, a blank description removes it.
    public mutating func editPlaylist(_ id: UUID, name: String, notes: String?, at date: Date = Date()) {
        guard let current = playlist(id: id) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let newName = trimmed.isEmpty ? current.name : trimmed
        let newNotes = Playlist.cleanNotes(notes)
        // Nothing changed: it keeps its place among the recent ones.
        guard newName != current.name || newNotes != current.notes else { return }
        edit(id, at: date) { p in
            p.name = newName
            p.notes = newNotes
        }
    }

    /// Copies a catalog playlist, once: saving it again returns the existing
    /// copy. A snapshot in the catalog's order, refreshed only by `replaceTracks`.
    @discardableResult
    public mutating func save(_ catalog: CatalogPlaylist, tracks: [Track], at date: Date = Date()) -> Playlist {
        if let existing = playlist(catalogId: catalog.id) { return existing }
        let source = PlaylistSource(catalogId: catalog.id, curator: catalog.curator, pictureURL: catalog.pictureURL)
        return createPlaylist(named: catalog.title, tracks: tracks, source: source, at: date)
    }

    /// New tracks for a playlist ("Mettre à jour depuis Deezer"): its id,
    /// name, folder, pin and source stay, and it stays where it is.
    public mutating func replaceTracks(of id: UUID, with tracks: [Track], at date: Date = Date()) {
        edit(id, at: date) { $0.tracks = tracks }
    }

    /// An import brings a playlist up to date: its songs replaced, or, when
    /// the listener changed it since, only the new ones added; the songs it
    /// holds are brought up to date either way (`ImportedSongs`).
    /// Returns whether it changed.
    @discardableResult
    public mutating func refreshImported(_ id: UUID, with tracks: [Track], addingOnly: Bool,
                                         foundSince: [String: Track] = [:], at date: Date = Date()) -> Bool {
        guard let old = playlists.first(where: { $0.id == id }) else { return false }
        if addingOnly {
            let songs = ImportedSongs(updating: old, from: tracks, foundSince: foundSince)
            guard songs.tracks != old.tracks else { return false }
            // Still the listener's: its import date is left as it was.
            edit(id, at: date) { p in
                p.tracks = songs.tracks
                p.importedTrackIds = tracks.map(\.id)
            }
        } else {
            guard tracks != old.tracks else { return false }
            edit(id, at: date) { p in
                p.tracks = tracks
                p.importedAt = date
                p.importedTrackIds = tracks.map(\.id)
            }
        }
        return true
    }

    /// The playlists an import wrote: their own dates are the import's, and
    /// say nothing of when their songs were liked. Older imports left no
    /// `importedAt`, but gave all their playlists the same instant, which two
    /// made by hand never share.
    public var importedPlaylists: Set<UUID> {
        var instants: [Date: Int] = [:]
        for p in playlists { for date in Set([p.createdAt, p.updatedAt]) { instants[date, default: 0] += 1 } }
        let albums = Set(folders.first { $0.id == WebLibraryImport.offCatalogFolderId }?.playlistIds ?? [])
        return Set(playlists.filter { p in
            p.isHandMade && (p.importedAt != nil || albums.contains(p.id)
                || p.id.uuidString == WebLibraryImport.appleOtherSongsPlaylistId || (instants[p.createdAt] ?? 0) > 1 || (instants[p.updatedAt] ?? 0) > 1)
        }.map(\.id))
    }

    /// The dates an import read for the songs of its playlists, also given to
    /// the playlists it left as they were. Not an edit: `updatedAt` stays.
    public mutating func adoptAddedDates(from imported: [Playlist]) {
        for new in imported {
            guard let dates = new.addedDates, let i = playlists.firstIndex(where: { $0.id == new.id }) else { continue }
            playlists[i].addedDates = (playlists[i].addedDates ?? [:]).merging(dates) { _, new in new }
        }
    }

    /// « Playlist 1 », « Playlist 2 »… the first number not taken.
    public var defaultPlaylistName: String {
        let names = Set(playlists.map(\.name))
        var n = playlists.count + 1
        for i in 1...(playlists.count + 1) where !names.contains("Playlist \(i)") { n = i; break }
        return "Playlist \(n)"
    }

    public mutating func renamePlaylist(_ id: UUID, to name: String, at date: Date = Date()) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        edit(id, at: date) { $0.name = trimmed }
    }

    public mutating func deletePlaylist(_ id: UUID, at date: Date = Date()) {
        playlists.removeAll { $0.id == id }
        removed["playlist:\(id)"] = date
        for i in folders.indices where folders[i].playlistIds.contains(id) {
            folders[i].playlistIds.removeAll { $0 == id }
            folders[i].updatedAt = date
        }
        if pinned.contains(id) {
            pinned.removeAll { $0 == id }
            pinsUpdatedAt = date
        }
    }

    /// Appends, and moves the playlist to the top.
    public mutating func add(_ tracks: [Track], to id: UUID, at date: Date = Date()) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        var playlist = playlists.remove(at: i)
        playlist.tracks += tracks
        playlist.updatedAt = date
        // Each on its own date: the others of the list were not added today.
        var dates = playlist.addedDates ?? [:]
        for t in tracks { dates[t.id] = max(dates[t.id] ?? .distantPast, date) }
        if !tracks.isEmpty { playlist.addedDates = dates }
        playlists.insert(playlist, at: 0)
    }

    public mutating func removeTracks(at offsets: IndexSet, from id: UUID, at date: Date = Date()) {
        edit(id, at: date) { p in
            for i in offsets.sorted(by: >) where p.tracks.indices.contains(i) { p.tracks.remove(at: i) }
        }
    }

    public mutating func moveTracks(from source: IndexSet, to destination: Int, in id: UUID, at date: Date = Date()) {
        edit(id, at: date) { p in
            let moving = source.sorted().filter { p.tracks.indices.contains($0) }
            let items = moving.map { p.tracks[$0] }
            let target = destination - moving.filter { $0 < destination }.count
            for i in moving.reversed() { p.tracks.remove(at: i) }
            p.tracks.insert(contentsOf: items, at: min(max(target, 0), p.tracks.count))
        }
    }

    /// What the library lists: the pins first (latest pin first), then the
    /// folders, then the playlists in no folder, each in `order`.
    public func playlistEntries(order: PlaylistOrder) -> [LibraryEntry] {
        var pinnedEntries: [LibraryEntry] = []
        for id in pinned {
            if let folder = folder(id: id) {
                pinnedEntries.append(.folder(folder))
            } else if let playlist = playlist(id: id) {
                pinnedEntries.append(.playlist(playlist))
            }
        }
        let pins = Set(pinned)
        let folderList = sortedFolders(folders.filter { !pins.contains($0.id) }, by: order)
        let playlistList = Self.sorted(loosePlaylists.filter { !pins.contains($0.id) }, by: order)
        return pinnedEntries + folderList.map(LibraryEntry.folder) + playlistList.map(LibraryEntry.playlist)
    }

    /// Playlists in `order`; ties keep a stable order (by id).
    public static func sorted(_ playlists: [Playlist], by order: PlaylistOrder) -> [Playlist] {
        playlists.sorted { a, b in
            switch order {
            case .recent where a.updatedAt != b.updatedAt: return a.updatedAt > b.updatedAt
            case .created where a.createdAt != b.createdAt: return a.createdAt > b.createdAt
            case .name:
                let c = a.name.localizedStandardCompare(b.name)
                if c != .orderedSame { return c == .orderedAscending }
            default: break
            }
            return a.id.uuidString < b.id.uuidString
        }
    }

    private func sortedFolders(_ list: [PlaylistFolder], by order: PlaylistOrder) -> [PlaylistFolder] {
        // A folder is as recent as its latest playlist.
        func recency(_ f: PlaylistFolder) -> Date {
            playlists(in: f.id).map(\.updatedAt).reduce(f.createdAt, max)
        }
        return list.sorted { a, b in
            switch order {
            case .recent:
                let (ra, rb) = (recency(a), recency(b))
                if ra != rb { return ra > rb }
            case .created where a.createdAt != b.createdAt: return a.createdAt > b.createdAt
            case .name:
                let c = a.name.localizedStandardCompare(b.name)
                if c != .orderedSame { return c == .orderedAscending }
            default: break
            }
            return a.id.uuidString < b.id.uuidString
        }
    }

    // MARK: Folders

    public func folder(id: UUID) -> PlaylistFolder? { folders.first { $0.id == id } }

    /// The folder holding the playlist, if any.
    public func folder(containing playlistId: UUID) -> PlaylistFolder? {
        folders.first { $0.playlistIds.contains(playlistId) }
    }

    /// The folder's playlists, in the library's order.
    public func playlists(in folderId: UUID) -> [Playlist] {
        guard let ids = folder(id: folderId).map({ Set($0.playlistIds) }) else { return [] }
        return playlists.filter { ids.contains($0.id) }
    }

    /// Playlists in no folder.
    public var loosePlaylists: [Playlist] {
        let filed = Set(folders.flatMap(\.playlistIds))
        return playlists.filter { !filed.contains($0.id) }
    }

    @discardableResult
    public mutating func createFolder(named name: String, at date: Date = Date()) -> PlaylistFolder {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var folder = PlaylistFolder(name: trimmed.isEmpty ? defaultFolderName : trimmed, createdAt: date)
        folder.updatedAt = date
        folders.insert(folder, at: 0)
        return folder
    }

    /// « Dossier 1 », « Dossier 2 »… the first number not taken.
    public var defaultFolderName: String {
        let names = Set(folders.map(\.name))
        return (1...(folders.count + 1)).lazy.map { "Dossier \($0)" }.first { !names.contains($0) } ?? "Dossier"
    }

    public mutating func renameFolder(_ id: UUID, to name: String, at date: Date = Date()) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[i].name = trimmed
        folders[i].updatedAt = date
    }

    /// Removes the folder; its playlists stay, out of any folder.
    public mutating func deleteFolder(_ id: UUID, at date: Date = Date()) {
        folders.removeAll { $0.id == id }
        removed["folder:\(id)"] = date
        if pinned.contains(id) {
            pinned.removeAll { $0 == id }
            pinsUpdatedAt = date
        }
    }

    /// Files the playlist in `folderId`, or in no folder when nil.
    public mutating func move(playlist id: UUID, to folderId: UUID?, at date: Date = Date()) {
        guard playlist(id: id) != nil else { return }
        for i in folders.indices where folders[i].playlistIds.contains(id) {
            folders[i].playlistIds.removeAll { $0 == id }
            folders[i].updatedAt = date
        }
        if let folderId, let i = folders.firstIndex(where: { $0.id == folderId }) {
            folders[i].playlistIds.append(id)
            folders[i].updatedAt = date
        }
    }

    // MARK: Pins

    public func isPinned(_ id: UUID) -> Bool { pinned.contains(id) }

    /// Pins or unpins a playlist or a folder; returns whether it is now pinned.
    @discardableResult
    public mutating func togglePin(_ id: UUID, at date: Date = Date()) -> Bool {
        if let i = pinned.firstIndex(of: id) {
            pinned.remove(at: i)
            pinsUpdatedAt = date
            return false
        }
        guard playlist(id: id) != nil || folder(id: id) != nil else { return false }
        pinned.insert(id, at: 0)
        pinsUpdatedAt = date
        return true
    }

    // MARK: Import

    /// Adds what another library holds and this one lacks (same ids are
    /// skipped), keeping each list newest first.
    public mutating func merge(likedTracks newLiked: [Saved<Track>] = [], savedReleases newReleases: [Saved<Release>] = [],
                               followedArtists newArtists: [Saved<FollowedArtist>] = [],
                               playlists newPlaylists: [Playlist] = [], folders newFolders: [PlaylistFolder] = []) {
        func merged<T>(_ old: [Saved<T>], _ new: [Saved<T>], id: (T) -> String) -> [Saved<T>] {
            var seen = Set(old.map { id($0.item) })
            let added = new.filter { seen.insert(id($0.item)).inserted }
            return (old + added).sorted { $0.addedAt > $1.addedAt }
        }
        likedTracks = merged(likedTracks, newLiked, id: \.id)
        savedReleases = merged(savedReleases, newReleases.map { var r = $0; r.item.tracks = []; return r }, id: \.id)
        followedArtists = merged(followedArtists, newArtists, id: \.id)
        var playlistIds = Set(playlists.map(\.id))
        playlists = (playlists + newPlaylists.filter { playlistIds.insert($0.id).inserted })
            .sorted { $0.updatedAt > $1.updatedAt }
        var folderIds = Set(folders.map(\.id))
        var taken = Set(folders.flatMap(\.playlistIds))
        for var folder in newFolders {
            // Only playlists that exist and are not filed elsewhere.
            let children = folder.playlistIds.filter { playlistIds.contains($0) && taken.insert($0).inserted }
            if folderIds.insert(folder.id).inserted {
                folder.playlistIds = children
                folders.append(folder)
            } else if !children.isEmpty, let i = folders.firstIndex(where: { $0.id == folder.id }) {
                // Already there: its new playlists join it (a change other devices take).
                folders[i].playlistIds += children
                folders[i].updatedAt = Date()
            }
        }
        folders.sort { $0.createdAt > $1.createdAt }
    }

    /// Liked songs an import found: one song stays one like when an import
    /// finds it elsewhere than the last time (the catalog has it now, or
    /// YouTube, or SoundCloud), the catalog's copy winning. Two catalog
    /// songs are never taken for one.
    public mutating func mergeImported(likedTracks newLiked: [Saved<Track>], at date: Date = Date()) {
        func elsewhere(_ t: Track) -> Bool { t.id.contains(":") }
        func titleKey(_ t: Track) -> String { TextNormalizer.songKey(title: t.title, artist: nil) }
        let same = Track.isSameSong
        let found = Set(newLiked.map(\.item.id))
        var liked = likedTracks
        var byTitle: [String: [Int]] = [:]
        var byISRC: [String: [Int]] = [:]
        func index(_ i: Int) {
            byTitle[titleKey(liked[i].item), default: []].append(i)
            if let isrc = liked[i].item.isrc, !isrc.isEmpty { byISRC[isrc.uppercased(), default: []].append(i) }
        }
        var dropped = IndexSet()
        func twin(of t: Track, where ok: (Track) -> Bool) -> Int? {
            let candidates = (byTitle[titleKey(t)] ?? []) + (t.isrc.flatMap { byISRC[$0.uppercased()] } ?? [])
            return candidates.first { !dropped.contains($0) && liked[$0].item.id != t.id && ok(liked[$0].item) && same(liked[$0].item, t) }
        }
        liked.indices.forEach(index)
        var ids = Set(liked.map(\.item.id))
        for new in newLiked {
            let t = new.item
            if ids.contains(t.id) {
                // Liked already: a copy of it from elsewhere goes.
                if !elsewhere(t), let i = twin(of: t, where: elsewhere) {
                    removed["track:\(liked[i].item.id)"] = date
                    dropped.insert(i)
                }
                continue
            }
            if let i = twin(of: t, where: { elsewhere($0) || elsewhere(t) }) {
                if elsewhere(liked[i].item), !elsewhere(t) {
                    // The catalog's copy replaces the other, at the same place.
                    removed["track:\(liked[i].item.id)"] = date
                    ids.remove(liked[i].item.id)
                    liked[i] = Saved(t, addedAt: liked[i].addedAt)
                    ids.insert(t.id)
                }
                continue
            }
            // Another edition of a song liked from the catalog, that this
            // import did not find under its own id: the same like.
            if twin(of: t, where: { !elsewhere($0) && !found.contains($0.id) && ImportedSongs.isOneSong($0, t) }) != nil { continue }
            liked.append(new)
            ids.insert(t.id)
            index(liked.count - 1)
        }
        likedTracks = liked.enumerated().filter { !dropped.contains($0.offset) }.map(\.element)
            .sorted { $0.addedAt > $1.addedAt }
    }

    private mutating func edit(_ id: UUID, at date: Date, _ change: (inout Playlist) -> Void) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        change(&playlists[i])
        playlists[i].updatedAt = date
    }

    // MARK: Storage

    /// The library at `url`, or an empty one. A file that cannot be read (a
    /// newer format, a damaged file) is first copied aside, next to it
    /// (`user-library.unreadable-<date>.json`): the next save would
    /// otherwise replace it with the empty library.
    public static func load(from url: URL) -> UserLibrary {
        guard let data = try? Data(contentsOf: url) else { return UserLibrary() }
        do {
            return try decoder.decode(UserLibrary.self, from: data)
        } catch {
            let stamp = Int(Date().timeIntervalSince1970)
            let aside = url.deletingPathExtension()
                .appendingPathExtension("unreadable-\(stamp)")
                .appendingPathExtension(url.pathExtension)
            try? FileManager.default.copyItem(at: url, to: aside)
            return UserLibrary()
        }
    }

    public func save(to url: URL) throws {
        try Self.encoder.encode(self).write(to: url, options: .atomic)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        likedTracks = try c.decodeIfPresent([Saved<Track>].self, forKey: .likedTracks) ?? []
        savedReleases = try c.decodeIfPresent([Saved<Release>].self, forKey: .savedReleases) ?? []
        followedArtists = try c.decodeIfPresent([Saved<FollowedArtist>].self, forKey: .followedArtists) ?? []
        history = try c.decodeIfPresent([HistoryEntry].self, forKey: .history) ?? []
        playlists = try c.decodeIfPresent([Playlist].self, forKey: .playlists) ?? []
        folders = try c.decodeIfPresent([PlaylistFolder].self, forKey: .folders) ?? []
        pinned = try c.decodeIfPresent([UUID].self, forKey: .pinned) ?? []
        pinsUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .pinsUpdatedAt)
        removed = try c.decodeIfPresent([String: Date].self, forKey: .removed) ?? [:]
        historyClearedAt = try c.decodeIfPresent(Date.self, forKey: .historyClearedAt)
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }
}

// MARK: - Synchronisation

extension UserLibrary {
    /// Removals older than this are forgotten: a device away longer may bring
    /// back what was removed meanwhile.
    public static let removalMemory: TimeInterval = 365 * 86_400

    /// One library from the copies of several devices: everything any of
    /// them holds, minus what was removed after it was added; the latest
    /// copy of a playlist or a folder; the latest pins; every play, past the
    /// latest clearing. The first library is this device's.
    public static func synced(_ libraries: [UserLibrary], now: Date = Date()) -> UserLibrary {
        guard libraries.count > 1 else { return libraries.first ?? UserLibrary() }
        var out = UserLibrary()
        for library in libraries {
            out.removed.merge(library.removed) { max($0, $1) }
            if let cleared = library.historyClearedAt, cleared > (out.historyClearedAt ?? .distantPast) {
                out.historyClearedAt = cleared
            }
        }
        out.removed = out.removed.filter { now.timeIntervalSince($0.value) < removalMemory }
        let removed = out.removed

        func saved<T>(_ lists: [[Saved<T>]], prefix: String, id: (T) -> String) -> [Saved<T>] {
            var latest: [String: Saved<T>] = [:]
            for list in lists {
                for entry in list {
                    let key = id(entry.item)
                    if let kept = latest[key], kept.addedAt >= entry.addedAt { continue }
                    latest[key] = entry
                }
            }
            return latest.filter { key, entry in removed["\(prefix):\(key)"].map { $0 < entry.addedAt } ?? true }
                .values.sorted { $0.addedAt != $1.addedAt ? $0.addedAt > $1.addedAt : id($0.item) < id($1.item) }
        }
        out.likedTracks = saved(libraries.map(\.likedTracks), prefix: "track", id: \.id)
        out.savedReleases = saved(libraries.map(\.savedReleases), prefix: "release", id: \.id)
        out.followedArtists = saved(libraries.map(\.followedArtists), prefix: "artist", id: \.id)

        // Plays: all of them, newest first; the same track again within the
        // merge window keeps its latest play only, as on one device.
        let cleared = out.historyClearedAt ?? .distantPast
        let plays = libraries.flatMap(\.history).filter { $0.playedAt > cleared }
            .sorted { $0.playedAt != $1.playedAt ? $0.playedAt > $1.playedAt : $0.track.id < $1.track.id }
        var lastKept: [String: Date] = [:]
        for play in plays {
            if let later = lastKept[play.track.id], later.timeIntervalSince(play.playedAt) < historyMergeWindow { continue }
            lastKept[play.track.id] = play.playedAt
            out.history.append(play)
            if out.history.count == historyLimit { break }
        }

        var playlists: [UUID: Playlist] = [:]
        for playlist in libraries.flatMap(\.playlists) {
            var latest = playlist
            if let kept = playlists[playlist.id] {
                if kept.updatedAt >= playlist.updatedAt { latest = kept }
                // Known to one device only (it read them later): kept.
                if kept.addedDates != nil || playlist.addedDates != nil {
                    latest.addedDates = (kept.addedDates ?? [:]).merging(playlist.addedDates ?? [:]) { a, b in max(a, b) }
                }
            }
            playlists[playlist.id] = latest
        }
        out.playlists = playlists.values
            .filter { p in removed["playlist:\(p.id)"].map { $0 < p.updatedAt } ?? true }
            .sorted { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id.uuidString < $1.id.uuidString }
        let playlistIds = Set(out.playlists.map(\.id))

        var folders: [UUID: PlaylistFolder] = [:]
        for folder in libraries.flatMap(\.folders) {
            if let kept = folders[folder.id], kept.modifiedAt >= folder.modifiedAt { continue }
            folders[folder.id] = folder
        }
        // A playlist in one folder at most: the latest changed one.
        var filed = Set<UUID>()
        out.folders = folders.values
            .filter { f in removed["folder:\(f.id)"].map { $0 < f.modifiedAt } ?? true }
            .sorted { $0.modifiedAt != $1.modifiedAt ? $0.modifiedAt > $1.modifiedAt : $0.id.uuidString < $1.id.uuidString }
            .map { folder in
                var folder = folder
                folder.playlistIds = folder.playlistIds.filter { playlistIds.contains($0) && filed.insert($0).inserted }
                return folder
            }
            .sorted { $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.id.uuidString < $1.id.uuidString }

        // The latest pins; on a tie (older files), the first library's.
        var pins = libraries[0]
        for library in libraries.dropFirst() where (library.pinsUpdatedAt ?? .distantPast) > (pins.pinsUpdatedAt ?? .distantPast) {
            pins = library
        }
        out.pinsUpdatedAt = pins.pinsUpdatedAt
        let folderIds = Set(out.folders.map(\.id))
        out.pinned = pins.pinned.filter { playlistIds.contains($0) || folderIds.contains($0) }
        return out
    }
}

extension Track {
    /// One song under two ids (the catalog's and one kept from elsewhere):
    /// the same ISRC, or the same title, a shared artist ("Simon &
    /// Garfunkel" / "Simon") and the same length; of unknown length, the
    /// title must be written the same ("Song (Acoustic Version)" is another).
    public static func isSameSong(_ a: Track, _ b: Track) -> Bool {
        if let x = a.isrc, let y = b.isrc, !x.isEmpty, x.caseInsensitiveCompare(y) == .orderedSame { return true }
        guard TextNormalizer.songKey(title: a.title, artist: nil) == TextNormalizer.songKey(title: b.title, artist: nil) else { return false }
        if a.duration > 0, b.duration > 0 {
            guard abs(a.duration - b.duration) <= 5 else { return false }
        } else if TextNormalizer.normalize(a.title) != TextNormalizer.normalize(b.title) {
            return false
        }
        func names(_ t: Track) -> [String] { t.artists.flatMap { WebLibraryImport.credits($0.name) } }
        return names(a).contains { x in names(b).contains { y in DeezerCatalog.sameArtist(x, y) } }
    }
}
