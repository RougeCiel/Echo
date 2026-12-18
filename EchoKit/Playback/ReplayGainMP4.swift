import Foundation

/// MP4/M4A ReplayGain: iTunes freeform atoms (`----` items: `mean`
/// com.apple.iTunes, `name` replaygain_track_gain…, `data` UTF-8) in
/// moov/udta/meta/ilst, as foobar2000 and Echo's YouTube files write them.
/// And loudness (LUFS) turned into ReplayGain. Pure logic.
extension ReplayGainTags {
    /// ReplayGain 2.0's reference loudness, in LUFS.
    public static let referenceLoudness = -18.0
    /// A `moov` bigger than this is not read (covers make them a few MB at most).
    static let maxMoovSize: Int64 = 64 << 20

    /// From a measured loudness (LUFS, e.g. `YouTubeStream.loudness`): track gain
    /// -18 - loudness (-11 → -7 dB). `peak`: the linear sample peak (1: full scale).
    public static func fromLoudness(_ loudness: Double?, peak: Double?) -> ReplayGainTags {
        ReplayGainTags(trackGain: loudness.map { referenceLoudness - $0 }, trackPeak: peak)
    }

    /// "-6.99 dB", as a gain is written in tags.
    public static func gainText(_ db: Double) -> String { String(format: "%.2f dB", db) }

    /// "1.042000", as a peak is written in tags.
    public static func peakText(_ peak: Double) -> String { String(format: "%.6f", peak) }

    /// The values set, as tag name ("replaygain_track_gain"…) and text, to write
    /// as iTunes freeform atoms (mean com.apple.iTunes) or Vorbis comments.
    public var fields: [(name: String, value: String)] {
        [("replaygain_track_gain", trackGain.map(Self.gainText)), ("replaygain_track_peak", trackPeak.map(Self.peakText)),
         ("replaygain_album_gain", albumGain.map(Self.gainText)), ("replaygain_album_peak", albumPeak.map(Self.peakText))]
            .compactMap { name, value in value.map { (name, $0) } }
    }

    /// Whether `data` starts like an MP4/M4A/MOV file (an `ftyp` box first).
    public static func isMP4(_ data: Data) -> Bool {
        data.count >= 8 && data.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8)
    }

    /// From an MP4 file whose `moov` may be anywhere (after `mdat` when written
    /// without "fast start"): walks the top-level box headers through `read`
    /// (`offset`, `count` → the bytes, nil when unreadable) and reads only the
    /// `moov`. `length`: the file's size. Nil when it has no ReplayGain.
    public static func readMP4(length: Int64, read: (_ offset: Int64, _ count: Int) -> Data?) -> ReplayGainTags? {
        var offset: Int64 = 0
        for _ in 0..<256 {
            guard offset + 8 <= length, let head = read(offset, 16).map({ [UInt8]($0) }),
                  let header = MP4Box.header(head, at: 0, limit: head.count) else { return nil }
            let size = header.size ?? (length - offset)
            guard size >= Int64(header.headerLength) else { return nil }
            if header.type == "moov" {
                guard size <= maxMoovSize, offset + size <= length,
                      let moov = read(offset, Int(size)).map({ [UInt8]($0) }), moov.count == Int(size) else { return nil }
                var tags = ReplayGainTags()
                readMoov(moov, body: header.headerLength..<moov.count) { tags.set($0, $1) }
                return tags.isEmpty ? nil : tags
            }
            offset += size
        }
        return nil
    }

    /// The top-level boxes in `range`: the `moov` when it is all there.
    static func readMP4(_ b: [UInt8], in range: Range<Int>, _ found: (String, String) -> Void) {
        for box in MP4Box.children(b, in: range) where box.type == "moov" {
            readMoov(b, body: box.body, found)
        }
    }

    private static func readMoov(_ b: [UInt8], body: Range<Int>, _ found: (String, String) -> Void) {
        for box in MP4Box.children(b, in: body) {
            switch box.type {
            case "udta":
                for meta in MP4Box.children(b, in: box.body) where meta.type == "meta" { readMeta(b, body: meta.body, found) }
            case "meta":
                readMeta(b, body: box.body, found)
            default: break
            }
        }
    }

    /// `meta` is a full box in MP4 (version and flags before its children), a
    /// plain one in some QuickTime files: whichever reads as boxes.
    private static func readMeta(_ b: [UInt8], body: Range<Int>, _ found: (String, String) -> Void) {
        for skip in [4, 0] where body.lowerBound + skip <= body.upperBound {
            let children = MP4Box.children(b, in: (body.lowerBound + skip)..<body.upperBound)
            guard children.contains(where: { $0.type == "hdlr" || $0.type == "ilst" }) else { continue }
            for ilst in children where ilst.type == "ilst" { readItems(b, body: ilst.body, found) }
            return
        }
    }

    /// `----` items: `mean` and `name` (full boxes: 4 bytes, then the text),
    /// `data` (type and locale: 8 bytes, then the value).
    private static func readItems(_ b: [UInt8], body: Range<Int>, _ found: (String, String) -> Void) {
        for item in MP4Box.children(b, in: body) where item.type == "----" {
            var name: String?, value: String?
            for part in MP4Box.children(b, in: item.body) {
                switch part.type {
                case "name" where part.body.count >= 4:
                    name = String(bytes: b[(part.body.lowerBound + 4)..<part.body.upperBound], encoding: .utf8)
                case "data" where part.body.count >= 8 && value == nil:
                    value = String(bytes: b[(part.body.lowerBound + 8)..<part.body.upperBound], encoding: .utf8)
                default: break
                }
            }
            if let name, let value {
                found(name.trimmingCharacters(in: .whitespacesAndNewlines),
                      value.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0"))))
            }
        }
    }
}

