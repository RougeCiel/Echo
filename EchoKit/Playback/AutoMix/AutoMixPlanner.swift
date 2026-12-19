import Foundation

/// How AutoMix hands one track over to the next, in the spirit of Apple
/// Music's AutoMix (and of github.com/VertexSelection/automix-engine): the
/// incoming track starts on a downbeat of the outgoing one, time-stretched to
/// its tempo, the two overlap for 8 to 32 beats with a bass swap on a bar,
/// then the incoming track glides back to its own tempo. Tracks without a
/// steady beat, or too far apart in tempo, get a fade that skips their silent
/// ends instead. Pure logic.
public struct AutoMixPlan: Equatable, Sendable {
    public enum Style: Equatable, Sendable {
        /// Beats lined up, bass swapped.
        case beatmatched(beats: Int)
        /// An equal-power fade between the ends of the music.
        case fade
    }

    public var style: Style
    /// Outgoing track time where the incoming one starts.
    public var exit: Double
    /// Incoming track time it starts from.
    public var entry: Double
    /// Seconds of overlap (wall clock).
    public var length: Double
    /// The incoming track's playback rate at first (its tempo matched to the outgoing one's).
    public var rate: Double
    /// Seconds, after the overlap, for the incoming track to glide back to rate 1.
    public var recovery: Double
    /// Progress (0…1) where the basses swap.
    public var bassSwap: Double

    /// Gains at `progress` (0…1) of the overlap: volumes, and low-shelf gains in dB.
    public func mix(at progress: Double) -> (outgoing: Float, incoming: Float, outgoingBassDB: Float, incomingBassDB: Float) {
        let p = min(1, max(0, progress))
        switch style {
        case .fade:
            return (Float(cos(p * .pi / 2)), Float(sin(p * .pi / 2)), 0, 0)
        case .beatmatched:
            // The incoming track builds up over the first half, its bass held
            // back; the basses swap on a bar; then the outgoing one fades.
            let rise = Self.smooth(p / max(bassSwap, 0.01))
            let fall = 1 - Self.smooth((p - bassSwap) / max(1 - bassSwap, 0.01))
            let swap = Self.smooth((p - bassSwap) / 0.04)
            let cut = Self.bassCut
            return (Float(fall), Float(rise), Float(swap * cut), Float((1 - swap) * cut))
        }
    }

    /// The incoming track's rate `seconds` after it started.
    public func incomingRate(after seconds: Double) -> Double {
        guard rate != 1 else { return 1 }
        let glide = (seconds - length) / max(recovery, 0.01)
        return rate + (1 - rate) * Self.smooth(glide)
    }

    public static let bassCut: Double = -26

    static func smooth(_ x: Double) -> Double {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }
}

public enum AutoMixPlanner {
    /// Tempos further apart than this (after octave folding) are not beatmatched.
    public static let maxStretch = 0.06
    /// Seconds for the incoming track to reach its own tempo again (the
    /// engine's 6.48 s).
    public static let recovery: Double = 6.5
    public static let fadeLength: Double = 6
    /// Below the track's loudest moment by this much is silence.
    static let silenceDB: Float = 40
    /// How clearly a pulse must stand out to be beatmatched on.
    static let minConfidence = 0.3
    /// How far a track's two ends may differ in tempo and still count as one.
    static let steadyTolerance = 0.02

    /// `outgoing`: the end of the playing track (`outgoingDuration` long);
    /// `incoming`: the start of the next one. `outgoingMiddle` and
    /// `incomingMiddle`, some of each track's middle, check that its tempo
    /// holds (an outro or an intro may have none).
    public static func plan(outgoing: AudioAnalysis, outgoingDuration: Double, incoming: AudioAnalysis,
                            outgoingMiddle: AudioAnalysis? = nil, incomingMiddle: AudioAnalysis? = nil) -> AutoMixPlan {
        let musicEnd = min(outgoingDuration, lastSound(outgoing) ?? outgoingDuration)
        let musicStart = firstSound(incoming) ?? incoming.start
        let steady = (outgoingMiddle.map { steadyTempo(outgoing, $0) } ?? true)
            && (incomingMiddle.map { steadyTempo(incoming, $0) } ?? true)
        if steady, let matched = beatmatched(outgoing, musicEnd: musicEnd, incoming, musicStart: musicStart) { return matched }
        let length = min(fadeLength, max(1, (musicEnd - outgoing.start) / 2))
        return AutoMixPlan(style: .fade, exit: max(outgoing.start, musicEnd - length), entry: musicStart,
                           length: length, rate: 1, recovery: 0, bassSwap: 0.5)
    }

