import Foundation

/// Writes catalog metadata and the cover into a FLAC (Vorbis comments and a
/// PICTURE block) or MP3 (ID3v2.4) file's bytes. Audio data is left untouched;
/// other formats are returned as they are.
public enum AudioTagWriter {
    public struct Tags: Equatable, Sendable {
        public var title: String
        public var artist: String
        public var album: String
        public var albumArtist: String
        public var trackNumber: Int?
        public var trackTotal: Int?
        public var discNumber: Int?
        public var discTotal: Int?
        public var year: Int?
        public var isrc: String?
        public var label: String?

        public init(track: Track, release: Release) {
            title = track.title
            artist = track.artistLine
            album = release.title
            albumArtist = release.artistLine
            trackNumber = track.trackNumber
            trackTotal = release.trackCount ?? (release.tracks.isEmpty ? nil : release.tracks.count)
            discNumber = track.discNumber
            discTotal = release.discCount
            year = release.year
            isrc = track.isrc
            label = release.label
        }
    }

    public enum Format { case flac, mp3, other }

    public static func format(of data: Data) -> Format {
        if data.starts(with: Array("fLaC".utf8)) { return .flac }
        if data.starts(with: Array("ID3".utf8)) { return .mp3 }
        if data.count > 2, data[data.startIndex] == 0xFF, data[data.startIndex + 1] & 0xE0 == 0xE0 { return .mp3 }
        return .other
    }

    /// `data` tagged; `cover`: a JPEG or PNG.
    public static func tagged(_ data: Data, tags: Tags, cover: Data?) -> Data {
        switch format(of: data) {
        case .flac: return flac(data, tags: tags, cover: cover) ?? data
        case .mp3: return mp3(data, tags: tags, cover: cover)
        case .other: return data
        }
    }

    public static func coverMime(_ cover: Data) -> String {
        cover.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg"
    }

    // MARK: FLAC

    static func vorbisFields(_ tags: Tags) -> [(String, String)] {
        var f: [(String, String)] = [("TITLE", tags.title), ("ARTIST", tags.artist), ("ALBUM", tags.album), ("ALBUMARTIST", tags.albumArtist)]
        if let n = tags.trackNumber { f.append(("TRACKNUMBER", "\(n)")) }
        if let n = tags.trackTotal { f.append(("TRACKTOTAL", "\(n)")) }
        if let n = tags.discNumber { f.append(("DISCNUMBER", "\(n)")) }
        if let n = tags.discTotal { f.append(("DISCTOTAL", "\(n)")) }
        if let y = tags.year { f.append(("DATE", "\(y)")) }
        if let s = tags.isrc, !s.isEmpty { f.append(("ISRC", s)) }
        if let s = tags.label, !s.isEmpty { f.append(("LABEL", s)) }
        return f.filter { !$0.1.isEmpty }
    }

    static func flac(_ data: Data, tags: Tags, cover: Data?) -> Data? {
        let bytes = [UInt8](data)
        var offset = 4
        var kept: [(type: UInt8, body: ArraySlice<UInt8>)] = []
        var oldComments: [String] = []
        var vendor = "Echo"
        var last = false
        while !last {
            guard offset + 4 <= bytes.count else { return nil }
            let header = bytes[offset]
            last = header & 0x80 != 0
            let type = header & 0x7F
            let length = Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            let start = offset + 4
            guard start + length <= bytes.count else { return nil }
            let body = bytes[start..<start + length]
            switch type {
            case 4:
                if let parsed = parseVorbis(body) { vendor = parsed.vendor; oldComments = parsed.comments }
            case 6, 1: break // pictures and padding are written again
            default: kept.append((type, body))
            }
            offset = start + length
        }
        guard kept.first?.type == 0 else { return nil } // STREAMINFO first
        let ours = Set(vorbisFields(tags).map(\.0))
        var comments = oldComments.filter { c in
            let key = c.split(separator: "=", maxSplits: 1).first.map { $0.uppercased() } ?? ""
            return !ours.contains(key) && key != "TOTALTRACKS" && key != "TOTALDISCS"
        }
        comments += vorbisFields(tags).map { "\($0.0)=\($0.1)" }
        var blocks = kept.map { ($0.type, [UInt8]($0.body)) }
        blocks.append((4, vorbisBody(vendor: vendor, comments: comments)))
        if let cover { blocks.append((6, pictureBody(cover))) }
        blocks.append((1, [UInt8](repeating: 0, count: 4096)))
        var out = [UInt8]("fLaC".utf8)
        for (i, block) in blocks.enumerated() {
            guard block.1.count < 1 << 24 else { return nil }
            out.append((i == blocks.count - 1 ? 0x80 : 0) | block.0)
            out += [UInt8(block.1.count >> 16 & 0xFF), UInt8(block.1.count >> 8 & 0xFF), UInt8(block.1.count & 0xFF)]
            out += block.1
        }
        out += bytes[offset...]
        return Data(out)
    }

