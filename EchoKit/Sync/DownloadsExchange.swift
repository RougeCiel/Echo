import Foundation

/// The downloads one device takes from another on the same Wi-Fi: what the
/// other keeps, then each file in parts, one request per part.
public enum DownloadsExchange {
    struct Request: Codable {
        enum Ask: Codable {
            case list
            case part(path: String, offset: Int64)
        }

        var downloads: Ask
    }

    /// What a device keeps, only the tracks whose file is there.
    public struct Listing: Codable, Sendable {
        public var releases: [OfflineRelease]
        /// Of each file, by path.
        public var sizes: [String: Int64]

        public init(releases: [OfflineRelease] = [], sizes: [String: Int64] = [:]) {
            self.releases = releases
            self.sizes = sizes
        }
    }

    struct Part: Codable {
        var path: String
        var offset: Int64
        var size: Int64
        /// The file's date: another one, and the parts are not of the same file.
        var changed: Date
        var data: Data
    }

    public enum Failure: Error {
        /// The device left, or no longer has the file.
        case lost
        /// Replaced there on the way.
        case changed
    }

    /// Of one part: a YouTube track in one or two, well within the time a connection is given.
    static let partSize = 4 << 20

    // MARK: The device that has them

    /// nil when `data` asks for no downloads, or for a file that is none of them.
    public static func reply(to data: Data, library: OfflineLibrary, directory: URL) -> Data? {
        guard let request = try? JSONDecoder().decode(Request.self, from: data) else { return nil }
        switch request.downloads {
        case .list:
            return try? JSONEncoder().encode(listing(of: library, in: directory))
        case .part(let path, let offset):
            // Nothing but the downloads leaves this device.
            guard isSafe(path), library.usesFile(path), offset >= 0 else { return nil }
            let file = directory.appendingPathComponent(path)
            guard let found = attributes(of: file), offset < found.size || found.size == 0,
                  let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            guard (try? handle.seek(toOffset: UInt64(offset))) != nil,
                  let bytes = try? handle.read(upToCount: partSize) else { return nil }
            // Not JSON, which would write the sound as text.
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            return try? encoder.encode(Part(path: path, offset: offset, size: found.size, changed: found.changed, data: bytes))
        }
    }

    static func listing(of library: OfflineLibrary, in directory: URL) -> Listing {
        var listing = Listing()
        for var release in library.releases {
            release.tracks = release.tracks.filter { track in
                guard isSafe(track.path) else { return false }
                if listing.sizes[track.path] != nil { return true }
                guard let size = attributes(of: directory.appendingPathComponent(track.path))?.size, size > 0 else { return false }
                listing.sizes[track.path] = size
                return true
            }
            if !release.tracks.isEmpty { listing.releases.append(release) }
        }
        return listing
    }

    private static func attributes(of file: URL) -> (size: Int64, changed: Date)? {
        guard let found = try? FileManager.default.attributesOfItem(atPath: file.path), found[.type] as? FileAttributeType == .typeRegular,
              let size = found[.size] as? Int64 else { return nil }
        return (size, found[.modificationDate] as? Date ?? .distantPast)
    }

    // MARK: The device that lacks them

    public static var listRequest: Data? { try? JSONEncoder().encode(Request(downloads: .list)) }

    /// nil: not a listing. Without the files whose path leads elsewhere.
    public static func listing(from data: Data) -> Listing? {
        guard var listing = try? JSONDecoder().decode(Listing.self, from: data) else { return nil }
        listing.releases = listing.releases.compactMap { release in
            var release = release
            release.tracks.removeAll { !isSafe($0.path) || listing.sizes[$0.path] ?? 0 <= 0 }
            return release.tracks.isEmpty ? nil : release
        }
        return listing
    }

    /// Among the declined: a whole release, whatever its tracks.
    public static func declining(release id: String) -> String { "release:" + id }

    /// The tracks to take of each release: those not kept here, nor deleted here.
    public static func wanted(of releases: [OfflineRelease], kept: Set<String>, declined: Set<String>) -> [(release: OfflineRelease, tracks: Set<String>)] {
        releases.compactMap { release in
            guard !declined.contains(declining(release: release.id)) else { return nil }
            let tracks = Set(release.tracks.map(\.track.id)).subtracting(kept).subtracting(declined)
            return tracks.isEmpty ? nil : (release, tracks)
        }
    }

    /// A path that came from the network: a file in a folder of the downloads, nothing else.
    static func isSafe(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        // « ...And Justice for All » is a fine name for a torrent's folder.
        return parts.count > 1 && !parts[0].hasPrefix(".") && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }
    }

    /// Where the file goes here. `isHere`: that very file already is, for another track.
    public static func place(for path: String, size: Int64, track id: String, library: OfflineLibrary, directory: URL) -> (path: String, isHere: Bool) {
        guard library.usesFile(path), let here = attributes(of: directory.appendingPathComponent(path)) else { return (path, false) }
        if here.size == size { return (path, true) }
        // Another track's file of the same name.
        let name = path as NSString, ext = name.pathExtension
        let own = name.deletingPathExtension + " (\(OfflineFileNames.safe(id, fallback: "-", limit: 40)))"
        return (ext.isEmpty ? own : own + "." + ext, false)
    }

    /// The whole file at `path` on the other device, into `file`. `ask` sends a
    /// request there and returns its answer; `progress`: bytes so far.
    public static func fetch(_ path: String, to file: URL, pause: Duration = .seconds(1), progress: (Int64) async -> Void = { _ in },
                             ask: (Data) async -> Data?) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: file)
        do {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            var offset: Int64 = 0, first: Part?
            while first.map({ offset < $0.size }) ?? true {
                let part = try await part(of: path, at: offset, pause: pause, ask: ask)
                if let first, first.size != part.size || first.changed != part.changed { throw Failure.changed }
                guard !part.data.isEmpty, offset + Int64(part.data.count) <= part.size else { throw Failure.lost }
                try handle.write(contentsOf: part.data)
                offset += Int64(part.data.count)
                if first == nil { first = Part(path: path, offset: 0, size: part.size, changed: part.changed, data: Data()) }
                await progress(offset)
            }
        } catch {
            try? fm.removeItem(at: file)
            throw error
        }
    }

    private static func part(of path: String, at offset: Int64, pause: Duration, ask: (Data) async -> Data?) async throws -> Part {
        let request = try JSONEncoder().encode(Request(downloads: .part(path: path, offset: offset)))
        for attempt in 0..<3 {
            if attempt > 0 { try await Task.sleep(for: pause) }
            try Task.checkCancellation()
            if let answer = await ask(request), let part = try? PropertyListDecoder().decode(Part.self, from: answer),
               part.path == path, part.offset == offset { return part }
        }
        try Task.checkCancellation()
        throw Failure.lost
    }
}
