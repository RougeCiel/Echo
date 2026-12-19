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
        for i in export.playlists.indices {
            let p = export.playlists[i]
            export.playlists[i].id = UUID(stable: "export:\(TextNormalizer.normalize(p.name))|\(p.tracks.count)").uuidString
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
                    guard let t = item["track"] as? [String: Any], let title = t["trackName"] as? String,
                          let artist = t["artistName"] as? String else { return nil }
                    return WebTrack(title: title, artists: [artist], addedAt: date(item["addedDate"]))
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

    // MARK: Apple Music

    /// The Music app's XML: its favourites (Titres aimés), its albums
    /// (three of their tracks or all of them in the library) and its own
    /// playlists (not the built-in lists, nor folders).
    static func appleMusic(_ plist: [String: Any]) -> WebLibraryExport? {
        guard let tracksById = plist["Tracks"] as? [String: [String: Any]] else { return nil }
        var tracks: [String: (WebTrack, [String: Any])] = [:]
        for (key, t) in tracksById {
            guard let title = t["Name"] as? String, !title.isEmpty,
                  t["Podcast"] as? Bool != true, t["Movie"] as? Bool != true, t["TV Show"] as? Bool != true,
                  t["Has Video"] as? Bool != true else { continue }
            let artist = t["Artist"] as? String ?? t["Album Artist"] as? String
            let ms = (t["Total Time"] as? NSNumber)?.doubleValue
            tracks[key] = (WebTrack(title: title, artists: artist.map { [$0] } ?? [], duration: ms.map { $0 / 1000 },
                                    addedAt: t["Date Added"] as? Date), t)
        }
        var export = WebLibraryExport()
        export.tracks = tracks.values
            .filter { $0.1["Loved"] as? Bool == true || $0.1["Favorited"] as? Bool == true }
            .map(\.0)
            .sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }

        // Albums: grouped by title and album artist.
        var albums: [String: (album: WebAlbum, count: Int, total: Int)] = [:]
        for (_, t) in tracks.values {
            guard let title = t["Album"] as? String, !title.isEmpty, t["Compilation"] as? Bool != true else { continue }
            let artist = t["Album Artist"] as? String ?? t["Artist"] as? String
            let key = TextNormalizer.normalize(title) + "|" + TextNormalizer.normalize(artist ?? "")
            let added = t["Date Added"] as? Date
            var entry = albums[key] ?? (WebAlbum(title: title, artistName: artist, addedAt: added), 0, (t["Track Count"] as? NSNumber)?.intValue ?? 0)
            entry.count += 1
            if let added, added > (entry.album.addedAt ?? .distantPast) { entry.album.addedAt = added }
            albums[key] = entry
        }
        export.albums = albums.values
            .filter { $0.count >= 3 || ($0.total > 1 && $0.count >= $0.total) }
            .map(\.album)
            .sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }

        for p in plist["Playlists"] as? [[String: Any]] ?? [] {
            // The library itself, Music, Purchased… and folders.
            guard p["Master"] as? Bool != true, p["Distinguished Kind"] == nil, p["Folder"] as? Bool != true,
                  p["Visible"] as? Bool != false, let name = p["Name"] as? String else { continue }
            let items = (p["Playlist Items"] as? [[String: Any]] ?? []).compactMap { item -> WebTrack? in
                guard let id = item["Track ID"] as? NSNumber else { return nil }
                return tracks[id.stringValue]?.0
            }
            guard !items.isEmpty else { continue }
            export.playlists.append(WebPlaylist(name: name, tracks: items, notes: (p["Description"] as? String).flatMap { $0.isEmpty ? nil : $0 }))
        }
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
                tracks.append((playlist, WebTrack(title: title, artists: artists, duration: duration, isrc: value(columns.isrc))))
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
        var title, artist, isrc, duration, playlist, videoId: String?
        var durationInMilliseconds = false

        init(_ keys: [String]) {
            func find(_ names: [String]) -> String? {
                for name in names {
                    if let key = keys.first(where: { Self.key($0) == name }) { return key }
                }
                return nil
            }
            title = find(["track name", "song title", "title", "track title", "track", "song", "name", "titre", "nom", "song name"])
            artist = find(["artist name s", "artist names", "artist name", "artist", "artists", "artist s", "artiste", "artistes", "interprete"])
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
                "titres favoris", "morceaux favoris", "chansons favorites"].contains(n)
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
            var track = WebTrack(title: song.title, artists: song.artists, duration: song.duration, addedAt: t.addedAt)
            track.id = "yt:" + id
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

    func title(of id: String) async -> ServiceTrack? {
        var c = URLComponents(string: "https://www.youtube.com/oembed")!
        c.queryItems = [URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(id)"),
                        URLQueryItem(name: "format", value: "json")]
        guard let (data, status) = try? await transport.get(c.url!, headers: [:]), status == 200 else { return nil }
        return Self.song(fromOEmbed: data)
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
