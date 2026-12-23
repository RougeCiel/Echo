import Foundation

/// One InnerTube client: its host, key, headers and context. WEB, IOS_PRODUCER
/// and VISIONOS come from GlassTube (smarttube-tvos, origin/main,
/// SmartTubeCore InnerTubeClients.swift and InnerTubeClientProfile.swift):
/// names, versions, user agents, contexts, hosts and keys exactly as there.
/// WEB_REMIX (YouTube Music search) is not a GlassTube client; its version was
/// checked live on 2026-12-18. Signed out: no cookie, no token, nothing personal.
struct YouTubeClient: Sendable {
    /// Log label.
    let label: String
    let baseURL: URL
    let apiKey: String
    /// Adds `prettyPrint=false` after the key.
    let compactResponse: Bool
    /// User agent, client name and version, Origin.
    let headers: [String: String]
    /// Sends the visitor data as `X-Goog-Visitor-Id` (and in the context, for `/player`).
    let sendsVisitorData: Bool
    let client: [String: String]

    /// The user agent its googlevideo URLs must be fetched with.
    var userAgent: String { headers["User-Agent"] ?? Self.webUserAgent }

    // MARK: Hosts and keys

    static let webBaseURL = URL(string: "https://www.youtube.com/youtubei/v1")!
    static let musicBaseURL = URL(string: "https://music.youtube.com/youtubei/v1")!
    /// Public InnerTube key of YouTube's own web client, not a secret.
    static let webAPIKey = "AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8"
    static let origin = "https://www.youtube.com"
    /// GlassTube's `InnerTubeClients.Web.userAgent`.
    static let webUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    /// YouTube Music's "Songs" search filter.
    static let songsFilter = "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"
    /// The WEB search's "Over 20 minutes" filter (`sp`: duration 2, i.e. long; 3 is
    /// "4–20 minutes"). Checked live on 2026-12-23: every result over 55 min.
    static let longVideosFilter = "EgIYAg%3D%3D"

    // MARK: Clients

    /// WEB on www.youtube.com: search. GlassTube sends no user agent of its own
    /// here; the browser one keeps URLSession's "Echo/0.1" out.
    static let web = YouTubeClient(
        label: "WEB", baseURL: webBaseURL, apiKey: webAPIKey, compactResponse: false,
        headers: ["X-YouTube-Client-Name": "1", "X-YouTube-Client-Version": "2.20260708.00.00",
                  "Origin": origin, "User-Agent": webUserAgent],
        sendsVisitorData: false,
        client: ["hl": "en", "gl": "US", "clientName": "WEB", "clientVersion": "2.20260708.00.00"])

    /// WEB_REMIX on music.youtube.com: the "Songs" search, which finds art tracks.
    static let webRemix = YouTubeClient(
        label: "WEB_REMIX", baseURL: musicBaseURL, apiKey: webAPIKey, compactResponse: true,
        headers: ["X-YouTube-Client-Name": "67", "X-YouTube-Client-Version": "1.20261210.01.00",
                  "Origin": "https://music.youtube.com", "User-Agent": webUserAgent],
        sendsVisitorData: false,
        client: ["clientName": "WEB_REMIX", "clientVersion": "1.20261210.01.00", "hl": "en", "gl": "US"])

    /// YouTube Studio for iOS `/player`: HLS with no visitor data needed.
    static let iOSProducer = YouTubeClient(
        label: "IOS_PRODUCER", baseURL: webBaseURL, apiKey: webAPIKey, compactResponse: true,
        headers: ["X-YouTube-Client-Name": "92", "X-YouTube-Client-Version": "0.147.945",
                  "User-Agent": "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
                  "Origin": origin],
        sendsVisitorData: true,
        client: ["clientName": "IOS_PRODUCER", "clientVersion": "0.147.945", "deviceMake": "Apple",
                 "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82"])

    /// visionOS `/player`: HLS; without visitor data it answers LOGIN_REQUIRED (bot check).
    static let visionOS: YouTubeClient = {
        let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
        return YouTubeClient(
            label: "VISIONOS", baseURL: webBaseURL, apiKey: webAPIKey, compactResponse: true,
            headers: ["X-YouTube-Client-Name": "101", "X-YouTube-Client-Version": "1.02",
                      "User-Agent": userAgent, "Origin": origin],
            sendsVisitorData: true,
            client: ["clientName": "VISIONOS", "clientVersion": "1.02", "deviceMake": "Apple",
                     "deviceModel": "RealityDevice17,1", "userAgent": userAgent, "osName": "visionOS",
                     "osVersion": "26.5.23O471"])
    }()

    // MARK: Requests

    struct Request {
        let url: URL
        let body: Data
        let headers: [String: String]
    }

    /// A POST to `endpoint` with `fields` beside the context.
    func request(_ endpoint: String, fields: [String: Any], visitorData: String?) -> Request {
        var components = URLComponents(url: baseURL.appendingPathComponent(endpoint), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "key", value: apiKey)]
            + (compactResponse ? [URLQueryItem(name: "prettyPrint", value: "false")] : [])
        var context = client
        var headers = headers.merging(["Content-Type": "application/json"]) { $1 }
        if sendsVisitorData, let visitorData {
            context["visitorData"] = visitorData
            headers["X-Goog-Visitor-Id"] = visitorData
        }
        var body = fields
        body["context"] = ["client": context]
        let data = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
        return Request(url: components.url!, body: data, headers: headers)
    }

    /// GlassTube's `playerBody(_:videoId:visitorDataInClient: true, wantsHTML5: true)`.
    func playerRequest(videoId: String, visitorData: String?) -> Request {
        request("player", fields: [
            "videoId": videoId, "racyCheckOk": true, "contentCheckOk": true,
            "playbackContext": ["contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS"]],
        ], visitorData: visitorData)
    }

    func searchRequest(query: String, params: String? = nil) -> Request {
        var fields: [String: Any] = ["query": query]
        if let params { fields["params"] = params }
        return request("search", fields: fields, visitorData: nil)
    }
}