/// ISO base media file format boxes (MP4, M4A, MOV).
enum MP4Box {
    struct Header: Equatable {
        let type: String
        /// The whole box, header included; nil: up to the end of its container.
        let size: Int64?
        let headerLength: Int
    }

    /// The header at `p`: 32-bit size and type, then a 64-bit size when the first is 1.
    static func header(_ b: [UInt8], at p: Int, limit: Int) -> Header? {
        guard p >= 0, p + 8 <= limit, limit <= b.count else { return nil }
        let typeBytes = b[(p + 4)..<(p + 8)]
        // Printable ASCII, or © (0xA9) of iTunes' "©nam"-style atoms.
        guard typeBytes.allSatisfy({ (0x20...0x7E).contains($0) || $0 == 0xA9 }) else { return nil }
        let type = String(typeBytes.map { Character(Unicode.Scalar($0)) })
        let size32 = UInt32(b[p]) << 24 | UInt32(b[p + 1]) << 16 | UInt32(b[p + 2]) << 8 | UInt32(b[p + 3])
        switch size32 {
        case 0:
            return Header(type: type, size: nil, headerLength: 8)
        case 1:
            guard p + 16 <= limit else { return nil }
            let size64 = (8..<16).reduce(UInt64(0)) { $0 << 8 | UInt64(b[p + $1]) }
            guard size64 >= 16, size64 <= UInt64(Int64.max) else { return nil }
            return Header(type: type, size: Int64(size64), headerLength: 16)
        default:
            guard size32 >= 8 else { return nil }
            return Header(type: type, size: Int64(size32), headerLength: 8)
        }
    }

    /// The boxes in `range` that lie wholly inside it, with their contents' range.
    static func children(_ b: [UInt8], in range: Range<Int>) -> [(type: String, body: Range<Int>)] {
        var result: [(type: String, body: Range<Int>)] = []
        var p = range.lowerBound
        let end = min(range.upperBound, b.count)
        while result.count < 10_000, let header = header(b, at: p, limit: end) {
            let size = header.size ?? Int64(end - p)
            guard size >= Int64(header.headerLength), size <= Int64(end - p) else { break }
            let next = p + Int(size)
            result.append((header.type, (p + header.headerLength)..<next))
            p = next
        }
        return result
    }
}
