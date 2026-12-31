import Foundation

/// What one analysis of a track's middle measured (AutoMix's 30 s window).
/// The raw values are kept, not the energy: its formula can change without
/// measuring anything again.
public struct TrackSound: Codable, Equatable, Sendable {
    /// The window's tempo, nil when no steady pulse was found.
    public var bpm: Double?
    /// 0…1: how clearly the pulse stands out (`AudioAnalysis.confidence`).
    public var pulse: Double
    /// Mean RMS level by power, dB full scale.
    public var loudnessDB: Double
    /// Mean level below 130 Hz by power, dB (`AudioAnalysis.bass`'s scale).
    public var bassDB: Double
    /// Onset peaks a second: a dense beat has many, a slow ballad few.
    public var onsetRate: Double

    public init(bpm: Double?, pulse: Double, loudnessDB: Double, bassDB: Double, onsetRate: Double) {
        self.bpm = bpm
        self.pulse = pulse
        self.loudnessDB = loudnessDB
        self.bassDB = bassDB
        self.onsetRate = onsetRate
    }

    /// The measures of a window; nil when it holds less than 10 s (a file
    /// that could not be read whole says nothing of the track).
    public static func measure(_ a: AudioAnalysis) -> TrackSound? {
        guard a.end - a.start >= 10, a.onset.count > 2 else { return nil }
        let loudness = Double(a.powerMean(a.loudness, from: a.start, to: a.end))
        let bass = a.bass.isEmpty ? -120 : Double(a.powerMean(a.bass, from: a.start, to: a.end))
        // Peaks above the mean by half a deviation, 3 frames (70 ms) apart at least.
        let o = a.onset
        let mean = o.reduce(0, +) / Float(o.count)
        let deviation = (o.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(o.count)).squareRoot()
        var peaks = 0, last = -3
        for i in 1..<(o.count - 1) where o[i] > o[i - 1] && o[i] >= o[i + 1] && o[i] > mean + 0.5 * deviation && i - last >= 3 {
            peaks += 1
            last = i
        }
        return TrackSound(bpm: AudioAnalyzer.dancedTempo(a), pulse: a.confidence, loudnessDB: loudness, bassDB: bass,
                          onsetRate: Double(peaks) / (a.end - a.start))
    }

    /// 0 (calm) … 1 (intense): 35 % loudness, 30 % onset density, 15 %
    /// bass against the whole, 20 % tempo (80 to 160 BPM, a steady pulse
    /// only). Not calibrated on real tracks yet: a synthetic kick loop at
    /// 128 BPM reads about 0.6, a soft hum near 0.1.
    public var energy: Double {
        func unit(_ x: Double, _ low: Double, _ high: Double) -> Double { min(1, max(0, (x - low) / (high - low))) }
        let tempo = bpm.flatMap { pulse >= TrackTempo.minPulse ? unit($0, 80, 160) : nil } ?? 0.4
        return 0.35 * unit(loudnessDB, -28, -10) + 0.30 * unit(onsetRate, 0.5, 6)
            + 0.15 * unit(bassDB - loudnessDB, -20, 5) + 0.20 * tempo
    }
}

/// What is known of one track's tempo, energy and key: Deezer's figures
/// and what a local analysis measured.
public struct TrackTempo: Codable, Equatable, Sendable {
    /// Deezer's tempo; its 0 (« unknown », frequent) is stored as nil.
    public var deezerBPM: Double?
    /// Deezer's `gain`: the track's average level in dB, though nothing
    /// documents it (hard techno -6, melodic techno -10, a piano -20, and it
    /// follows the levels measured here). `SoundTaste` reads it.
    public var deezerGain: Double?
    /// When Deezer was asked: never asked again.
    public var deezerCheckedAt: Date?
    public var sound: TrackSound?
    /// When Deezer's excerpt was asked for: it has none, or it was measured.
    public var excerptCheckedAt: Date?
    /// Its key, doubtful ones too (`TrackKey.minTrust`). Files saved before
    /// it was looked for have none.
    public var key: TrackKey?
    /// When the excerpt was asked for its key.
    public var keyCheckedAt: Date?

    public init(deezerBPM: Double? = nil, deezerGain: Double? = nil, deezerCheckedAt: Date? = nil, sound: TrackSound? = nil) {
        self.deezerBPM = deezerBPM.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        self.deezerGain = deezerGain
        self.deezerCheckedAt = deezerCheckedAt
        self.sound = sound
    }

    /// AutoMix's own floor for a pulse worth beatmatching.
    static let minPulse = 0.3

    /// The tempo and how far to trust it (0…1). Analysis and Deezer within
    /// 4 % (double or half time too): the analysis, 0.9. The analysis
    /// alone: 0.4 + its pulse, if the pulse is steady enough. Deezer alone:
    /// 0.6. They disagree: the analysis with a clear pulse, else Deezer, 0.4.
    public var bpm: (value: Double, trust: Double)? {
        let measured = sound.flatMap { s in s.bpm.flatMap { $0 > 0 && s.pulse >= Self.minPulse ? ($0, s.pulse) : nil } }
        switch (measured, deezerBPM) {
        case let ((value, pulse)?, deezer?):
            if FlowOrder.tempoGap(value, deezer) <= FlowOrder.closeGap { return (value, 0.9) }
            return pulse >= 0.4 ? (value, 0.4) : (deezer, 0.4)
        case let ((value, pulse)?, nil):
            return (value, min(1, 0.4 + pulse))
        case let (nil, deezer?):
            return (deezer, 0.6)
        case (nil, nil):
            return nil
        }
    }

