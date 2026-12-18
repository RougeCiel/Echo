import Foundation

/// A VOD HLS media playlist, read to download its segments into one file:
/// packed audio (ID3-prefixed ADTS segments, YouTube's audio groups) or
/// fragmented MP4 (an `#EXT-X-MAP` init section, then the fragments).
/// Pure logic.
public struct HLSMediaPlaylist: Equatable, Sendable {
    /// Something to download: a segment, or the init section.
    public struct Part: Equatable, Sendable {
        public let url: URL
        /// Seconds (`#EXTINF`); 0 for the init section.
        public let duration: TimeInterval
        /// `#EXT-X-BYTERANGE`: the bytes of `url` this part is.
        public let byteRange: Range<Int64>?

        public init(url: URL, duration: TimeInterval, byteRange: Range<Int64>? = nil) {
            self.url = url
            self.duration = duration
            self.byteRange = byteRange
        }

        /// The `Range` request header, when the part is a byte range.
        public var rangeHeader: String? {
            byteRange.map { "bytes=\($0.lowerBound)-\($0.upperBound - 1)" }
        }
    }

    public enum Failure: Error, Equatable, Sendable {
        /// No `#EXTM3U`.
        case notAPlaylist
        /// A master playlist (variants), not a media playlist.
        case masterPlaylist
        /// `#EXT-X-KEY` with a method other than NONE.
        case encrypted(method: String)
        /// No `#EXT-X-ENDLIST` and not `#EXT-X-PLAYLIST-TYPE:VOD`: still growing.
        case live
        case noSegments
        /// Something this reader does not join into one file (several init sections).
        case unsupported(String)
    }

    public let segments: [Part]
    /// `#EXT-X-MAP`: fragmented MP4; the file is this, then the segments.
    public let initMap: Part?

    public var isFragmentedMP4: Bool { initMap != nil }
    /// Sum of the segments' `#EXTINF`.
    public var duration: TimeInterval { segments.reduce(0) { $0 + $1.duration } }
    /// In file order: the init section, then the segments.
    public var parts: [Part] { (initMap.map { [$0] } ?? []) + segments }

    public init(segments: [Part], initMap: Part? = nil) {
        self.segments = segments
        self.initMap = initMap
    }

    /// Reads a media playlist; relative URIs resolve against `url`.
    public static func parse(_ text: String, url: URL) throws -> HLSMediaPlaylist {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = lines.first(where: { !$0.isEmpty }), first.trimmingCharacters(in: ["\u{FEFF}"]) == "#EXTM3U" else {
            throw Failure.notAPlaylist
        }
        var segments: [Part] = []
        var initMap: Part?
        var pendingDuration: TimeInterval?
        var pendingRange: (length: Int64, offset: Int64?)?
        /// End of the previous byte range, and of which URL (implicit offsets continue from it).
        var lastRangeEnd: (url: URL, end: Int64)?
        var vod = false, ended = false

        for line in lines where !line.isEmpty {
            if line.hasPrefix("#EXT-X-STREAM-INF") || line.hasPrefix("#EXT-X-I-FRAME-STREAM-INF") {
                throw Failure.masterPlaylist
            } else if line.hasPrefix("#EXT-X-KEY:") {
                let method = YouTubeHLS.attribute("METHOD", in: line) ?? "NONE"
                if method.uppercased() != "NONE" { throw Failure.encrypted(method: method) }
            } else if line.hasPrefix("#EXT-X-PLAYLIST-TYPE:") {
                vod = line.dropFirst("#EXT-X-PLAYLIST-TYPE:".count).uppercased() == "VOD"
            } else if line == "#EXT-X-ENDLIST" {
                ended = true
            } else if line.hasPrefix("#EXTINF:") {
                let value = line.dropFirst("#EXTINF:".count).split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                pendingDuration = TimeInterval(value.trimmingCharacters(in: .whitespaces)) ?? 0
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                pendingRange = byteRange(String(line.dropFirst("#EXT-X-BYTERANGE:".count)))
            } else if line.hasPrefix("#EXT-X-MAP:") {
                guard let uri = YouTubeHLS.attribute("URI", in: line), let mapURL = resolve(uri, against: url) else {
                    throw Failure.unsupported("EXT-X-MAP without URI")
                }
                let range = YouTubeHLS.attribute("BYTERANGE", in: line).flatMap(byteRange).map { r in
                    (r.offset ?? 0)..<((r.offset ?? 0) + r.length)
                }
                let map = Part(url: mapURL, duration: 0, byteRange: range)
                if let initMap, initMap != map { throw Failure.unsupported("several EXT-X-MAP") }
                initMap = map
            } else if !line.hasPrefix("#") {
                guard let segmentURL = resolve(line, against: url) else { continue }
                var range: Range<Int64>?
                if let pending = pendingRange {
                    let offset = pending.offset ?? (lastRangeEnd?.url == segmentURL ? lastRangeEnd!.end : 0)
                    range = offset..<(offset + pending.length)
                    lastRangeEnd = (segmentURL, offset + pending.length)
                } else {
                    lastRangeEnd = nil
                }
                segments.append(Part(url: segmentURL, duration: pendingDuration ?? 0, byteRange: range))
                pendingDuration = nil
                pendingRange = nil
            }
        }
        guard vod || ended else { throw Failure.live }
        guard !segments.isEmpty else { throw Failure.noSegments }
        return HLSMediaPlaylist(segments: segments, initMap: initMap)
    }

