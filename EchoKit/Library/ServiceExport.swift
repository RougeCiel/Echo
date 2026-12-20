import Foundation

/// Library exports from other services, recognised by their content:
/// - Spotify's « Télécharger vos données »: `YourLibrary.json` (titres
///   likés, albums, artistes) and `Playlist1.json`…;
/// - Apple Music on a Mac: Fichier › Bibliothèque › Exporter la
///   bibliothèque / la playlist (`.xml`), or a playlist as text (`.txt`);
/// - Google Takeout for YouTube Music: `music library songs.csv` and the
///   playlists' CSV files (video ids only: their titles are read later);
/// - any CSV with title and artist columns (Exportify, TuneMyMusic,
///   Soundiiz…), and the web version's own export.
public enum ServiceExport {
    /// One file as picked.
    public struct File: Sendable {
        public var name: String
        public var data: Data
        public init(name: String, data: Data) {
            self.name = name
            self.data = data
        }
    }

    public struct Result: Sendable {
        public var export = WebLibraryExport()
        /// Where it seems to come from, when one service (for the notes).
        public var service: MusicService?
        /// Files that were not read, by name.
        public var unreadable: [String] = []
        /// YouTube videos known by id only: `YouTubeTitles` fills them in.
        public var videoIds: Set<String> { Set((export.tracks + export.playlists.flatMap(\.tracks)).compactMap(ServiceExport.videoId)) }
    }

    /// Every file read into one export.
    public static func read(_ files: [File]) -> Result {
        var result = Result()
        var services = Set<MusicService>()
        for file in files {
            if let found = read(file) {
                result.export.append(found.0)
                if let service = found.1 { services.insert(service) }
            } else {
                result.unreadable.append(file.name)
            }
        }
        result.service = services.count == 1 ? services.first : nil

        if let service = result.service {
            for i in result.export.playlists.indices where result.export.playlists[i].notes == nil {
                result.export.playlists[i].notes = "Importée depuis \(service.name)"
            }
        }
        return result
    }

    static func read(_ file: File) -> (WebLibraryExport, MusicService?)? {
        // The web version's export keeps its own playlist ids.
        if let export = try? WebLibraryExport.decode(file.data) { return (export, nil) }
        guard let parsed = parse(file) else { return nil }
        var export = parsed.0
        // The same playlist imported again is not added twice.
        var renamed: [String: String] = [:]
        for i in export.playlists.indices where !export.playlists[i].keepsId {
            let p = export.playlists[i]
            let id = UUID(stable: "export:\(TextNormalizer.normalize(p.name))|\(p.tracks.count)").uuidString
            renamed[p.id] = id
            export.playlists[i].id = id
        }
        for f in export.folders.indices {
            export.folders[f].playlistIds = export.folders[f].playlistIds.map { renamed[$0] ?? $0 }
        }
        return (export, parsed.1)
    }

    private static func parse(_ file: File) -> (WebLibraryExport, MusicService?)? {
        let name = (file.name as NSString).deletingPathExtension
        if let root = try? JSONSerialization.jsonObject(with: file.data) {
            if let export = spotify(root) { return (export, .spotify) }
            if let rows = root as? [[String: Any]], let export = table(rows.map { $0.mapValues { "\($0)" } }, name: name) {
                return (export, nil)
            }
            return nil
        }
        if let plist = try? PropertyListSerialization.propertyList(from: file.data, format: nil) as? [String: Any],
           let export = appleMusic(plist) {
            return (export, .appleMusic)
        }
        guard let text = decodeText(file.data), let rows = delimitedRows(text) else { return nil }
        let service: MusicService? = text.hasPrefix("\u{FEFF}") || file.name.lowercased().hasSuffix(".txt") ? .appleMusic : nil
        return table(rows, name: name).map { ($0, isTakeout(rows) ? .youTubeMusic : service) }
    }

    // MARK: Spotify

