import Foundation

/// What a music torrent's name says about its content.
public struct ParsedReleaseName: Hashable, Sendable {
    public enum Format: String, Sendable, Comparable {
        case flac, alac, mp3, aac, opus, ogg, ape, wavpack, dsd, wav, unknown

        /// AVPlayer plays it without VLC / a decoder of our own.
        public var isNativelyPlayable: Bool {
            switch self {
            case .flac, .alac, .mp3, .aac, .wav, .unknown: return true
            case .opus, .ogg: return TrackFileMatcher.oggPlayable
            case .ape, .wavpack, .dsd: return false
            }
        }

        public static func < (a: Format, b: Format) -> Bool { a.rawValue < b.rawValue }
    }

    public var format: Format = .unknown
    /// 24 for "24bit" / "24-96"; nil when the name says nothing.
    public var bitDepth: Int?
    /// kHz, e.g. 96.
    public var sampleRate: Int?
    /// kbps for lossy releases (320, 256…); "V0" is reported as 245.
    public var bitrate: Int?
    public var year: Int?
    /// Discography, anthology, "complete", box set: may hold the release among others.
    public var isCollection = false
    /// 5.1, surround, DTS, SACD multichannel: not a stereo stream.
    public var isMultichannel = false
    /// Vinyl rips: often 24/96+ and noisy; ranked below digital sources.
    public var isVinyl = false
    /// One big file per disc ("one .mp3", "image + cue", "[CUE]").
    public var isSingleImage = false
}

public enum ReleaseNameParser {
    public static func parse(_ raw: String) -> ParsedReleaseName {
        let s = raw.lowercased()
        var r = ParsedReleaseName()

        func has(_ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }
        func firstMatch(_ pattern: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
            return (0..<m.numberOfRanges).map { i in
                Range(m.range(at: i), in: s).map { String(s[$0]) } ?? ""
            }
        }

        // Format, most specific first.
        if has(#"\b(dsd\d*|dsf|dff|sacd[- ]?iso)\b"#) { r.format = .dsd }
        else if has(#"\balac\b"#) { r.format = .alac }
        else if has(#"\bflac\b"#) { r.format = .flac }
        else if has(#"\bape\b|monkey'?s audio"#) { r.format = .ape }
        else if has(#"\b(wavpack|wv)\b"#) { r.format = .wavpack }
        else if has(#"\bopus\b"#) { r.format = .opus }
        else if has(#"\b(ogg|vorbis)\b"#) { r.format = .ogg }
        else if has(#"\b(aac|m4a|itunes plus)\b"#) { r.format = .aac }
        else if has(#"\bmp3\b|\b(320|256|192|128|v0|v2)\s?(kbps|kbs|k)?\b"#) { r.format = .mp3 }
        else if has(#"\bwav\b"#) { r.format = .wav }
        else if has(#"\blossless\b"#) { r.format = .flac }

        // Hi-res: "24bit", "24-96", "24/192", "[24B-96kHz]"
        if let m = firstMatch(#"\b(16|24|32)\s?(?:bit|b)?\s?[-/ ]\s?(44(?:\.1)?|48|88(?:\.2)?|96|176(?:\.4)?|192|352|384)\s?(?:khz)?\b"#) {
            r.bitDepth = Int(m[1])
            r.sampleRate = Int(Double(m[2]) ?? 0)
        } else if let m = firstMatch(#"\b(16|24|32)[- ]?bits?\b"#) {
            r.bitDepth = Int(m[1])
        }
        if r.sampleRate == nil, let m = firstMatch(#"\b(44(?:\.1)?|48|88(?:\.2)?|96|176(?:\.4)?|192)\s?khz\b"#) {
            r.sampleRate = Int(Double(m[1]) ?? 0)
        }

        if let m = firstMatch(#"\b(320|256|224|192|160|128)\s?(?:kbps|kbs|kb/s|k)\b"#) {
            r.bitrate = Int(m[1])
        } else if has(#"\bv0\b"#) {
            r.bitrate = 245
        } else if r.format == .mp3, has(#"\b320\b"#) {
            r.bitrate = 320
        }

        if let m = firstMatch(#"[\(\[\{ ](19[5-9]\d|20[0-4]\d)[\)\]\} ]"#) ?? firstMatch(#"\b(19[5-9]\d|20[0-4]\d)\b"#) {
            r.year = Int(m[1])
        }

        r.isCollection = has(#"discograph|anthology|complete (albums|works|collection)|box ?set|collection|\b\d+ albums\b|\(\d{4}\s?-\s?\d{4}\)"#)
        r.isMultichannel = has(#"\b5\.1\b|surround|\bdts\b|multichannel|quad\b|\batmos\b"#)
        r.isVinyl = has(#"vinyl|\blp rip\b|\bvinylrip\b"#)
        r.isSingleImage = has(#"\bcue\b|one \.?(mp3|flac)|single file|\bimage\b"#)
        return r
    }
}
