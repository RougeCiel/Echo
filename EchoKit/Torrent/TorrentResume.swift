import Foundation

/// What a torrent's resume data (`resumeData.fastresume`, written by
/// libtorrent) tells of its files without starting it: their paths and which
/// are complete. A file's size says nothing: it is there in full, with holes,
/// from the first piece on.
public struct TorrentResume: Sendable {
    /// Paths inside the torrent's folder, as the engine lists them.
    public private(set) var fileNames: [String] = []
    public private(set) var fileSizes: [Int64] = []
    private let pieceLength: Int64
    /// A byte per piece, its first bit set once verified on disk.
    private let pieces: [UInt8]

    /// nil: damaged, or saved before the torrent's metadata came.
    public init?(_ data: Data) {
        var reader = Bencode(bytes: [UInt8](data))
        guard case .dictionary(let root)? = reader.value(), case .dictionary(let info)? = root["info"],
              case .bytes(let pieces)? = root["pieces"], case .integer(let length)? = info["piece length"], length > 0,
              let name = Self.text("name", in: info) else { return nil }
        self.pieces = Array(pieces)
        pieceLength = length
        if case .list(let files)? = info["files"] {
            for file in files {
                guard case .dictionary(let file) = file, case .integer(let size)? = file["length"], size >= 0,
                      case .list(let path)? = file["path.utf-8"] ?? file["path"] else { return nil }
                var parts = [name]
                for part in path {
                    guard case .bytes(let part) = part else { return nil }
                    parts.append(String(decoding: part, as: UTF8.self))
                }
                fileNames.append(parts.joined(separator: "/"))
                fileSizes.append(size)
            }
        } else if case .integer(let size)? = info["length"], size >= 0 {
            fileNames = [name]
            fileSizes = [size]
        } else {
            return nil
        }
        // Never out of the torrent's folder.
        guard !fileNames.contains(where: { $0.split(separator: "/").contains("..") }) else { return nil }
    }

    public func isComplete(_ index: Int) -> Bool {
        guard fileSizes.indices.contains(index), fileSizes[index] > 0 else { return false }
        let start = fileSizes[..<index].reduce(0, +)
        let last = Int((start + fileSizes[index] - 1) / pieceLength)
        guard last < pieces.count else { return false }
        return pieces[Int(start / pieceLength)...last].allSatisfy { $0 & 1 == 1 }
    }

    /// The file of `matcher`'s track in the torrent's `folder`, the one
    /// playback opens. `inImage`: a range of a disc image, which no transition plays.
    public func file(for matcher: TrackFileMatcher, in folder: URL) -> (url: URL?, inImage: Bool) {
        guard let index = matcher.fileIndex(fileNames: fileNames, fileSizes: fileSizes) else { return (nil, false) }
        if case .image = matcher.location(streaming: index, fileNames: fileNames) { return (nil, true) }
        // Built as the engine does (`localURLOfCompleteFileAtIndex:`): the analysis is named after it.
        let url = URL(fileURLWithPath: (folder.path as NSString).appendingPathComponent(fileNames[index]))
        guard isComplete(index),
              (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64 == fileSizes[index] else { return (nil, false) }
        return (url, false)
    }

    private static func text(_ key: String, in info: [String: Bencode.Value]) -> String? {
        guard case .bytes(let bytes)? = info[key + ".utf-8"] ?? info[key], !bytes.isEmpty else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// The encoding of torrents: integers, strings, lists, dictionaries.
private struct Bencode {
    enum Value {
        case integer(Int64)
        case bytes(ArraySlice<UInt8>)
        case list([Value])
        case dictionary([String: Value])
    }

    let bytes: [UInt8]
    private var at = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    mutating func value(depth: Int = 0) -> Value? {
        guard at < bytes.count, depth < 32 else { return nil }
        switch bytes[at] {
        case UInt8(ascii: "i"):
            at += 1
            return number(until: UInt8(ascii: "e")).map(Value.integer)
        case UInt8(ascii: "l"):
            at += 1
            var list: [Value] = []
            while !ended() {
                guard let item = value(depth: depth + 1) else { return nil }
                list.append(item)
            }
            return .list(list)
        case UInt8(ascii: "d"):
            at += 1
            var found: [String: Value] = [:]
            while !ended() {
                guard let key = string(), let item = value(depth: depth + 1) else { return nil }
                found[String(decoding: key, as: UTF8.self)] = item
            }
            return .dictionary(found)
        default:
            return string().map(Value.bytes)
        }
    }

    private mutating func ended() -> Bool {
        guard at < bytes.count, bytes[at] == UInt8(ascii: "e") else { return false }
        at += 1
        return true
    }

    private mutating func number(until end: UInt8) -> Int64? {
        guard let stop = bytes[at...].prefix(21).firstIndex(of: end) else { return nil }
        defer { at = stop + 1 }
        return Int64(String(decoding: bytes[at..<stop], as: UTF8.self))
    }

    private mutating func string() -> ArraySlice<UInt8>? {
        guard at < bytes.count, let length = number(until: UInt8(ascii: ":")), length >= 0, length <= bytes.count - at else { return nil }
        defer { at += Int(length) }
        return bytes[at..<(at + Int(length))]
    }
}