    /// The tempo as danced to, 100 to 200: a beat read at half its speed
    /// counts as the whole one. Only a tempo worth trusting.
    public var pace: Double? {
        guard let bpm, bpm.trust >= 0.5 else { return nil }
        var value = bpm.value
        while value < 100 { value *= 2 }
        while value > 200 { value /= 2 }
        return value
    }

    /// The average level Deezer gives, in dB; its 0 is « unknown ».
    public var level: Double? { deezerGain.flatMap { $0 < 0 && $0.isFinite ? $0 : nil } }

    /// The key and how far to trust it; nil when unknown or doubtful.
    public var knownKey: (key: DJKey, trust: Double)? {
        key.flatMap { $0.trust >= TrackKey.minTrust ? ($0.key, $0.trust) : nil }
    }

    /// The measured energy, if a file was analysed.
    public var energy: Double? { sound?.energy }
}

/// Every track's `TrackTempo`, by track id (Application
/// Support/Monochrome/track-tempo.json). A track's figures never change:
/// kept for good.
public struct TempoCache: Codable, Equatable, Sendable {
    public var version = 1
    public var tracks: [String: TrackTempo] = [:]

    public init(tracks: [String: TrackTempo] = [:]) { self.tracks = tracks }

    public subscript(id: String) -> TrackTempo? { tracks[id] }

    /// A Deezer track id (digits only) not asked about yet.
    public func needsDeezer(_ id: String) -> Bool {
        Self.isDeezerId(id) && tracks[id]?.deezerCheckedAt == nil
    }

    /// A Deezer track whose tempo nothing tells yet, and whose excerpt was
    /// never listened to.
    public func needsExcerpt(_ id: String) -> Bool {
        Self.isDeezerId(id) && tracks[id]?.bpm == nil && tracks[id]?.sound == nil && tracks[id]?.excerptCheckedAt == nil
    }

    /// A Deezer track whose key was never looked for, its excerpt there to be heard.
    public func needsKey(_ id: String) -> Bool {
        guard Self.isDeezerId(id) else { return false }
        guard let t = tracks[id] else { return true }
        return t.key == nil && t.keyCheckedAt == nil && (t.excerptCheckedAt == nil || t.sound != nil)
    }

    /// The excerpts worth hearing for a list of tracks, those whose tempo is
    /// unknown too first. Together with those heard in the last 24 hours,
    /// `daily` at most.
    public func keysToLearn(_ ids: [String], limit: Int, daily: Int, now: Date) -> [String] {
        var seen = Set<String>()
        let wanted = ids.filter { needsKey($0) && seen.insert($0).inserted }
        let today = tracks.values.count { $0.keyCheckedAt.map { now.timeIntervalSince($0) < 86400 } ?? false }
        return Array((wanted.filter(needsExcerpt) + wanted.filter { !needsExcerpt($0) }).prefix(max(0, min(limit, daily - today))))
    }

    /// What a track's excerpt measured (nil: it has none, or says nothing).
    /// A file measured since is a better source: kept.
    public mutating func record(excerpt sound: TrackSound?, key: TrackKey? = nil, for id: String, at date: Date) {
        guard !id.isEmpty else { return }
        var t = tracks[id] ?? TrackTempo()
        if t.sound == nil { t.sound = sound }
        t.excerptCheckedAt = date
        t.keyCheckedAt = date
        tracks[id] = t
        if let key { record(key, for: id) }
    }

    /// A key heard on more of the track replaces one heard on less.
    public mutating func record(_ key: TrackKey, for id: String) {
        guard !id.isEmpty, key.seconds > tracks[id]?.key?.seconds ?? 0 else { return }
        tracks[id, default: TrackTempo()].key = key
    }

    /// Other sources' ids hold a « : » (« yt:… »).
    public static func isDeezerId(_ id: String) -> Bool { !id.isEmpty && id.allSatisfy(\.isASCII) && id.allSatisfy(\.isNumber) }

    public mutating func record(_ sound: TrackSound, for id: String) {
        guard !id.isEmpty else { return }
        tracks[id, default: TrackTempo()].sound = sound
    }

    /// Deezer's answer (a nil bpm and gain: it gave none).
    public mutating func record(deezerBPM bpm: Double?, gain: Double?, for id: String, at date: Date) {
        guard !id.isEmpty else { return }
        var t = tracks[id] ?? TrackTempo()
        t.deezerBPM = bpm.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        t.deezerGain = gain
        t.deezerCheckedAt = date
        tracks[id] = t
    }

    /// Any error (no file, a damaged one, a later version) gives an empty
    /// cache: the figures are gathered again.
    public static func load(from url: URL) -> TempoCache {
        guard let data = try? Data(contentsOf: url) else { return TempoCache() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let cache = try? decoder.decode(TempoCache.self, from: data), cache.version == 1 else { return TempoCache() }
        return cache
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
