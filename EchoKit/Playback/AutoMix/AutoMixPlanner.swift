import Foundation

/// How AutoMix hands one track over to the next, in the spirit of Apple
/// Music's AutoMix (and of github.com/VertexSelection/automix-engine): the
/// incoming track starts on a downbeat of the outgoing one, time-stretched to
/// its tempo, the two overlap for 8 to 32 beats with a bass swap on a bar,
/// then the incoming track glides back to its own tempo. Tempos too far apart
/// get a blend instead: a few of the outgoing track's bars from one of its
/// downbeats, the incoming track entering on its own first downbeat at its
/// own tempo, bass held back then swapped on one of its bars, while the
/// outgoing one is filtered out. Tracks without a beat get the same handover
/// over a fixed time. All skip silent ends. Pure logic.
public struct AutoMixPlan: Equatable, Sendable {
    public enum Style: Equatable, Sendable {
        /// Beats lined up, bass swapped.
        case beatmatched(beats: Int)
        /// Tempos apart: a whole number of the outgoing track's bars (`beats`
        /// of its beats), bass swapped, the outgoing track filtered out.
        case blend(beats: Int)
        /// No beat to go by: the same handover between the ends of the music.
        case fade
    }

    /// Gains at one moment of the overlap.
    public struct Mix: Equatable, Sendable {
        public var outgoing: Float
        public var incoming: Float
        /// Low-shelf gains, in dB.
        public var outgoingBassDB: Float
        public var incomingBassDB: Float
        /// The outgoing track's high-pass cutoff, in Hz (0: none).
        public var outgoingHighPassHz: Float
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

    /// Gains at `progress` (0…1) of the overlap.
    public func mix(at progress: Double) -> Mix {
        let p = min(1, max(0, progress))
        let s = min(0.9, max(0.1, bassSwap))
        let cut = Self.bassCut
        switch style {
        case .beatmatched:
            // The incoming track builds up over the first half, its bass held
            // back; the basses swap on a bar; then the outgoing one fades.
            let rise = Self.smooth(p / s)
            let fall = 1 - Self.smooth((p - s) / (1 - s))
            let swap = Self.smooth((p - s) / 0.04)
            return Mix(outgoing: Float(fall), incoming: Float(rise), outgoingBassDB: Float(swap * cut),
                       incomingBassDB: Float((1 - swap) * cut), outgoingHighPassHz: 0)
        case .blend, .fade:
            // The incoming track comes up without its bass while the outgoing
            // one plays on; on the swap their basses trade places, then the
            // outgoing one is swept out from below as it fades.
            let rise = sin(.pi / 2 * Self.smooth(p / s))
            let out = Self.smooth((p - s) / (1 - s))
            let fall = cos(.pi / 2 * out)
            let swap = Self.smooth((p - s) / 0.03)
            let hz = p < s ? 0 : Self.highPassFrom * pow(Self.highPassTo / Self.highPassFrom, out)
            return Mix(outgoing: Float(fall), incoming: Float(rise), outgoingBassDB: Float(swap * cut),
                       incomingBassDB: Float((1 - swap) * cut), outgoingHighPassHz: Float(hz))
        }
    }

    /// The incoming track's rate `seconds` after it started.
    public func incomingRate(after seconds: Double) -> Double {
        guard rate != 1 else { return 1 }
        let glide = (seconds - length) / max(recovery, 0.01)
        return rate + (1 - rate) * Self.smooth(glide)
    }

    public static let bassCut: Double = -26
    /// The outgoing track's high-pass sweep in a blend, from the swap to the end.
    public static let highPassFrom: Double = 120
    public static let highPassTo: Double = 2500

