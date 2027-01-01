import Accelerate
import CryptoKit
import Foundation

/// Describes a whole file for AutoMix DJ: its beat to the millisecond, its
/// drops, its voice, its loops.
public enum DJAnalyzer {
    /// Analyses a local file, off the main thread. Throws `DJRefusal` when
    /// it cannot be read or has no beat at all, `CancellationError` when
    /// cancelled. A beat too loose for DJ cuts comes with a `refusal`.
    public static func analyse(_ url: URL) async throws -> DJTrack {
        try analyse(url, voice: true)
    }

    static func analyse(_ url: URL, voice: Bool) throws -> DJTrack {
        guard let source = DJAudioSource(url) else { throw DJRefusal("unreadable file") }
        guard source.announced <= DJSchedule.lengths.upperBound else { throw DJRefusal("too long") }
        guard let e = try DJEnvelopes.read(url), e.duration > 45 else { throw DJRefusal("too short") }
        let finder = DJGridFinder(e)
        guard let grid = try finder.grid() else { throw DJRefusal("no steady beat") }
        try DJPace.check()
        var cues = DJCues(finder, grid)
        let heard = voice ? try DJVocals.windows(url) : []
        cues.hear(heard ?? [])
        try DJPace.check()
        let drops = cues.drops()
        let floor = cues.groove * 1e-4, audible = stride(from: 0, to: e.count, by: 50).filter {
            vDSP.mean(e.full[$0..<min(e.count, $0 + 50)]) > floor
        }
        var track = DJTrack(
            sampleRate: e.sampleRate, duration: e.duration, musicStart: Double(audible.first ?? 0) / e.rate,
            musicEnd: min(e.duration, Double((audible.last ?? e.count) + 50) / e.rate), bpm: grid.bpm, firstBeat: grid.first,
            refusal: grid.refusal ?? (cues.kick.contains(true) ? nil : "no kick"), drops: drops, kick: cues.kick,
            bands: (0..<cues.count).map { n in cues.bands.map { rounded(djDecibels($0[n])) } },
            level: cues.level.map { rounded(djDecibels($0)) }, vocal: cues.vocal.map(rounded), groove: rounded(djDecibels(cues.groove)),
            peak: e.peak, phrases: cues.phrases(), hooks: cues.hooks(drops), key: cues.key(),
            anchors: grid.anchors, voiceless: heard == nil, notes: cues.notes(), rhythm: cues.rhythm())
        track.attacks = try attacks(track, DJReader(url))
        return track
    }

    /// Where its kicks strike, for `DJTrack.attacks`.
    private static func attacks(_ track: DJTrack, _ reader: DJReader) throws -> Data {
        let rate = reader.rate, count = track.kick.count
        var found = Data(repeating: 255, count: 4 * count)
        // 64 beats at a time, for the memory.
        for first in stride(from: 0, to: count, by: 64) where track.kick[first..<min(count, first + 64)].contains(true) {
            try DJPace.check()
            let last = min(count, first + 64), from = Int(track.time(ofBeat: Double(first) - 2) * rate)
            let whole = try reader.read(from, Int(track.time(ofBeat: Double(last) + 2) * rate) - from).mono
            var thin = whole
            vDSP.subtract(whole, DJEffects.low(whole, cutoff: 150, rate: rate), result: &thin)
            let bands = [DJAttacks.Bands(whole, rate: rate), DJAttacks.Bands(thin, rate: rate)]
            for kind in 0..<4 {
                let heard = DJAttacks(bands[kind / 2], click: kind % 2 == 1)
                for n in first..<last where track.kick[n] {
                    let at = track.time(ofBeat: Double(n)) * rate - Double(from)
                    if let near = heard.near(at, within: 0.02 * rate) { found[4 * n + kind] = UInt8(max(0, min(254, (((near - at) / rate * 1000 + 25) * 5).rounded()))) }
                }
            }
        }
        return found
    }

    private static func rounded(_ x: Float) -> Float { (x * 100).rounded() / 100 }

    // MARK: Cache

    /// The analysis kept in `analyses`, or a new one, then kept, `limit` of
    /// them at most (0: all).
    public static func cached(_ url: URL, in analyses: DJAnalyses, limit: Int) async throws -> DJTrack {
        try await cached(url, in: analyses, limit: limit, hears: DJVocals.works, analyse: analyse)
    }

    /// The same before it plays, for a file the mixer has not checked. Of no
    /// use if it is not kept: throws `DJAnalyses.NotKept`.
    public static func prepared(_ url: URL, in analyses: DJAnalyses, limit: Int) async throws -> DJTrack {
        try DJMixer.check(url)
        return try await cached(url, in: analyses, limit: limit, mustKeep: true, hears: DJVocals.works, analyse: analyse)
    }

    /// `hears`: whether the voice detector runs right now. One analysis made
    /// while it was refused serves until it does.
    static func cached(_ url: URL, in analyses: DJAnalyses, limit: Int, mustKeep: Bool = false, hears: () -> Bool,
                       analyse: (URL) async throws -> DJTrack) async throws -> DJTrack {
        if let track = analyses.track(for: url, hears: hears) { return track }
        let track = try await analyse(url)
        // Playing, the transition only needs it now.
        do { try analyses.keep(track, for: url) } catch { if mustKeep { throw error } }
        analyses.prune(to: limit)
        return track
    }

    /// By path, size and version. The path from the home folder: iOS moves the app's own at each update.
    static func name(of url: URL) -> String {
        let path = url.standardizedFileURL.path, home = NSHomeDirectory()
        // Not the URL's resource values: it remembers the old size of a replaced file.
        let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int ?? 0
        let key = "\(path.hasPrefix(home) ? String(path.dropFirst(home.count)) : path)|\(size)|\(DJTrack.version)"
        return "track-" + SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() + ".json"
    }
}
