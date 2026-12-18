import Foundation

/// A `/player` response: the HLS master when the video plays, else why not.
/// Mapped as GlassTube's `unplayableError(status:reason:)`: refused only when
/// there is no `streamingData` and the status is not OK.
enum YouTubePlayer {
    enum Outcome: Equatable, Sendable {
        case playable(hls: URL, duration: TimeInterval?)
        /// Signed-in only: age restriction, LOGIN_REQUIRED.
        case signInRequired(String)
        /// "Sign in to confirm you're not a bot", VPN or proxy refusals.
        case botCheck(String)
        case unavailable(String)
        /// Playable, without an HLS manifest (SABR or adaptive formats only).
        case noHLS
        case unreadable
    }

    static func parse(_ data: Data) -> Outcome {
        guard let root = InnerTubeJSON.object(data) else { return .unreadable }
        let status = root["playabilityStatus"] as? [String: Any] ?? [:]
        let code = status["status"] as? String ?? ""
        let streaming = root["streamingData"] as? [String: Any]
        if streaming == nil, code != "OK" {
            let reason = status["reason"] as? String
                ?? InnerTubeJSON.text(InnerTubeJSON.first("subreason", in: status))
            return refusal(status: code, reason: reason.isEmpty ? code : reason)
        }
        guard let hls = (streaming?["hlsManifestUrl"] as? String).flatMap(URL.init(string:)) else { return .noHLS }
        let details = root["videoDetails"] as? [String: Any]
        let length = (details?["lengthSeconds"] as? String).flatMap(TimeInterval.init)
        return .playable(hls: hls, duration: length.flatMap { $0 > 0 ? $0 : nil })
    }

    static func refusal(status: String, reason: String) -> Outcome {
        let lower = reason.lowercased()
        if lower.contains("not a bot") { return .botCheck(reason) }
        if ["LOGIN_REQUIRED", "AGE_VERIFICATION_REQUIRED", "AGE_CHECK_REQUIRED"].contains(status)
            || ["sign in", "age-restricted", "18+"].contains(where: lower.contains) {
            return .signInRequired(reason)
        }
        if ["vpn", "proxy", "your ip", "bot"].contains(where: lower.contains) { return .botCheck(reason) }
        return .unavailable(reason)
    }
}

/// The audio-only rendition of an HLS master playlist.
enum YouTubeHLS {
    struct Rendition: Equatable, Sendable {
        let url: URL
        let groupId: String
        let codecLabel: String
        /// `YT-EXT-ABSOLUTE-LOUDNESS` (LUFS-like) of the rendition, else of its variants.
        var loudness: Double? = nil
    }

    /// GROUP-ID 234 (AAC-LC, from itag 140) first, else the audio group of the
    /// highest-bandwidth variant; within the group the original language, else
    /// DEFAULT=YES, else the first. nil: the master has no audio rendition.
    static func audioRendition(in manifest: String, masterURL: URL) -> Rendition? {
        let lines = manifest.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        let media = lines.filter {
            $0.hasPrefix("#EXT-X-MEDIA:") && attribute("TYPE", in: $0) == "AUDIO" && attribute("URI", in: $0) != nil
        }
        guard !media.isEmpty else { return nil }
        let variants = lines.filter { $0.hasPrefix("#EXT-X-STREAM-INF:") }
        let bandwidth = { (line: String) in attribute("BANDWIDTH", in: line).flatMap(Int.init) ?? 0 }
        let bestGroup = variants.filter { attribute("AUDIO", in: $0) != nil }.max { bandwidth($0) < bandwidth($1) }
            .flatMap { attribute("AUDIO", in: $0) }
        let groups = ["234", bestGroup].compactMap { $0 }
        let candidates = groups.lazy.map { g in media.filter { attribute("GROUP-ID", in: $0) == g } }.first { !$0.isEmpty } ?? media
        let chosen = candidates.first(where: isOriginalAudio)
            ?? candidates.first { attribute("DEFAULT", in: $0) == "YES" } ?? candidates[0]
        guard let uri = attribute("URI", in: chosen), let url = URL(string: uri, relativeTo: masterURL)?.absoluteURL else { return nil }
        let group = attribute("GROUP-ID", in: chosen) ?? ""
        let codecs = variants.first { attribute("AUDIO", in: $0) == group }.flatMap { attribute("CODECS", in: $0) }
        let loudness = loudness(of: chosen) ?? variants.lazy.filter { attribute("AUDIO", in: $0) == group }.compactMap(loudness(of:)).first
        return Rendition(url: url, groupId: group, codecLabel: codecLabel(group: group, codecs: codecs), loudness: loudness)
    }