    /// "length[@offset]".
    static func byteRange(_ text: String) -> (length: Int64, offset: Int64?)? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: "@")
        guard let length = parts.first.flatMap({ Int64($0) }), length > 0 else { return nil }
        let offset = parts.count > 1 ? Int64(parts[1]) : nil
        return (length, offset)
    }

    private static func resolve(_ uri: String, against base: URL) -> URL? {
        URL(string: uri, relativeTo: base)?.absoluteURL
    }
}

/// HLS packed audio (RFC 8216 §3.4): each segment is an ID3v2 tag (its
/// timestamp) followed by raw ADTS AAC frames; without the tags, the segments
/// joined are one ADTS stream. Pure logic.
public enum PackedAudio {
    /// `data` without its leading ID3v2 tag(s); untouched when it has none.
    public static func strippingID3(_ data: Data) -> Data {
        var start = data.startIndex
        // Rarely more than one; bounded anyway.
        for _ in 0..<4 {
            guard let length = id3TagLength(data[start...]) else { break }
            start = min(data.endIndex, start + length)
        }
        return start == data.startIndex ? data : Data(data[start...])
    }

    /// Length of the ID3v2 tag at the start of `data` (header, syncsafe size,
    /// footer when its flag is set); nil when `data` does not start with one.
    static func id3TagLength(_ data: Data) -> Int? {
        guard data.count >= 10 else { return nil }
        let b = data.startIndex
        guard data[b] == 0x49, data[b + 1] == 0x44, data[b + 2] == 0x33, // "ID3"
              data[b + 3] != 0xFF, data[b + 4] != 0xFF,
              (6...9).allSatisfy({ data[b + $0] & 0x80 == 0 }) else { return nil }
        let size = Int(data[b + 6]) << 21 | Int(data[b + 7]) << 14 | Int(data[b + 8]) << 7 | Int(data[b + 9])
        let footer = data[b + 5] & 0x10 != 0 ? 10 : 0
        return 10 + size + footer
    }

    /// Whether `data` starts with an ADTS frame header (sync word 0xFFF, layer 0).
    public static func isADTS(_ data: Data) -> Bool {
        guard data.count >= 7 else { return false }
        let b = data.startIndex
        return data[b] == 0xFF && data[b + 1] & 0xF6 == 0xF0
    }
}