    /// The rate that brings `incoming` to `outgoing`'s tempo, folding
    /// double/half time; nil beyond `maxStretch`.
    public static func stretch(from incoming: Double, to outgoing: Double, within limit: Double = maxStretch) -> Double? {
        let candidates = [outgoing / incoming, outgoing / (incoming * 2), (outgoing * 2) / incoming]
        guard let best = candidates.min(by: { abs($0 - 1) < abs($1 - 1) }), abs(best - 1) <= limit else { return nil }
        return best
    }

    /// Whether the tempo heard at one end of a track is heard in its middle
    /// too (folding double/half time). In a song without a strong beat, a
    /// part often comes out at 2/3 or 4/3 of the real tempo: matched on
    /// that, the beats would clash, so the track gets the fade.
    public static func steadyTempo(_ a: AudioAnalysis, _ b: AudioAnalysis) -> Bool {
        guard let x = a.bpm, let y = b.bpm else { return false }
        return stretch(from: y, to: x, within: steadyTolerance) != nil
    }

    static func beatmatched(_ out: AudioAnalysis, musicEnd: Double, _ inc: AudioAnalysis, musicStart: Double) -> AutoMixPlan? {
        guard let outPeriod = out.beatPeriod, let inBPM = inc.bpm, let outBPM = out.bpm,
              out.confidence >= minConfidence, inc.confidence >= minConfidence,
              let rate = stretch(from: inBPM, to: outBPM) else { return nil }
        // The incoming track's first downbeat once its music starts (a quiet
        // intro, ideally with no voice yet: the next few bars are weighed).
        let entries = Array(inc.downbeats.filter { $0 >= musicStart - 0.05 }.prefix(4))
        let bars = 8 * 60 / inBPM
        let voices = entries.map { inc.mean(inc.voice, from: $0, to: $0 + bars) }
        guard let quietest = voices.min(),
              let pick = voices.firstIndex(where: { $0 <= quietest + 0.1 }) else { return nil }
        let entry = entries[pick]
        for beats in [32, 16, 8] {
            let span = Double(beats) * outPeriod
            let exits = out.downbeats.filter { $0 + span <= musicEnd + outPeriod / 2 }
            guard !exits.isEmpty else { continue }
            let latest = exits.last!
            // The latest bar that leaves the overlap room, unless the voice is
            // still going over its second half (its line would be cut): then
            // an earlier bar where it is quieter, or a structural change.
            let best = exits.suffix(12).max { score(out, $0, span: span, latest: latest, period: outPeriod)
                                              < score(out, $1, span: span, latest: latest, period: outPeriod) }!
            return AutoMixPlan(style: .beatmatched(beats: beats), exit: best, entry: entry, length: span,
                               rate: rate, recovery: recovery, bassSwap: 0.5)
        }
        return nil
    }

    static func score(_ a: AudioAnalysis, _ exit: Double, span: Double, latest: Double, period: Double) -> Double {
        let voiceLate = Double(a.mean(a.voice, from: exit + span / 2, to: exit + span))
        let before = Double(a.mean(a.loudness, from: exit - 8 * period, to: exit))
        let after = Double(a.mean(a.loudness, from: exit, to: exit + 8 * period))
        let change = min(6, abs(after - before)) / 6
        let early = (latest - exit) / period / 32
        return change * 0.6 - voiceLate * 3 - early
    }

    static func threshold(_ a: AudioAnalysis) -> Float? {
        guard let peak = a.loudness.max(), peak > -80 else { return nil }
        return peak - silenceDB
    }

    static func lastSound(_ a: AudioAnalysis) -> Double? {
        guard let t = threshold(a), let i = a.loudness.lastIndex(where: { $0 > t }) else { return nil }
        return a.start + Double(i + 1) * a.hop
    }

    static func firstSound(_ a: AudioAnalysis) -> Double? {
        guard let t = threshold(a), let i = a.loudness.firstIndex(where: { $0 > t }) else { return nil }
        return a.start + Double(i) * a.hop
    }
}