    static func parseVorbis(_ body: ArraySlice<UInt8>) -> (vendor: String, comments: [String])? {
        var i = body.startIndex
        func le32() -> Int? {
            guard i + 4 <= body.endIndex else { return nil }
            defer { i += 4 }
            return Int(body[i]) | Int(body[i + 1]) << 8 | Int(body[i + 2]) << 16 | Int(body[i + 3]) << 24
        }
        func string(_ n: Int) -> String? {
            guard n >= 0, i + n <= body.endIndex else { return nil }
            defer { i += n }
            return String(decoding: body[i..<i + n], as: UTF8.self)
        }
        guard let vl = le32(), let vendor = string(vl), let count = le32() else { return nil }
        var comments: [String] = []
        for _ in 0..<min(count, 10_000) {
            guard let n = le32(), let c = string(n) else { return nil }
            comments.append(c)
        }
        return (vendor, comments)
    }

    static func vorbisBody(vendor: String, comments: [String]) -> [UInt8] {
        func le32(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24 & 0xFF)] }
        var out = le32(vendor.utf8.count) + Array(vendor.utf8) + le32(comments.count)
        for c in comments { out += le32(c.utf8.count) + Array(c.utf8) }
        return out
    }

    static func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

    static func pictureBody(_ cover: Data) -> [UInt8] {
        let mime = Array(coverMime(cover).utf8)
        return be32(3) + be32(mime.count) + mime + be32(0) + be32(0) + be32(0) + be32(0) + be32(0) + be32(cover.count) + [UInt8](cover)
    }

    // MARK: MP3

    static func mp3(_ data: Data, tags: Tags, cover: Data?) -> Data {
        var audio = data
        if data.starts(with: Array("ID3".utf8)), data.count >= 10 {
            let b = [UInt8](data.prefix(10))
            let size = Int(b[6]) << 21 | Int(b[7]) << 14 | Int(b[8]) << 7 | Int(b[9])
            let footer = b[5] & 0x10 != 0 ? 10 : 0
            let end = 10 + size + footer
            if end <= data.count { audio = data.subdata(in: data.startIndex + end..<data.endIndex) }
        }
        return Data(id3(tags: tags, cover: cover)) + audio
    }

    static func syncsafe(_ v: Int) -> [UInt8] {
        [UInt8(v >> 21 & 0x7F), UInt8(v >> 14 & 0x7F), UInt8(v >> 7 & 0x7F), UInt8(v & 0x7F)]
    }

    static func id3(tags: Tags, cover: Data?) -> [UInt8] {
        func frame(_ id: String, _ body: [UInt8]) -> [UInt8] { Array(id.utf8) + syncsafe(body.count) + [0, 0] + body }
        func text(_ id: String, _ value: String?) -> [UInt8] {
            guard let value, !value.isEmpty else { return [] }
            return frame(id, [3] + Array(value.utf8))
        }
        func pair(_ n: Int?, _ total: Int?) -> String? { n.map { n in total.map { "\(n)/\($0)" } ?? "\(n)" } }
        var frames = text("TIT2", tags.title) + text("TPE1", tags.artist) + text("TALB", tags.album) + text("TPE2", tags.albumArtist)
        frames += text("TRCK", pair(tags.trackNumber, tags.trackTotal)) + text("TPOS", pair(tags.discNumber, tags.discTotal))
        frames += text("TDRC", tags.year.map(String.init)) + text("TSRC", tags.isrc) + text("TPUB", tags.label)
        if let cover { frames += frame("APIC", [3] + Array(coverMime(cover).utf8) + [0, 3, 0] + [UInt8](cover)) }
        frames += [UInt8](repeating: 0, count: 1024) // padding
        return Array("ID3".utf8) + [4, 0, 0] + syncsafe(frames.count) + frames
    }
}