    /// The `YT-EXT-ABSOLUTE-LOUDNESS` of a media or variant line.
    static func loudness(of line: String) -> Double? {
        attribute("YT-EXT-ABSOLUTE-LOUDNESS", in: line).flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil }
    }

    /// "AAC 128 kbit/s" for YouTube's group 234, "HE-AAC 48 kbit/s" for 233,
    /// else the audio codec of the variants' CODECS.
    static func codecLabel(group: String?, codecs: String?) -> String {
        switch group {
        case "234": return "AAC 128 kbit/s"
        case "233": return "HE-AAC 48 kbit/s"
        default: break
        }
        let codecs = codecs?.lowercased() ?? ""
        if codecs.contains("mp4a.40.5") || codecs.contains("mp4a.40.29") { return "HE-AAC" }
        if codecs.contains("opus") { return "Opus" }
        if codecs.contains("ac-3") || codecs.contains("ec-3") { return "Dolby Digital" }
        return "AAC"
    }

    /// The label of a master played as is: the audio codec of its best variant.
    static func masterCodecLabel(_ manifest: String) -> String {
        let variants = manifest.components(separatedBy: .newlines).filter { $0.hasPrefix("#EXT-X-STREAM-INF:") }
        let bandwidth = { (line: String) in attribute("BANDWIDTH", in: line).flatMap(Int.init) ?? 0 }
        return codecLabel(group: nil, codecs: variants.max { bandwidth($0) < bandwidth($1) }.flatMap { attribute("CODECS", in: $0) })
    }

    /// When the googlevideo URL stops working: its `expire` query item, or its
    /// `/expire/<epoch>/` path segment (manifest URLs), else `fetchedAt` + 5 h.
    static func expiry(of url: URL, fetchedAt: Date) -> Date {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems?.first { $0.name == "expire" }?.value
        let parts = url.path.split(separator: "/")
        let path = parts.firstIndex(of: "expire").flatMap { parts.index(after: $0) < parts.endIndex ? String(parts[parts.index(after: $0)]) : nil }
        if let epoch = (query ?? path).flatMap(TimeInterval.init), epoch > 0 { return Date(timeIntervalSince1970: epoch) }
        return fetchedAt.addingTimeInterval(5 * 3600)
    }

    /// The original-language rendition of a dubbed video (GlassTube's `hlsMediaLineIsOriginalAudio`).
    static func isOriginalAudio(_ line: String) -> Bool {
        if line.localizedCaseInsensitiveContains("descriptive") { return false }
        if line.localizedCaseInsensitiveContains("original"), !line.localizedCaseInsensitiveContains("dubbed") { return true }
        guard let encoded = attribute("YT-EXT-XTAGS", in: line) else { return false }
        let padded = encoded + String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let data = Data(base64Encoded: padded) else { return false }
        return data.range(of: Data("original".utf8)) != nil && data.range(of: Data("dubbed".utf8)) == nil
            && data.range(of: Data("descriptive".utf8)) == nil
    }

    /// `NAME=value` or `NAME="value"` of an attribute list; whole names only
    /// (`BANDWIDTH` does not match `AVERAGE-BANDWIDTH`).
    static func attribute(_ name: String, in line: String) -> String? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        var rest = line[line.index(after: colon)...]
        while !rest.isEmpty {
            guard let eq = rest.firstIndex(of: "=") else { return nil }
            let key = rest[..<eq].trimmingCharacters(in: .whitespaces)
            var valueStart = rest.index(after: eq)
            let value: Substring
            if valueStart < rest.endIndex, rest[valueStart] == "\"" {
                valueStart = rest.index(after: valueStart)
                guard let close = rest[valueStart...].firstIndex(of: "\"") else { return nil }
                value = rest[valueStart..<close]
                rest = rest[rest.index(after: close)...]
            } else {
                let end = rest[valueStart...].firstIndex(of: ",") ?? rest.endIndex
                value = rest[valueStart..<end]
                rest = rest[end...]
            }
            if key == name { return String(value) }
            if let comma = rest.firstIndex(of: ",") { rest = rest[rest.index(after: comma)...] } else { break }
        }
        return nil
    }
}
