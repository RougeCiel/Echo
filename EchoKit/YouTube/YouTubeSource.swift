import Foundation
import os

private let log = Logger(subsystem: "com.monochrome", category: "youtube")

/// A playable YouTube audio stream: an HLS playlist AVPlayer opens with `headers`.
public struct YouTubeStream: Sendable, Equatable {
    public let videoId: String
    /// The audio-only rendition playlist (m3u8); the HLS master only when it has no audio rendition.
    public let url: URL
    /// For `AVURLAssetHTTPHeaderFieldsKey`: the user agent of the client that signed the URLs.
    public let headers: [String: String]
    /// The YouTube title.
    public let title: String
    public let channel: String
    public let duration: TimeInterval?
    public let kind: YouTubeMatch.Kind
    /// When the URLs stop working.
    public let expires: Date
    /// "AAC 128 kbit/s".
    public let codecLabel: String
    /// YouTube's loudness of the audio (`YT-EXT-ABSOLUTE-LOUDNESS`, LUFS-like): -11 is 7 dB
    /// louder than ReplayGain's -18 reference (`ReplayGainTags.fromLoudness`). nil when absent.
    public let loudness: Double?

    public init(videoId: String, url: URL, headers: [String: String], title: String, channel: String,
                duration: TimeInterval?, kind: YouTubeMatch.Kind, expires: Date, codecLabel: String,
                loudness: Double? = nil) {
        self.videoId = videoId
        self.url = url
        self.headers = headers
        self.title = title
        self.channel = channel
        self.duration = duration
        self.kind = kind
        self.expires = expires
        self.codecLabel = codecLabel
        self.loudness = loudness
    }
}

/// The YouTube video found for a catalog track.
public struct YouTubeMatch: Sendable, Equatable {
    public enum Kind: String, Sendable {
        /// A YouTube Music "song": the label's audio upload on a "- Topic" channel (ATV).
        case artTrack
        /// An official music video (OMV, official artist channel or VEVO).
        case officialVideo
        /// Anything else.
        case upload
    }
    public let videoId: String
    public let title: String
    public let channel: String
    public let duration: TimeInterval?
    public let kind: Kind
    /// 0–100 (`YouTubeMatching.score`).
    public let score: Double

    public init(videoId: String, title: String, channel: String, duration: TimeInterval?, kind: Kind, score: Double) {
        self.videoId = videoId
        self.title = title
        self.channel = channel
        self.duration = duration
        self.kind = kind
        self.score = score
    }
}

