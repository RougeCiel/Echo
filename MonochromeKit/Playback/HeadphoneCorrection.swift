import Foundation

/// One filter of a parametric EQ, as AutoEQ writes them.
public struct ParametricFilter: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case peak = "PK", lowShelf = "LSC", highShelf = "HSC"
    }

    public var kind: Kind
    public var frequency: Double
    public var gain: Double
    public var q: Double

    public init(kind: Kind, frequency: Double, gain: Double, q: Double) {
        self.kind = kind
        self.frequency = frequency
        self.gain = gain
        self.q = q
    }

    public func biquad(sampleRate: Double) -> Biquad {
        switch kind {
        case .peak: return .peaking(frequency: frequency, q: q, gainDB: gain, sampleRate: sampleRate)
        case .lowShelf: return .shelf(low: true, frequency: frequency, q: q, gainDB: gain, sampleRate: sampleRate)
        case .highShelf: return .shelf(low: false, frequency: frequency, q: q, gainDB: gain, sampleRate: sampleRate)
        }
    }
}

/// A headphone's correction toward a neutral target (AutoEQ, MIT licence):
/// a preamp that keeps the boosts from clipping, and up to ten filters.
public struct HeadphoneProfile: Codable, Equatable, Sendable {
    public var name: String
    /// Who measured it (oratory1990, crinacle…).
    public var source: String
    public var preamp: Double
    public var filters: [ParametricFilter]

    public init(name: String, source: String, preamp: Double, filters: [ParametricFilter]) {
        self.name = name
        self.source = source
        self.preamp = preamp
        self.filters = filters
    }

    /// AutoEQ's "ParametricEQ.txt" (Equalizer APO's syntax):
    /// `Preamp: -6.3 dB` then `Filter 1: ON PK Fc 105 Hz Gain 6.5 dB Q 0.70`.
    /// Nil when no filter could be read.
    public static func parse(_ text: String, name: String, source: String) -> HeadphoneProfile? {
        var preamp = 0.0
        var filters: [ParametricFilter] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let words = raw.split(separator: " ").map(String.init)
            if words.first == "Preamp:", words.count >= 2, let db = Double(words[1]) {
                preamp = db
                continue
            }
            guard words.first == "Filter", words.contains("ON"),
                  let kind = words.lazy.compactMap(ParametricFilter.Kind.init(rawValue:)).first,
                  let fc = value(after: "Fc", in: words), let gain = value(after: "Gain", in: words)
            else { continue }
            let q = value(after: "Q", in: words) ?? 0.707
            guard fc > 0, q > 0 else { continue }
            filters.append(ParametricFilter(kind: kind, frequency: fc, gain: gain, q: q))
        }
        guard !filters.isEmpty else { return nil }
        return HeadphoneProfile(name: name, source: source, preamp: preamp, filters: filters)
    }

    private static func value(after key: String, in words: [String]) -> Double? {
        guard let i = words.firstIndex(of: key), i + 1 < words.count else { return nil }
        return Double(words[i + 1])
    }
}

public extension Biquad {
    /// RBJ Audio EQ Cookbook shelf, with Q as its slope (AutoEQ uses 0.7).
    static func shelf(low: Bool, frequency: Double, q: Double, gainDB: Double, sampleRate: Double) -> Biquad {
        guard gainDB != 0, sampleRate > 0, frequency > 0, frequency < sampleRate / 2, q > 0 else { return .identity }
        let a = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let cosw = cos(w0)
        let alpha = sin(w0) / (2 * q)
        let s = 2 * sqrt(a) * alpha
        let sign: Double = low ? 1 : -1
        // Low shelf; the high shelf flips the sign of the cos terms.
        let b0 = a * ((a + 1) - sign * (a - 1) * cosw + s)
        let b1 = sign * 2 * a * ((a - 1) - sign * (a + 1) * cosw)
        let b2 = a * ((a + 1) - sign * (a - 1) * cosw - s)
        let a0 = (a + 1) + sign * (a - 1) * cosw + s
        let a1 = -sign * 2 * ((a - 1) + sign * (a + 1) * cosw)
        let a2 = (a + 1) + sign * (a - 1) * cosw - s
        return Biquad(b0: Float(b0 / a0), b1: Float(b1 / a0), b2: Float(b2 / a0), a1: Float(a1 / a0), a2: Float(a2 / a0))
    }
}

