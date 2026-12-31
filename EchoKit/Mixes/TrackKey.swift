import Foundation

/// The key of a track and how far to trust it, from the notes that stand out
/// in what was heard of it. Techno often has none that is clear: a doubtful
/// one is kept, never to be looked for again, but counts as unknown.
public struct TrackKey: Codable, Equatable, Sendable {
    public var key: DJKey
    /// 0…1.
    public var trust: Double
    /// How much of the track was heard: 30 for Deezer's excerpt.
    public var seconds: Double

    public init(key: DJKey, trust: Double, seconds: Double) {
        self.key = key
        self.trust = trust
        self.seconds = seconds
    }

    /// Below this, unknown. Half of 257 excerpts of techno are above; of 30 s
    /// windows above, eight in ten go with the key of the whole track, and
    /// six in ten of those below.
    static let minTrust = 0.2

    /// The key AutoMix DJ found in a whole file: it says none when unsure,
    /// and is trusted as those it finds are here, by the median.
    public init(whole key: DJKey, seconds: Double) {
        self.init(key: key, trust: 0.5, seconds: seconds)
    }

    /// nil: nothing to hear. `notes`: as `notes(_:)` gives them, several
    /// parts of a track added up.
    public init?(notes: [Double], seconds: Double) {
        guard notes.count == 12, notes.contains(where: { $0 > 0 }) else { return nil }
        let all = Self.fits(notes)
        let best = all[0]
        // Its relative or a neighbour next in line changes little: only the
        // best key that would clash with it makes it doubtful.
        let rival = all.first { Self.steps($0.key, best.key) > 1 }?.fit ?? 0
        func unit(_ x: Double) -> Double { min(1, max(0, x)) }
        self.init(key: best.key, trust: unit((best.fit - 0.5) / 0.3) * unit((best.fit - rival) / 0.25), seconds: seconds)
    }

    /// Steps between two keys on the circle of fifths, a minor counted as its
    /// relative major: 0 the same notes, 1 all but one. AutoMix DJ counts them so too.
    public static func steps(_ a: DJKey, _ b: DJKey) -> Int {
        func place(_ key: DJKey) -> Int { ((key.tonic + (key.minor ? 3 : 0)) * 7) % 12 }
        let d = abs(place(a) - place(b))
        // A fifth apart and one minor, the other major: further than it looks.
        return min(d, 12 - d) + (d != 0 && a.minor != b.minor ? 1 : 0)
    }

    // Krumhansl and Kessler's profiles of how much each degree is heard.
    private static let major = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    private static let minor = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    /// Every key, the one those twelve notes fit best first, -1 to 1.
    static func fits(_ notes: [Double]) -> [(key: DJKey, fit: Double)] {
        (0..<12).flatMap { tonic -> [(key: DJKey, fit: Double)] in
            let turned = (0..<12).map { notes[($0 + tonic) % 12] }
            return [(DJKey(tonic: tonic, minor: false), DJCues.correlation(turned, major)), (DJKey(tonic: tonic, minor: true), DJCues.correlation(turned, minor))]
        }.sorted { $0.fit > $1.fit }
    }

    /// How much each of the twelve notes stands out from 110 to 1800 Hz in
    /// audio at `AudioAnalyzer.sampleRate`, each moment counting the same, as
    /// `DJCues.key` hears a whole file. Empty: too short.
    static func notes(_ samples: [Float]) -> [Double] {
        DJCues.notes(DJSamples(samples), rate: AudioAnalyzer.sampleRate, size: 16384, step: 8192, least: 4, quiet: 1e-5) ?? []
    }
}

public extension TrackKey {
    /// The key told by several windows of one track; nil: nothing to hear.
    init?(_ windows: [AudioAnalysis]) {
        let heard = windows.filter { $0.notes.count == 12 }
        self.init(notes: (0..<12).map { i in heard.reduce(0) { $0 + $1.notes[i] } }, seconds: heard.reduce(0) { $0 + $1.end - $1.start })
    }
}