    /// `YourLibrary.json` or `PlaylistN.json` from Spotify's data download.
    static func spotify(_ root: Any) -> WebLibraryExport? {
        guard let dict = root as? [String: Any] else { return nil }
        var export = WebLibraryExport()
        if let playlists = dict["playlists"] as? [[String: Any]] {
            for p in playlists {
                let items = p["items"] as? [[String: Any]] ?? []
                let tracks = items.compactMap { item -> WebTrack? in
                    // A local file: "spotify:local:Artist:Album:Title:Seconds".
                    if let local = (item["localTrack"] as? [String: Any])?["uri"] as? String { return localTrack(local, added: date(item["addedDate"])) }
                    guard let t = item["track"] as? [String: Any], let title = t["trackName"] as? String,
                          let artist = t["artistName"] as? String else { return nil }
                    var track = WebTrack(title: title, artists: [artist], addedAt: date(item["addedDate"]))
                    track.releaseTitle = t["albumName"] as? String
                    return track
                }
                let modified = date(p["lastModifiedDate"])
                export.playlists.append(WebPlaylist(name: p["name"] as? String ?? "Playlist", tracks: tracks,
                                                    createdAt: modified, updatedAt: modified))
            }
            return export
        }
        guard dict["tracks"] != nil || dict["albums"] != nil, dict["bannedTracks"] != nil || dict["shows"] != nil
                || dict["episodes"] != nil || dict["other"] != nil else { return nil }
        export.tracks = (dict["tracks"] as? [[String: Any]] ?? []).compactMap {
            guard let title = $0["track"] as? String, let artist = $0["artist"] as? String else { return nil }
            return WebTrack(title: title, artists: [artist])
        }
        export.albums = (dict["albums"] as? [[String: Any]] ?? []).compactMap {
            guard let title = $0["album"] as? String else { return nil }
            return WebAlbum(title: title, artistName: $0["artist"] as? String)
        }
        export.artists = (dict["artists"] as? [[String: Any]] ?? []).compactMap {
            ($0["name"] as? String).map { WebArtist(name: $0) }
        }
        return export
    }

    /// A Spotify playlist's local file, from its uri.
    static func localTrack(_ uri: String, added: Date?) -> WebTrack? {
        let parts = uri.components(separatedBy: ":")
        guard parts.count >= 6, parts[0] == "spotify", parts[1] == "local" else { return nil }
        func field(_ s: String) -> String? {
            let text = (s.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? s).trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : text
        }
        guard let title = field(parts[4]) else { return nil }
        var track = WebTrack(title: title, artists: field(parts[2]).map { [$0] } ?? [],
                             duration: Double(parts[5]).flatMap { $0 > 0 ? $0 : nil }, addedAt: added)
        track.releaseTitle = field(parts[3])
        return track
    }

    // MARK: Apple Music