/// One measured headphone in AutoEQ's index.
public struct AutoEQEntry: Hashable, Identifiable, Sendable {
    public var name: String
    public var source: String
    /// The measurement rig, when the source used several.
    public var rig: String?
    /// Folder under `results/`, percent-encoded as in the index.
    public var path: String

    public var id: String { path }

    public var profileURL: URL? {
        guard let file = path.split(separator: "/").last else { return nil }
        return URL(string: "\(AutoEQIndex.resultsURL)/\(path)/\(file)%20ParametricEQ.txt")
    }
}

/// AutoEQ's results/INDEX.md: `- [Name](./source/rig/Name) by source on rig`.
public enum AutoEQIndex {
    public static let resultsURL = "https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results"
    public static var indexURL: URL { URL(string: "\(resultsURL)/INDEX.md")! }

    /// Sources AutoEQ recommends first, best first.
    static let preferredSources = ["oratory1990", "crinacle", "Rtings", "Innerfidelity", "Headphone.com Legacy"]

    public static func parse(_ markdown: String) -> [AutoEQEntry] {
        markdown.split(whereSeparator: \.isNewline).compactMap { line in
            guard line.hasPrefix("- ["), let mid = line.range(of: "](./"),
                  let by = line.range(of: ") by ", range: mid.upperBound..<line.endIndex) else { return nil }
            let name = String(line[line.index(line.startIndex, offsetBy: 3)..<mid.lowerBound])
            let path = String(line[mid.upperBound..<by.lowerBound])
            let credit = line[by.upperBound...]
            let parts = credit.components(separatedBy: " on ")
            let source = parts[0].trimmingCharacters(in: .whitespaces)
            let rig = parts.count > 1 ? parts.dropFirst().joined(separator: " on ") : nil
            guard !name.isEmpty, !path.isEmpty, !source.isEmpty else { return nil }
            return AutoEQEntry(name: name, source: source, rig: rig, path: path)
        }
    }

    /// Entries whose name holds every word of `query`, best measurements first.
    public static func search(_ query: String, in entries: [AutoEQEntry], limit: Int = 100) -> [AutoEQEntry] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        let matches = entries.filter { entry in
            let name = entry.name.lowercased()
            return words.allSatisfy { name.contains($0) }
        }
        func rank(_ e: AutoEQEntry) -> Int { preferredSources.firstIndex(of: e.source) ?? preferredSources.count }
        return Array(matches.sorted { a, b in
            let an = a.name.lowercased(), bn = b.name.lowercased()
            // Names starting with the query come first, then shorter names.
            let ap = an.hasPrefix(words[0]), bp = bn.hasPrefix(words[0])
            if ap != bp { return ap }
            if an != bn { return an.count != bn.count ? an.count < bn.count : an < bn }
            return rank(a) < rank(b)
        }.prefix(limit))
    }
}

/// Downloads AutoEQ's index (about 850 KB, kept a week) and profiles.
public actor AutoEQCatalog {
    private let transport: HTTPTransport
    private let cacheFile: URL?
    private var entries: [AutoEQEntry]?

    public init(transport: HTTPTransport = URLSessionTransport(), cacheDirectory: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first) {
        self.transport = transport
        self.cacheFile = cacheDirectory?.appendingPathComponent("autoeq-index.md")
    }

    public func index() async throws -> [AutoEQEntry] {
        if let entries { return entries }
        if let cacheFile, let date = (try? cacheFile.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           Date().timeIntervalSince(date) < 7 * 86_400, let text = try? String(contentsOf: cacheFile, encoding: .utf8) {
            let parsed = AutoEQIndex.parse(text)
            if !parsed.isEmpty { entries = parsed; return parsed }
        }
        let (data, status) = try await transport.get(AutoEQIndex.indexURL, headers: [:])
        guard status == 200, let text = String(data: data, encoding: .utf8) else { throw URLError(.badServerResponse) }
        let parsed = AutoEQIndex.parse(text)
        guard !parsed.isEmpty else { throw URLError(.cannotParseResponse) }
        if let cacheFile { try? data.write(to: cacheFile, options: .atomic) }
        entries = parsed
        return parsed
    }

    public func profile(_ entry: AutoEQEntry) async throws -> HeadphoneProfile {
        guard let url = entry.profileURL else { throw URLError(.badURL) }
        let (data, status) = try await transport.get(url, headers: [:])
        guard status == 200, let text = String(data: data, encoding: .utf8),
              let profile = HeadphoneProfile.parse(text, name: entry.name, source: entry.source)
        else { throw URLError(.cannotParseResponse) }
        return profile
    }
}