    static func smooth(_ x: Double) -> Double {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }
}

public enum AutoMixPlanner {
    /// Tempos further apart than this (after octave folding) are not
    /// beatmatched. The stretch keeps the pitch, and the incoming track
    /// glides back to its own tempo after the overlap.
    public static let maxStretch = 0.08
    /// Seconds for the incoming track to reach its own tempo again (the
    /// engine's 6.48 s).
    public static let recovery: Double = 6.5
    /// A blend's longest overlap: 8 bars when they fit in it, else 4.
    public static let blendLongest: Double = 16.5
    /// The overlap when the outgoing track has no beat.
    public static let fadeLength: Double = 10
    /// Below the track's loudest moment by this much is silence.
    static let silenceDB: Float = 40
    /// How clearly a pulse must stand out to be beatmatched on.
    static let minConfidence = 0.3
    /// How far a track's two ends may differ in tempo and still count as one:
    /// a live band drifts by a few percent, a misread meter is 25 % off or more.
    static let steadyTolerance = 0.04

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
        if let blend = blend(outgoing, musicEnd: musicEnd, incoming, musicStart: musicStart) { return blend }
        let entry = firstDownbeat(incoming, musicStart: musicStart) ?? musicStart
        let length = min(fadeLength, max(1, (musicEnd - outgoing.start) / 2))
        return AutoMixPlan(style: .fade, exit: max(outgoing.start, musicEnd - length), entry: entry,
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
    /// that, the beats would clash, so the track gets a blend.
    public static func steadyTempo(_ a: AudioAnalysis, _ b: AudioAnalysis) -> Bool {
        guard let x = a.bpm, let y = b.bpm else { return false }
        return stretch(from: y, to: x, within: steadyTolerance) != nil
    }

    /// One line for the log: each side's tempo and confidence, whether it
    /// holds through the track, and the stretch between them.
    public static func explain(outgoing: AudioAnalysis, incoming: AudioAnalysis,
                               outgoingMiddle: AudioAnalysis? = nil, incomingMiddle: AudioAnalysis? = nil) -> String {
        func side(_ a: AudioAnalysis, _ middle: AudioAnalysis?) -> String {
            let bpm = a.bpm.map { String(format: "%.1f", $0) } ?? "none"
            let mid = middle.map { m in (m.bpm.map { String(format: "%.1f", $0) } ?? "none") + (steadyTempo(a, m) ? " steady" : " UNSTEADY") } ?? "-"
            return "\(bpm) bpm conf \(String(format: "%.2f", a.confidence)) (middle \(mid))"
        }
        let stretch = outgoing.bpm.flatMap { o in incoming.bpm.flatMap { stretch(from: $0, to: o, within: 1) } }
        return "out \(side(outgoing, outgoingMiddle)), in \(side(incoming, incomingMiddle)), stretch "
            + (stretch.map { String(format: "%+.1f %%", ($0 - 1) * 100) } ?? "-")
    }

    static func beatmatched(_ out: AudioAnalysis, musicEnd: Double, _ inc: AudioAnalysis, musicStart: Double) -> AutoMixPlan? {
        guard let outPeriod = out.beatPeriod, let inBPM = inc.bpm, let outBPM = out.bpm,
              out.confidence >= minConfidence, inc.confidence >= minConfidence,
              let rate = stretch(from: inBPM, to: outBPM) else { return nil }
        guard let entry = firstDownbeat(inc, musicStart: musicStart) else { return nil }
        for beats in [32, 16, 8] {
            let span = Double(beats) * outPeriod
            guard let exit = bestExit(out, span: span, musicEnd: musicEnd) else { continue }
            return AutoMixPlan(style: .beatmatched(beats: beats), exit: exit, entry: entry, length: span,
                               rate: rate, recovery: recovery, bassSwap: 0.5)
        }
        return nil
    }

    /// Tempos apart (or one not holding): no stretch. The overlap is 8 bars
    /// of the outgoing track (4 when its tempo is slow), from one of its
    /// downbeats, so it ends on a bar line; the incoming track enters on its
    /// own first downbeat, and its bass comes in on one of its own bars near
    /// the middle. Nil when the outgoing track has no beat to go by.
    static func blend(_ out: AudioAnalysis, musicEnd: Double, _ inc: AudioAnalysis, musicStart: Double) -> AutoMixPlan? {
        guard let period = out.beatPeriod, out.confidence >= minConfidence else { return nil }
        let entry = firstDownbeat(inc, musicStart: musicStart) ?? musicStart
        for bars in [8, 4] {
            let span = Double(bars * 4) * period
            guard span <= blendLongest, let exit = bestExit(out, span: span, musicEnd: musicEnd) else { continue }
            return AutoMixPlan(style: .blend(beats: bars * 4), exit: exit, entry: entry, length: span,
                               rate: 1, recovery: 0, bassSwap: swapPoint(inc, entry: entry, span: span))
        }
        return nil
    }

    /// The incoming track's first downbeat once its music starts (a quiet
    /// intro, ideally with no voice yet: the next few bars are weighed). Nil
    /// when it has no clear beat.
    static func firstDownbeat(_ inc: AudioAnalysis, musicStart: Double) -> Double? {
        guard let bpm = inc.bpm, inc.confidence >= minConfidence else { return nil }
        let entries = Array(inc.downbeats.filter { $0 >= musicStart - 0.05 }.prefix(4))
        let bars = 8 * 60 / bpm
        let voices = entries.map { inc.mean(inc.voice, from: $0, to: $0 + bars) }
        guard let quietest = voices.min(),
              let pick = voices.firstIndex(where: { $0 <= quietest + 0.1 }) else { return nil }
        return entries[pick]
    }

    /// The latest outgoing downbeat that leaves `span` seconds before the
    /// music ends, unless the voice is still going over the overlap's second
    /// half (its line would be cut): then an earlier bar where it is quieter,
    /// or a structural change.
    static func bestExit(_ out: AudioAnalysis, span: Double, musicEnd: Double) -> Double? {
        guard let period = out.beatPeriod else { return nil }
        let exits = out.downbeats.filter { $0 + span <= musicEnd + period / 2 }
        guard let latest = exits.last else { return nil }
        return exits.suffix(12).max { score(out, $0, span: span, latest: latest, period: period)
                                      < score(out, $1, span: span, latest: latest, period: period) }
    }

    /// Where (0…1) the basses swap in a blend: on the incoming track's bar
    /// nearest the middle (its kick lands on its "one"), else the middle.
    static func swapPoint(_ inc: AudioAnalysis, entry: Double, span: Double) -> Double {
        guard inc.confidence >= minConfidence else { return 0.5 }
        let bars = inc.downbeats.map { ($0 - entry) / span }.filter { $0 >= 0.3 && $0 <= 0.7 }
        return bars.min { abs($0 - 0.5) < abs($1 - 0.5) } ?? 0.5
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
