import Foundation

/// Search results of YouTube Music ("Songs" filter, `musicResponsiveListItemRenderer`)
/// and of the WEB search (`videoRenderer`, video `lockupViewModel`).
enum YouTubeSearch {
    struct Result: Equatable, Sendable {
        let videoId: String
        let title: String
        /// Credited artists (YouTube Music), else the channel.
        let artists: [String]
        let album: String?
        /// The artists joined (YouTube Music), else the channel.
        let channel: String
        let duration: TimeInterval?
        let kind: YouTubeMatch.Kind
        /// The largest thumbnail (WEB only).
        var thumbnail: URL? = nil
        /// "1,234,567 views" (WEB only).
        var views: Int? = nil
    }

    struct Page: Equatable, Sendable {
        let results: [Result]
        let visitorData: String?
    }

    // MARK: YouTube Music

    /// nil: not a search response.
    static func parseMusic(_ data: Data) -> Page? {
        guard let root = InnerTubeJSON.object(data) else { return nil }
        let results = InnerTubeJSON.all("musicResponsiveListItemRenderer", in: root).compactMap { item -> Result? in
            guard let item = item as? [String: Any] else { return nil }
            let columns = (item["flexColumns"] as? [[String: Any]] ?? []).map {
                ($0["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"] as? [String: Any] ?? [:]
            }
            guard let videoId = (item["playlistItemData"] as? [String: Any])?["videoId"] as? String
                    ?? InnerTubeJSON.first("watchEndpoint", in: columns.first ?? [:]).flatMap({ ($0 as? [String: Any])?["videoId"] as? String })
                    ?? InnerTubeJSON.first("videoId", in: item) as? String,
                  let titleColumn = columns.first else { return nil }
            let title = InnerTubeJSON.text(titleColumn)
            let runs = columns.count > 1 ? columns[1]["runs"] as? [[String: Any]] ?? [] : []
            var artists: [String] = []
            var album: String?
            for run in runs {
                guard let text = run["text"] as? String else { continue }
                switch InnerTubeJSON.first("pageType", in: run) as? String {
                case "MUSIC_PAGE_TYPE_ARTIST", "MUSIC_PAGE_TYPE_USER_CHANNEL": artists.append(text.trimmingCharacters(in: .whitespaces))
                case "MUSIC_PAGE_TYPE_ALBUM": album = text.trimmingCharacters(in: .whitespaces)
                default: break
                }
            }
            // "Artist • Album • 4:48", "Channel • 890K views • 4:16".
            let parts = runs.compactMap { $0["text"] as? String }.joined()
                .components(separatedBy: " • ").map { $0.trimmingCharacters(in: .whitespaces) }
            if artists.isEmpty, let first = parts.first, !first.isEmpty { artists = [first] }
            let kind: YouTubeMatch.Kind
            switch InnerTubeJSON.first("musicVideoType", in: item) as? String {
            case "MUSIC_VIDEO_TYPE_ATV": kind = .artTrack
            case "MUSIC_VIDEO_TYPE_OMV": kind = .officialVideo
            default: kind = .upload
            }
            return Result(videoId: videoId, title: title, artists: artists, album: album,
                          channel: artists.joined(separator: ", "),
                          duration: parts.last.flatMap(duration), kind: kind)
        }
        return Page(results: results, visitorData: visitorData(root))
    }

    // MARK: WEB

    /// nil: not a search response.
    static func parseWeb(_ data: Data) -> Page? {
        guard let root = InnerTubeJSON.object(data) else { return nil }
        var results: [Result] = []
        InnerTubeJSON.visit(root) { key, value in
            guard let item = value as? [String: Any] else { return false }
            switch key {
            case "videoRenderer":
                if let r = webVideo(item) { results.append(r) }
                return true
            case "lockupViewModel":
                if let r = webLockup(item) { results.append(r) }
                return true
            default: return false
            }
        }
        return Page(results: results, visitorData: visitorData(root))
    }

    private static func webVideo(_ v: [String: Any]) -> Result? {
        guard let videoId = v["videoId"] as? String else { return nil }
        let channel = InnerTubeJSON.text(v["ownerText"] ?? v["longBylineText"] ?? v["shortBylineText"])
        let badges = (v["ownerBadges"] as? [[String: Any]] ?? []).compactMap {
            ($0["metadataBadgeRenderer"] as? [String: Any])?["style"] as? String
        }
        var r = result(videoId: videoId, title: InnerTubeJSON.text(v["title"]), channel: channel,
                       duration: duration(InnerTubeJSON.text(v["lengthText"])),
                       verifiedArtist: badges.contains("BADGE_STYLE_TYPE_VERIFIED_ARTIST"))
        r.thumbnail = largest((v["thumbnail"] as? [String: Any])?["thumbnails"])
        r.views = viewCount(InnerTubeJSON.text(v["viewCountText"]))
        return r
    }

    /// Newer WEB results; playlists and mixes are lockups too and are skipped.
    private static func webLockup(_ l: [String: Any]) -> Result? {
        guard l["contentType"] as? String == "LOCKUP_CONTENT_TYPE_VIDEO", let videoId = l["contentId"] as? String else { return nil }
        let meta = (l["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any] ?? [:]
        let title = InnerTubeJSON.text(meta["title"])
        let rows = InnerTubeJSON.first("metadataRows", in: meta) as? [[String: Any]] ?? []
        let firstPart = (rows.first?["metadataParts"] as? [[String: Any]])?.first
        let channel = InnerTubeJSON.text(firstPart?["text"])
        let badges = InnerTubeJSON.all("thumbnailBadgeViewModel", in: l).compactMap { ($0 as? [String: Any])?["text"] as? String }
        let verified = InnerTubeJSON.all("iconName", in: meta).contains { ($0 as? String) == "AUDIO_BADGE" }
        var r = result(videoId: videoId, title: title, channel: channel,
                       duration: badges.lazy.compactMap(duration).first, verifiedArtist: verified)
        let image = InnerTubeJSON.first("thumbnailViewModel", in: l["contentImage"] as Any) as? [String: Any]
        r.thumbnail = largest((image?["image"] as? [String: Any])?["sources"])
        // "1.2M views" in the second row, after the channel.
        let parts = rows.flatMap { $0["metadataParts"] as? [[String: Any]] ?? [] }
        r.views = parts.lazy.compactMap { viewCount(InnerTubeJSON.text($0["text"])) }.first
        return r
    }

    /// The last of InnerTube's thumbnails (smallest first): the largest.
    private static func largest(_ thumbnails: Any?) -> URL? {
        guard var url = (thumbnails as? [[String: Any]])?.last?["url"] as? String else { return nil }
        if url.hasPrefix("//") { url = "https:" + url }
        return URL(string: url)
    }

    /// A WEB result: a "… - Topic" channel posts art tracks; official artist
    /// channels (badge) and VEVO post official videos.
    private static func result(videoId: String, title: String, channel: String,
                               duration: TimeInterval?, verifiedArtist: Bool) -> Result {
        let name = artistName(ofChannel: channel)
        let kind: YouTubeMatch.Kind
        if channel.hasSuffix(" - Topic") { kind = .artTrack }
        else if verifiedArtist || channel.hasSuffix("VEVO") { kind = .officialVideo }
        else { kind = .upload }
        return Result(videoId: videoId, title: title, artists: name.isEmpty ? [] : [name], album: nil,
                      channel: channel, duration: duration, kind: kind)
    }

    /// "Labrinth - Topic", "LabrinthVEVO" → "Labrinth".
    static func artistName(ofChannel channel: String) -> String {
        var name = channel
        if name.hasSuffix(" - Topic") { name = String(name.dropLast(8)) }
        if name.hasSuffix("VEVO"), name.count > 4 { name = String(name.dropLast(4)) }
        return name.trimmingCharacters(in: .whitespaces)
    }

    // MARK: Shared

    /// "4:48", "1:02:03" → seconds.
    static func duration(_ text: String) -> TimeInterval? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) }) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count, numbers.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
        return TimeInterval(numbers.reduce(0) { $0 * 60 + $1 })
    }

    /// "1,234,567 views", "1.2M views", "1 view", "No views" (hl=en) → views. nil: not a view count
    /// ("1,234 watching" of a live stream).
    static func viewCount(_ text: String) -> Int? {
        let words = text.trimmingCharacters(in: .whitespaces).lowercased().split(separator: " ")
        guard words.count == 2, words[1] == "views" || words[1] == "view" else { return nil }
        if words[0] == "no" { return 0 }
        var number = words[0].replacingOccurrences(of: ",", with: "")
        let scale: Double
        switch number.last {
        case "k": scale = 1e3
        case "m": scale = 1e6
        case "b": scale = 1e9
        default: scale = 1
        }
        if scale > 1 { number.removeLast() }
        guard let value = Double(number), value >= 0, value.isFinite else { return nil }
        return Int((value * scale).rounded())
    }

    static func visitorData(_ root: [String: Any]) -> String? {
        ((root["responseContext"] as? [String: Any])?["visitorData"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Walks InnerTube's JSON trees.
enum InnerTubeJSON {
    static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Calls `body` with every key and value, depth first; `body` returns true
    /// when it took the value, which is then not descended into.
    static func visit(_ node: Any, _ body: (String, Any) -> Bool) {
        if let dict = node as? [String: Any] {
            for (key, value) in dict where !body(key, value) { visit(value, body) }
        } else if let array = node as? [Any] {
            for value in array { visit(value, body) }
        }
    }

    /// Every value under `key`, in document order for arrays (dictionary order otherwise).
    static func all(_ key: String, in node: Any) -> [Any] {
        var found: [Any] = []
        visit(node) { k, v in
            guard k == key else { return false }
            found.append(v)
            return true
        }
        return found
    }

    static func first(_ key: String, in node: Any) -> Any? {
        if let dict = node as? [String: Any] {
            if let value = dict[key] { return value }
            for value in dict.values { if let found = first(key, in: value) { return found } }
        } else if let array = node as? [Any] {
            for value in array { if let found = first(key, in: value) { return found } }
        }
        return nil
    }

    /// `simpleText`, `runs[].text` or a view model's `content`.
    static func text(_ node: Any?) -> String {
        guard let dict = node as? [String: Any] else { return "" }
        if let simple = dict["simpleText"] as? String { return simple }
        if let content = dict["content"] as? String { return content }
        return (dict["runs"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
    }
}