/// YouTube as a last source, raced against the torrents: the track is looked
/// for on YouTube Music (by ISRC, then "artist title"), then on the WEB search;
/// the video's HLS audio rendition (AAC) is played directly by AVPlayer.
///
/// - Search: `POST music.youtube.com/youtubei/v1/search` (WEB_REMIX, "Songs"),
///   else `www.youtube.com/youtubei/v1/search` (WEB). Keeps the visitor data.
/// - Stream: `/player` as IOS_PRODUCER, else VISIONOS (with the visitor data);
///   the HLS master is read with that client's user agent for its
///   `#EXT-X-MEDIA TYPE=AUDIO` playlists. No JS player, no PO token: the way
///   GlassTube plays audio only. Adaptive URLs are not used (403 after 1 MiB).
public actor YouTubeSource {
    public static let shared = YouTubeSource()
    public static let sourceName = "YouTube"
    /// A cached stream is dropped this long before its URLs expire, plus the
    /// track's length: a set of hours does not start on URLs about to expire.
    static let expiryMargin: TimeInterval = 10 * 60

    private let transport: HTTPTransport
    /// From the last search (VISIONOS needs it).
    private var visitorData: String?
    /// Per track id, best first; empty: YouTube has none.
    private var matches: [String: [YouTubeMatch]] = [:]
    /// Videos both clients refused (unavailable, sign-in, no HLS): the next match plays instead.
    private var unplayable: Set<String> = []
    /// Per video id.
    private var streams: [String: YouTubeStream] = [:]
    private var matching: [String: Task<[YouTubeMatch], Never>] = [:]
    private var resolving: [String: Task<YouTubeStream?, Never>] = [:]
    /// Until then the player is not asked: YouTube wanted a bot check for two matches in a
    /// row, so it is likely asking it of every video (the whole IP). Asking again only adds
    /// requests (two per match, per track) that can keep the IP flagged.
    private var botCheckedUntil: Date?
    /// How long a bot check of the whole IP is assumed to last.
    static let botCheckPause: TimeInterval = 5 * 60

    public init(transport: HTTPTransport = URLSessionTransport(timeout: 10)) {
        self.transport = transport
    }

    /// The best match for the track (search only; cached per track id, including "no match"). nil: YouTube has none.
    public func match(for track: Track) async -> YouTubeMatch? {
        await candidates(for: track).first { !unplayable.contains($0.videoId) }
    }

    /// Whether YouTube surely has no playable video of the track: its search
    /// answered without a match, or every match refuses to play. False before a
    /// search, or when the search or the player failed (the network, a bot check).
    public func knowsNoVideo(of track: Track) -> Bool {
        guard let known = matches[track.id] else { return false }
        return known.allSatisfy { unplayable.contains($0.videoId) }
    }

    /// The id of a song kept from a YouTube video ("youtube:<video id>").
    public static let idPrefix = "youtube:"

    /// The video a song kept from YouTube plays: the one it was imported from.
    public static func videoId(of track: Track) -> String? {
        track.id.hasPrefix(idPrefix) ? String(track.id.dropFirst(idPrefix.count)) : nil
    }

    /// The video the track was taken from: a song kept from YouTube, a set.
    private static func ownVideo(of track: Track) -> String? {
        videoId(of: track) ?? YouTubeSet.videoId(of: track)
    }

    /// The video found for the track since launch, without asking YouTube.
    public func knownVideo(of track: Track) -> String? {
        matches[track.id]?.first { streams[$0.videoId] != nil }?.videoId
    }

    /// The track's acceptable results, best first (cached).
    private func candidates(for track: Track) async -> [YouTubeMatch] {
        if let known = matches[track.id] { return known }
        // Its own video first; searched for only once that one does not play.
        if let video = Self.ownVideo(of: track), !unplayable.contains(video) {
            return [YouTubeMatch(videoId: video, title: track.title, channel: "",
                                 duration: track.duration > 0 ? track.duration : nil, kind: .upload, score: 100)]
        }
        // A set is its video or nothing: a search by its title would find a song.
        if YouTubeSet.videoId(of: track) != nil { return [] }
        if let running = matching[track.id] { return await running.value }
        let task = Task { await self.search(track) }
        matching[track.id] = task
        let found = await task.value
        if matching[track.id] == task { matching[track.id] = nil }
        return found
    }

    /// A playable audio stream for the track: match (cached), then /player and the HLS master (cached per video id
    /// until 10 min plus the track's length before expiry). nil when none. Concurrent calls for the same track share one lookup.
    public func stream(for track: Track) async -> YouTubeStream? {
        if let running = resolving[track.id] { return await running.value }
        let task = Task { await self.resolve(track) }
        resolving[track.id] = task
        let stream = await task.value
        if resolving[track.id] == task { resolving[track.id] = nil }
        return stream
    }

    /// The same, with fresh URLs (after a 403 or an expired URL): the cached stream for this track is dropped first.
    public func refreshedStream(for track: Track) async -> YouTubeStream? {
        // A site's track (a SoundCloud file being built): YouTube has nothing to
        // refresh, unless it is playing from YouTube (its SoundCloud copy failed,
        // or it is a YouTube set).
        guard !track.isFromSite || matches[track.id] != nil || YouTubeSet.videoId(of: track) != nil else { return nil }
        dropStreams(of: track)
        if let running = resolving[track.id] {
            // Started before the refresh: it may answer the old URLs. Its own caller may
            // not have removed it yet: not joined again.
            _ = await running.value
            if resolving[track.id] == running { resolving[track.id] = nil }
            dropStreams(of: track)
        }
        return await stream(for: track)
    }

    private func dropStreams(of track: Track) {
        if let own = Self.ownVideo(of: track) { streams[own] = nil }
        for match in matches[track.id] ?? [] { streams[match.videoId] = nil }
    }

    // MARK: Search

    private func search(_ track: Track) async -> [YouTubeMatch] {
        let title = TextNormalizer.strippingEditionNoise(track.title).trimmingCharacters(in: .whitespaces)
        let text = "\(track.primaryArtist) \(title.isEmpty ? track.title : title)"
        var steps: [(music: Bool, query: String)] = []
        if let isrc = track.isrc?.trimmingCharacters(in: .whitespaces), !isrc.isEmpty { steps.append((true, isrc)) }
        steps += [(true, text), (false, text)]
        var conclusive = true
        for step in steps {
            guard let page = await searchPage(music: step.music, query: step.query) else { conclusive = false; continue }
            let ranked = YouTubeMatching.ranked(page.results, for: track)
            if let match = ranked.first {
                log.notice("match \(track.id, privacy: .public) → \(match.videoId, privacy: .public) \(match.kind.rawValue, privacy: .public) score \(Int(match.score), privacy: .public) via \(step.music ? "WEB_REMIX" : "WEB", privacy: .public), \(ranked.count - 1, privacy: .public) other(s)")
                matches[track.id] = ranked
                return ranked
            }
        }
        log.notice("no match for \(track.id, privacy: .public)\(conclusive ? "" : " (search failed, not cached)", privacy: .public)")
        if conclusive { matches[track.id] = [] }
        return []
    }

    /// DJ sets, mixes and lives for `query`: one WEB search for videos over 20 minutes,
    /// kept between 20 min and 6 h (`YouTubeSet.sets`). Empty when it fails.
    public func searchSets(_ query: String) async -> [YouTubeSet] {
        guard let page = await searchPage(music: false, query: query, params: YouTubeClient.longVideosFilter) else { return [] }
        return YouTubeSet.sets(from: page.results)
    }

    /// `params`: a WEB search filter (YouTube Music's is always "Songs").
    private func searchPage(music: Bool, query: String, params: String? = nil) async -> YouTubeSearch.Page? {
        let client = music ? YouTubeClient.webRemix : .web
        let request = client.searchRequest(query: query, params: music ? YouTubeClient.songsFilter : params)
        do {
            let (data, status) = try await transport.post(request.url, body: request.body, headers: request.headers)
            guard (200..<300).contains(status) else {
                log.error("search \(client.label, privacy: .public) HTTP \(status, privacy: .public)")
                return nil
            }
            let page = music ? YouTubeSearch.parseMusic(data) : YouTubeSearch.parseWeb(data)
            if let visitor = page?.visitorData { visitorData = visitor }
            return page
        } catch {
            log.error("search \(client.label, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: Stream

    /// A client's answer for a video.
    private enum Attempt {
        case stream(YouTubeStream)
        /// The video does not play (unavailable, sign-in, no HLS).
        case refused
        /// The network, an HTTP error: maybe not next time.
        case failed
        /// "Confirm you're not a bot" for this video: YouTube asks it of some
        /// videos only, so the next match may play; this one, maybe later.
        case botCheck
    }

    /// The best match that plays: one both clients refuse is passed over for the next
    /// (and for good); a failure stops at that match (nil, nothing cached), and so do
    /// two bot checks in a row (see `botCheckedUntil`).
    private func resolve(_ track: Track, again: Bool = true) async -> YouTubeStream? {
        let found = await candidates(for: track)
        let own = Self.ownVideo(of: track)
        let triedOwn = own.map { o in found.contains { $0.videoId == o } } ?? false
        var botCheckedInARow = 0
        for match in found where !unplayable.contains(match.videoId) {
            if let cached = streams[match.videoId],
               cached.expires.timeIntervalSinceNow > Self.expiryMargin + max(0, track.duration) { return cached }
            if let until = botCheckedUntil, until > Date() { return nil }
            var refused = true
            var botChecked = false
            for client in [YouTubeClient.iOSProducer, .visionOS] {
                switch await stream(match, client: client) {
                case .stream(let stream):
                    streams[match.videoId] = stream
                    return stream
                case .refused: continue
                case .botCheck: botChecked = true
                case .failed: refused = false
                }
            }
            guard refused else { return nil }
            if botChecked {
                botCheckedInARow += 1
                if botCheckedInARow >= 2 {
                    log.notice("bot check for two matches in a row: YouTube is not asked for \(Int(Self.botCheckPause / 60), privacy: .public) min")
                    botCheckedUntil = Date().addingTimeInterval(Self.botCheckPause)
                    return nil
                }
                // Not for good: the next match now, this one again another time.
                log.notice("\(match.videoId, privacy: .public) asks for a bot check: the next match for \(track.id, privacy: .public)")
                continue
            }
            botCheckedInARow = 0
            log.notice("\(match.videoId, privacy: .public) does not play: the next match for \(track.id, privacy: .public)")
            unplayable.insert(match.videoId)
        }
        // Its own video removed or private: the song is searched for (not a set's).
        if again, triedOwn, let own, unplayable.contains(own), matches[track.id] == nil, YouTubeSet.videoId(of: track) == nil {
            return await resolve(track, again: false)
        }
        return nil
    }

    private func stream(_ match: YouTubeMatch, client: YouTubeClient) async -> Attempt {
        let id = match.videoId
        let request = client.playerRequest(videoId: id, visitorData: visitorData)
        let outcome: YouTubePlayer.Outcome
        do {
            let (data, status) = try await transport.post(request.url, body: request.body, headers: request.headers)
            guard (200..<300).contains(status) else {
                log.error("player \(client.label, privacy: .public) \(id, privacy: .public) HTTP \(status, privacy: .public)")
                return .failed
            }
            outcome = YouTubePlayer.parse(data)
        } catch {
            log.error("player \(client.label, privacy: .public) \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return .failed
        }
        guard case let .playable(master, duration) = outcome else {
            log.notice("player \(client.label, privacy: .public) \(id, privacy: .public): \(String(describing: outcome), privacy: .public)")
            switch outcome {
            case .signInRequired, .unavailable, .noHLS: return .refused
            case .botCheck: return .botCheck
            default: return .failed
            }
        }
        let headers = ["User-Agent": client.userAgent]
        guard let (data, status) = try? await transport.get(master, headers: headers), (200..<300).contains(status),
              let manifest = String(data: data, encoding: .utf8), manifest.hasPrefix("#EXTM3U") else {
            log.error("HLS master \(client.label, privacy: .public) \(id, privacy: .public) unreadable")
            return .failed
        }
        let rendition = YouTubeHLS.audioRendition(in: manifest, masterURL: master)
        let url = rendition?.url ?? master
        log.notice("stream \(id, privacy: .public) via \(client.label, privacy: .public): \(rendition.map { "audio group \($0.groupId), loudness \($0.loudness.map { String($0) } ?? "?")" } ?? "master", privacy: .public)")
        return .stream(YouTubeStream(videoId: id, url: url, headers: headers, title: match.title, channel: match.channel,
                                     duration: duration ?? match.duration, kind: match.kind,
                                     expires: YouTubeHLS.expiry(of: url, fetchedAt: Date()),
                                     codecLabel: rendition?.codecLabel ?? YouTubeHLS.masterCodecLabel(manifest),
                                     loudness: rendition?.loudness))
    }
}