    /// The Music app's XML, read as the library on a device is: its
    /// favourites (Titres aimés), its own playlists (not the built-in
    /// lists), its albums (three of their tracks or all of them, with their
    /// songs), every other song in « Autres titres d'Apple Music », and the
    /// artists of two loved songs or albums.
    static func appleMusic(_ plist: [String: Any]) -> WebLibraryExport? {
        guard let tracksById = plist["Tracks"] as? [String: [String: Any]] else { return nil }
        var tracks: [String: (WebTrack, [String: Any])] = [:]
        for (key, t) in tracksById {
            // Music videos are songs; films, shows and podcasts are not.
            let kind = ((t["Kind"] as? String) ?? "").lowercased()
            guard let title = t["Name"] as? String, !title.isEmpty,
                  t["Podcast"] as? Bool != true, t["Movie"] as? Bool != true, t["TV Show"] as? Bool != true,
                  t["iTunesU"] as? Bool != true, t["Voice Memo"] as? Bool != true,
                  !kind.contains("audible"), !kind.contains("audiobook"), !kind.contains("livre audio"),
                  !["audiobook", "audiobooks", "livres audio"].contains(((t["Genre"] as? String) ?? "").lowercased()),
                  t["Has Video"] as? Bool != true || t["Music Video"] as? Bool == true else { continue }
            let artist = t["Artist"] as? String ?? t["Album Artist"] as? String
            let ms = (t["Total Time"] as? NSNumber)?.doubleValue
            let credits = WebLibraryImport.credits(artist ?? "")
            // Its own id: two songs of one name and artist (two albums' "Intro") stay two.
            var song = WebTrack(id: "apple:" + ((t["Persistent ID"] as? String) ?? key), title: title, artistName: artist,
                                otherArtists: credits.count > 1 ? credits : [], duration: ms.map { $0 / 1000 },
                                addedAt: t["Date Added"] as? Date)
            song.releaseTitle = (t["Album"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            tracks[key] = (song, t)
        }
        var export = WebLibraryExport()
        export.tracks = tracks.values
            .filter { $0.1["Loved"] as? Bool == true || $0.1["Favorited"] as? Bool == true }
            .map(\.0)
            .sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }

        var covered = Set(export.tracks.map(\.id))

        // Playlists, with their folders; ids from the file's, the same at each import.
        var folders: [String: (name: String, children: [String])] = [:]
        var parents: [(child: String, parent: String)] = []
        for p in plist["Playlists"] as? [[String: Any]] ?? [] {
            // The library itself, Music, Purchased… and smart lists.
            guard p["Master"] as? Bool != true, p["Distinguished Kind"] == nil, p["Smart Info"] == nil,
                  p["Visible"] as? Bool != false, let name = p["Name"] as? String else { continue }
            let persistent = p["Playlist Persistent ID"] as? String
            if p["Folder"] as? Bool == true {
                if let persistent { folders[persistent] = (name, []) }
                continue
            }
            let items = (p["Playlist Items"] as? [[String: Any]] ?? []).compactMap { item -> WebTrack? in
                guard let id = item["Track ID"] as? NSNumber else { return nil }
                return tracks[id.stringValue]?.0
            }
            guard !items.isEmpty else { continue }
            covered.formUnion(items.map(\.id))
            var playlist = WebPlaylist(name: name, tracks: items,
                                       notes: (p["Description"] as? String).flatMap { $0.isEmpty ? nil : $0 })
            if let persistent {
                playlist.id = UUID(stable: "apple-xml:playlist:" + persistent).uuidString
                playlist.keepsId = true
            }
            let id = playlist.id
            export.playlists.append(playlist)
            if let parent = p["Parent Persistent ID"] as? String { parents.append((id, parent)) }
        }
        for (child, parent) in parents { folders[parent]?.children.append(child) }
        export.folders = folders.compactMap { pid, folder in
            folder.children.isEmpty ? nil : WebFolder(id: UUID(stable: "apple-xml:folder:" + pid).uuidString,
                                                      name: folder.name, playlistIds: folder.children)
        }

        // Albums: grouped by title and album artist, with their songs.
        var albums: [String: (album: WebAlbum, songs: [(WebTrack, [String: Any])], total: Int)] = [:]
        for (song, t) in tracks.values {
            guard let title = t["Album"] as? String, !title.isEmpty, t["Compilation"] as? Bool != true else { continue }
            let artist = t["Album Artist"] as? String ?? t["Artist"] as? String
            let key = TextNormalizer.normalize(title) + "|" + TextNormalizer.normalize(artist ?? "")
            let added = t["Date Added"] as? Date
            var entry = albums[key] ?? (WebAlbum(id: "apple-xml:album:" + key, title: title, artistName: artist, addedAt: added), [],
                                        (t["Track Count"] as? NSNumber)?.intValue ?? 0)
            entry.songs.append((song, t))
            if let added, added > (entry.album.addedAt ?? .distantPast) { entry.album.addedAt = added }
            albums[key] = entry
        }
        func order(_ t: [String: Any]) -> (Int, Int) {
            ((t["Disc Number"] as? NSNumber)?.intValue ?? 1, (t["Track Number"] as? NSNumber)?.intValue ?? 0)
        }
        export.albums = albums.values
            .filter { $0.songs.count >= 3 || ($0.total > 1 && $0.songs.count >= $0.total) }
            .map { entry in
                var album = entry.album
                album.tracks = entry.songs.sorted { order($0.1) < order($1.1) }.map(\.0)
                return album
            }
            .sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }
        covered.formUnion(export.albums.flatMap(\.tracks).map(\.id))

        // The rest of the library: nothing left behind.
        let others = tracks.values.map(\.0).filter { !covered.contains($0.id) }
            .sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }
        if !others.isEmpty {
            var playlist = WebPlaylist(id: WebLibraryImport.appleOtherSongsPlaylistId, name: "Autres titres d'Apple Music",
                                       tracks: others, notes: WebLibraryImport.appleOtherSongsNotes)
            playlist.keepsId = true
            export.playlists.append(playlist)
        }
        export.followArtistsLovedAtLeast = 2
        return export
    }

    // MARK: Tables (CSV, the Music app's text export, JSON lists)

    /// A table with a title column (or a YouTube video id column) and an
    /// artist column. Rows with a playlist column make one playlist each;
    /// otherwise the file is one playlist, named after it, or the liked
    /// tracks when its name says so.
    static func table(_ rows: [[String: String]], name: String) -> WebLibraryExport? {
        guard let first = rows.first else { return nil }
        let columns = Columns(Array(first.keys))
        guard columns.title != nil || columns.videoId != nil else { return nil }
        var tracks: [(playlist: String?, track: WebTrack)] = []
        for row in rows {
            func value(_ key: String?) -> String? {
                key.flatMap { row[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
            }
            let artists = value(columns.artist).map(splitArtists) ?? []
            let duration = value(columns.duration).flatMap { parseDuration($0, milliseconds: columns.durationInMilliseconds) }
            let playlist = value(columns.playlist)
            if let title = value(columns.title) {
                var track = WebTrack(title: title, artists: artists, duration: duration, isrc: value(columns.isrc))
                // Takeout's liked songs: the video too, played as it is when the catalog lacks the song.
                if let video = value(columns.videoId), video.count == 11 { track.videoId = video }
                track.releaseTitle = value(columns.album)
                tracks.append((playlist, track))
            } else if let video = value(columns.videoId), video.count == 11 {
                tracks.append((playlist, WebTrack(id: "yt:" + video, title: "", artistName: nil)))
            }
        }
        guard !tracks.isEmpty else { return nil }
        var export = WebLibraryExport()
        if columns.playlist != nil {
            var order: [String] = []
            var grouped: [String: [WebTrack]] = [:]
            for (playlist, track) in tracks {
                let key = playlist ?? name
                if grouped[key] == nil { order.append(key) }
                grouped[key, default: []].append(track)
            }
            for key in order {
                if isLikedList(key) { export.tracks += grouped[key]! } else {
                    export.playlists.append(WebPlaylist(name: key, tracks: grouped[key]!))
                }
            }
        } else if isLikedList(name) {
            export.tracks = tracks.map(\.track)
        } else {
            export.playlists = [WebPlaylist(name: playlistName(fromFile: name), tracks: tracks.map(\.track))]
        }
        return export
    }

    /// The header names each export uses, in English and French.
    struct Columns {
        var title, artist, isrc, duration, playlist, videoId, album: String?
        var durationInMilliseconds = false

        init(_ keys: [String]) {
            func find(_ names: [String]) -> String? {
                for name in names {
                    if let key = keys.first(where: { Self.key($0) == name }) { return key }
                }
                return nil
            }
            title = find(["track name", "song title", "title", "track title", "track", "song", "name", "titre", "nom", "song name"])
            artist = find(["artist name s", "artist names", "artist name", "artist name 1", "artist", "artists", "artist s", "artiste", "artistes", "interprete"])
            album = find(["album name", "album title", "album", "titre de l album"])
            isrc = find(["isrc"])
            if let ms = find(["duration ms", "track duration ms", "duration_ms"]) {
                duration = ms
                durationInMilliseconds = true
            } else {
                duration = find(["duration", "time", "duree", "length", "track duration"])
            }
            playlist = find(["playlist name", "playlist", "playlist title", "nom de la playlist"])
            videoId = find(["video id", "videoid"])
        }

        static func key(_ header: String) -> String {
            TextNormalizer.normalize(header.replacingOccurrences(of: "_", with: " "))
        }
    }

    public static func isLikedList(_ name: String) -> Bool {
        let n = TextNormalizer.normalize(name.replacingOccurrences(of: "_", with: " "))
        return ["liked songs", "liked music", "liked videos", "music library songs", "titres likes", "titres aimes",
                "coups de coeur", "favorite songs", "favorites", "favoris", "loved", "your library",
                "titres favoris", "morceaux favoris", "chansons favorites", "morceaux preferes",
                "titres preferes", "chansons preferees"].contains(n)
    }

    /// Takeout names playlist files « Name-videos.csv » (or « Name videos.csv »).
    static func playlistName(fromFile name: String) -> String {
        for suffix in ["-videos", " videos", "-vidéos", " vidéos"] where name.lowercased().hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        return name
    }

    static func isTakeout(_ rows: [[String: String]]) -> Bool {
        guard let keys = rows.first?.keys else { return false }
        return keys.contains { Columns.key($0) == "video id" }
    }

    /// "A, B" or "A; B" → its names (the matcher also tries the whole line).
    static func splitArtists(_ line: String) -> [String] {
        let parts = line.replacingOccurrences(of: "\u{00A0}", with: " ")
            .split(whereSeparator: { $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? [line] : parts
    }

    /// "3:07", "187", "187000" (milliseconds column) → seconds.
    static func parseDuration(_ text: String, milliseconds: Bool) -> TimeInterval? {
        if text.contains(":") { return YouTubeSearch.duration(text) }
        guard let value = Double(text.replacingOccurrences(of: ",", with: ".")), value > 0 else { return nil }
        return milliseconds || value > 20_000 ? value / 1000 : value
    }

    // MARK: Text

    /// UTF-8, or the Music app's UTF-16 text.
    static func decodeText(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        return String(data: data, encoding: .isoLatin1)
    }

    /// Rows of a CSV (`,` or `;`) or tab-separated text, keyed by the header
    /// row: the first one naming a title or video id column (Takeout puts
    /// the playlist's own details above its tracks).
    static func delimitedRows(_ text: String) -> [[String: String]]? {
        let body = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let sample = body.prefix(2000)
        let separator: Character = sample.contains("\t") ? "\t"
            : sample.filter({ $0 == ";" }).count > sample.filter({ $0 == "," }).count ? ";" : ","
        let lines = parse(body, separator: separator)
        // A video id column first: older Takeout files open with the
        // playlist's own row (whose « Title » is the playlist's).
        guard let headerIndex = lines.firstIndex(where: { Columns($0).videoId != nil })
                ?? lines.firstIndex(where: { Columns($0).title != nil }) else { return nil }
        let header = lines[headerIndex]
        let rows = lines[(headerIndex + 1)...].compactMap { fields -> [String: String]? in
            guard fields.contains(where: { !$0.isEmpty }) else { return nil }
            var row: [String: String] = [:]
            for (i, key) in header.enumerated() where i < fields.count { row[key] = fields[i] }
            return row
        }
        return rows.isEmpty ? nil : rows
    }

    /// Fields, with quoted fields holding separators, quotes and newlines.
    static func parse(_ text: String, separator: Character) -> [[String]] {
        var lines: [[String]] = []
        var fields: [String] = []
        var field = ""
        var quoted = false
        var chars = text.makeIterator()
        var pending: Character?
        func next() -> Character? {
            if let p = pending { pending = nil; return p }
            return chars.next()
        }
        while let c = next() {
            if quoted {
                if c == "\"" {
                    if let n = next() {
                        if n == "\"" { field.append("\"") } else { quoted = false; pending = n }
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(c)
                }
            } else if c == "\"" && field.isEmpty {
                quoted = true
            } else if c == separator {
                fields.append(field)
                field = ""
            } else if c == "\n" || c == "\r" || c == "\r\n" {
                fields.append(field)
                lines.append(fields)
                fields = []
                field = ""
            } else {
                field.append(c)
            }
        }
        if !field.isEmpty || !fields.isEmpty {
            fields.append(field)
            lines.append(fields)
        }
        return lines.filter { !($0.count == 1 && $0[0].isEmpty) }
    }

    // MARK: YouTube video ids

    static func videoId(_ track: WebTrack) -> String? {
        track.id.hasPrefix("yt:") && track.title.isEmpty ? String(track.id.dropFirst(3)) : nil
    }

    /// The export with its video-only tracks named (`titles`: id → song);
    /// those still unnamed are dropped and counted as missing.
    public static func naming(_ export: WebLibraryExport, with titles: [String: ServiceTrack]) -> (WebLibraryExport, missing: Int) {
        var missing = Set<String>()
        func named(_ t: WebTrack) -> WebTrack? {
            guard let id = videoId(t) else { return t }
            guard let song = titles[id] else { missing.insert(id); return nil }
            // Not named now: kept under a plain title, played from its video.
            var track = WebTrack(title: song.title.isEmpty ? "Vidéo YouTube" : song.title, artists: song.artists,
                                 duration: song.duration, addedAt: t.addedAt)
            track.id = "yt:" + id
            track.videoId = id
            return track
        }
        var out = export
        out.tracks = export.tracks.compactMap(named)
        for i in out.playlists.indices { out.playlists[i].tracks = out.playlists[i].tracks.compactMap(named) }
        return (out, missing.count)
    }

    private static func date(_ value: Any?) -> Date? {
        guard let s = value as? String else { return nil }
        if let d = ISO8601DateFormatter().date(from: s) { return d }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = TimeZone(identifier: "UTC")
        day.dateFormat = "yyyy-MM-dd"
        return day.date(from: String(s.prefix(10)))
    }
}

/// Song titles for YouTube video ids (Takeout lists videos by id alone), from
/// YouTube's public oEmbed: a video's title and channel, read as a song.
public struct YouTubeTitles: Sendable {
    private let transport: HTTPTransport

    public init(transport: HTTPTransport = URLSessionTransport(timeout: 15)) {
        self.transport = transport
    }

    public func titles(for ids: [String], progress: @escaping @Sendable (Int, Int) async -> Void = { _, _ in }) async -> [String: ServiceTrack] {
        var out: [String: ServiceTrack] = [:]
        var done = 0
        for start in stride(from: 0, to: ids.count, by: 6) {
            let batch = ids[start..<min(start + 6, ids.count)]
            await withTaskGroup(of: (String, ServiceTrack?).self) { group in
                for id in batch {
                    group.addTask { (id, await self.title(of: id)) }
                }
                for await (id, song) in group {
                    if let song { out[id] = song }
                    done += 1
                }
            }
            await progress(done, ids.count)
        }
        return out
    }

    /// nil only for a video YouTube no longer has. A failed question is
    /// asked again; a video whose embedding is off (oEmbed answers 401 though
    /// it plays) is named from YouTube's search; one that cannot be named now
    /// comes back untitled, kept all the same (it plays from its video).
    func title(of id: String) async -> ServiceTrack? {
        var c = URLComponents(string: "https://www.youtube.com/oembed")!
        c.queryItems = [URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(id)"),
                        URLQueryItem(name: "format", value: "json")]
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000) }
            guard let (data, status) = try? await transport.get(c.url!, headers: [:]) else { continue }
            if status == 200, let song = Self.song(fromOEmbed: data) { return song }
            // Removed, or a wrong id: nothing to name.
            if status == 404 || status == 400 { return nil }
            if status == 401 || status == 403 { break }
        }
        return await searched(id) ?? ServiceTrack(title: "", artists: [], videoId: id)
    }

    /// The video as YouTube's search shows it, searched by its id.
    private func searched(_ id: String) async -> ServiceTrack? {
        let request = YouTubeClient.web.searchRequest(query: id)
        guard let (data, status) = try? await transport.post(request.url, body: request.body, headers: request.headers),
              (200..<300).contains(status),
              let hit = YouTubeSearch.parseWeb(data)?.results.first(where: { $0.videoId == id }) else { return nil }
        let (song, artists) = ServicePages.videoTitle(hit.title, channel: hit.channel.isEmpty ? [] : [hit.channel])
        return ServiceTrack(title: song, artists: artists.map(YouTubeSearch.artistName(ofChannel:)), duration: hit.duration, videoId: id)
    }

    /// `{"title": "Artist - Song (Official Video)", "author_name": "ArtistVEVO"}` →
    /// Song by Artist; an art track's channel is « Artist - Topic ».
    static func song(fromOEmbed data: Data) -> ServiceTrack? {
        guard let json = InnerTubeJSON.object(data), let title = json["title"] as? String, !title.isEmpty else { return nil }
        let channel = json["author_name"] as? String ?? ""
        if channel.hasSuffix(" - Topic") {
            return ServiceTrack(title: title, artists: [YouTubeSearch.artistName(ofChannel: channel)])
        }
        let (song, artists) = ServicePages.videoTitle(title, channel: channel.isEmpty ? [] : [channel])
        return ServiceTrack(title: song, artists: artists.map(YouTubeSearch.artistName(ofChannel:)))
    }
}
