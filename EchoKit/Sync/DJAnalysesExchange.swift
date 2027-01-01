import Foundation

/// The DJ's analyses one device asks another for, on the same Wi-Fi: made
/// once on the Mac, they serve the iPhone, for the files whose sound is the
/// same (`DJSound`). Asked a few at a time until there are no more. Of the
/// two devices' analyses, the most recently used are kept, within the limit.
public enum DJAnalysesExchange {
    public struct Request: Codable, Sendable {
        /// Those it has already, and when each was last used.
        public var analysesKept: [String: Date]
        /// How many it keeps, 0: all.
        public var limit: Int
        /// Those not used since are not wanted: the listener erased them.
        public var since: Date
    }

    public struct Reply: Codable, Sendable {
        public struct One: Codable, Sendable {
            public var data: Data
            public var used: Date
        }

        public var analyses: [String: One]
        /// Others are left to ask for.
        public var hasMore: Bool
    }

    /// Of one reply, before it is compressed.
    static let most = 6 << 20

    public static func request(for analyses: DJAnalyses, limit: Int, since: Date = .distantPast) -> Data? {
        try? JSONEncoder().encode(Request(analysesKept: analyses.used(), limit: limit, since: since))
    }

    /// nil when `data` asks for no analyses.
    public static func reply(to data: Data, from analyses: DJAnalyses) -> Data? {
        guard let request = try? JSONDecoder().decode(Request.self, from: data) else { return nil }
        return try? JSONEncoder().encode(analyses.reply(to: request))
    }

    /// Keeps what came. nil: not a reply, or nothing new; else whether to ask again.
    public static func take(_ data: Data, in analyses: DJAnalyses, limit: Int) -> Bool? {
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data), analyses.take(reply.analyses) > 0 else { return nil }
        analyses.prune(to: limit)
        return reply.hasMore
    }
}

extension DJAnalyses {
    /// Every analysis, by name, and when it was last used.
    func used() -> [String: Date] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return Dictionary(files.filter { $0.lastPathComponent.hasPrefix("track-") }.map {
            ($0.lastPathComponent, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
        }, uniquingKeysWith: max)
    }

    /// Named by its sound: the others mean nothing elsewhere. A name that
    /// came from the network is a file's name here: nothing else passes.
    static func isShareable(_ name: String) -> Bool {
        guard name.hasPrefix(soundPrefix), name.hasSuffix(".json") else { return false }
        let id = name.dropFirst(soundPrefix.count).dropLast(5)
        return id.count == 24 && id.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// The most recently used first, those that would stay within the limit.
    func reply(to request: DJAnalysesExchange.Request) -> DJAnalysesExchange.Reply {
        let wanted = used().filter { Self.isShareable($0.key) && request.analysesKept[$0.key] == nil && $0.value > request.since }
            .sorted { $0.value > $1.value }
        let theirs = request.analysesKept.values.sorted(by: >)
        var found: [String: DJAnalysesExchange.Reply.One] = [:], bytes = 0, newer = 0
        for (n, one) in wanted.enumerated() {
            while newer < theirs.count, theirs[newer] >= one.value { newer += 1 }
            if request.limit > 0, n + newer >= request.limit { break }
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(one.key)) else { continue }
            if bytes > 0, bytes + data.count > DJAnalysesExchange.most { return .init(analyses: found, hasMore: true) }
            found[one.key] = .init(data: data, used: one.value)
            bytes += data.count
        }
        return .init(analyses: found, hasMore: false)
    }

    /// How many were kept, as last used there.
    func take(_ found: [String: DJAnalysesExchange.Reply.One]) -> Int {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        return found.reduce(0) { count, one in
            guard Self.isShareable(one.key), let track = try? JSONDecoder().decode(DJTrack.self, from: one.value.data),
                  track.version == DJTrack.version, !track.voiceless else { return count }
            let place = directory.appendingPathComponent(one.key)
            // Made here meanwhile.
            guard !fm.fileExists(atPath: place.path), (try? one.value.data.write(to: place, options: .atomic)) != nil else { return count }
            try? fm.setAttributes([.modificationDate: min(one.value.used, Date())], ofItemAtPath: place.path)
            try? fm.removeItem(at: Self.voiceless(place))
            return count + 1
        }
    }
}
