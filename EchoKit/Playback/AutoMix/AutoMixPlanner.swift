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
/// over a fixed time. All skip silent ends.
///
/// Electronic music is mixed on its energy, as a DJ does: the overlap runs
/// from the outgoing track's last peak (before its outro or breakdown) to
/// the incoming track's first drop (where its kick and bass come in in
/// full), so its build-up is heard over the outro and the drop hits once the
/// outgoing track is gone; a long intro is skipped up to its last bars, a
/// long outro left out. Pure logic.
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

    /// Constant-rate slices the glide back to rate 1 is played in. Each is
    /// a seam of the time-stretch: 16 keep every tempo step under 0.5 % at
    /// this stretch (0.75 % at the largest, `AutoMixPlanner.maxStretch`),
    /// far below what is heard, with fewer seams than finer slices.
    public static let glideSlices = 16

    /// The incoming track's tempo curve as constant-rate spans of its file,
    /// from the entry: the overlap at `rate`, then the glide in `slices`.
    /// Baked into the item (`TempoCurve`), never set on the player while it
    /// plays: each rate change drops some 170 ms of audio. Empty without a
    /// stretch.
    public func tempoSegments(slices: Int = glideSlices) -> [TempoSegment] {
        guard rate != 1, rate > 0, length > 0 else { return [] }
        var out = [TempoSegment(fileStart: entry, fileLength: length * rate, rate: rate)]
        var file = entry + length * rate
        guard recovery > 0, slices > 0 else { return out }
        for k in 0..<slices {
            let a = length + recovery * Double(k) / Double(slices)
            let b = length + recovery * Double(k + 1) / Double(slices)
            let r = incomingRate(after: (a + b) / 2)
            out.append(TempoSegment(fileStart: file, fileLength: (b - a) * r, rate: r))
            file += (b - a) * r
        }
        return out
    }

    /// The tempo curve, with its mappings between item and file time.
    public var tempoCurve: TempoCurve { TempoCurve(segments: tempoSegments()) }
    /// Empty seconds before the file, so that item time is file time after the glide.
    public var tempoLead: Double { tempoCurve.lead }
    /// How far the item runs behind its file after a slow-down's glide.
    public var tempoTail: Double { tempoCurve.tail }
    /// File time where the glide ends (the entry without a stretch).
    public var tempoEnd: Double { tempoCurve.end ?? entry }
    public func fileTime(forItem seconds: Double) -> Double { tempoCurve.fileTime(forItem: seconds) }
    public func itemTime(forFile seconds: Double) -> Double { tempoCurve.itemTime(forFile: seconds) }

    public static let bassCut: Double = -26
    /// The outgoing track's high-pass sweep in a blend, from the swap to the end.
    public static let highPassFrom: Double = 120
    public static let highPassTo: Double = 2500

    static func smooth(_ x: Double) -> Double {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }
}

/// One constant-rate span of the incoming file in AutoMix's tempo curve.
public struct TempoSegment: Equatable, Sendable {
    /// Where it starts in the file, and how many seconds of the file it holds.
    public var fileStart: Double
    public var fileLength: Double
    public var rate: Double
    /// Seconds it lasts once stretched (item time, the wall clock).
    public var itemLength: Double { fileLength / rate }

    public init(fileStart: Double, fileLength: Double, rate: Double) {
        self.fileStart = fileStart
        self.fileLength = fileLength
        self.rate = rate
    }
}

/// The incoming track's tempo curve as played from a composition: `lead`
/// empty seconds, then the file with its segments scaled. A speed-up's lead
/// is what the stretch saves, so item time is file time again after the
/// glide (and the item lasts as long as the file). A slow-down (the incoming
/// track faster) has no lead: its stretch costs `tail` seconds, which the
/// item runs behind its file after the glide, and lasts longer than it.
public struct TempoCurve: Equatable, Sendable {
    public var segments: [TempoSegment]
    public var lead: Double
    public var tail: Double

    public init(segments: [TempoSegment]) {
        self.segments = segments
        let saved = segments.reduce(0) { $0 + $1.fileLength - $1.itemLength }
        lead = max(0, saved)
        tail = max(0, -saved)
    }

    /// File time where the glide ends; nil without segments.
    public var end: Double? { segments.last.map { $0.fileStart + $0.fileLength } }

    /// The file's time at `seconds` of the item.
    public func fileTime(forItem seconds: Double) -> Double {
        guard let first = segments.first else { return seconds }
        var position = lead + first.fileStart
        // Before the entry: the file shifted by the lead.
        if seconds < position { return seconds - lead }
        for s in segments {
            if seconds < position + s.itemLength { return s.fileStart + (seconds - position) * s.rate }
            position += s.itemLength
        }
        return seconds - tail
    }

    /// The item's time at `seconds` of the file.
    public func itemTime(forFile seconds: Double) -> Double {
        guard let first = segments.first else { return seconds }
        if seconds < first.fileStart { return seconds + lead }
        var position = lead + first.fileStart
        for s in segments {
            if seconds < s.fileStart + s.fileLength { return position + (seconds - s.fileStart) / s.rate }
            position += s.itemLength
        }
        return seconds + tail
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
    /// A pulse clear enough to stand without the track's middle, or to plan
    /// on its energy (skip an intro, leave an outro out).
    static let clearConfidence = 0.4
    /// How far a track's two ends may differ in tempo and still count as one:
    /// a live band drifts by a few percent, a misread meter is 25 % off or more.
    static let steadyTolerance = 0.04

    /// `outgoing`: the end of the playing track (`outgoingDuration` long);
    /// `incoming`: the start of the next one. `outgoingMiddle` and
    /// `incomingMiddle`, some of each track's middle, check that its tempo
    /// holds (an outro or an intro may have none).
    /// `earliestExit`: no exit before this outgoing time (the plan must be
    /// ready before its exit comes).
    public static func plan(outgoing: AudioAnalysis, outgoingDuration: Double, incoming: AudioAnalysis,
                            outgoingMiddle: AudioAnalysis? = nil, incomingMiddle: AudioAnalysis? = nil,
                            earliestExit: Double = 0) -> AutoMixPlan {
        let (outgoing, outSteady) = resolved(outgoing, middle: outgoingMiddle)
        let (incoming, incSteady) = resolved(incoming, middle: incomingMiddle)
        let ends = Ends(out: outgoing, outMiddle: outgoingMiddle,
                        musicEnd: min(outgoingDuration, lastSound(outgoing) ?? outgoingDuration),
                        inc: incoming, incMiddle: incomingMiddle,
                        musicStart: firstSound(incoming) ?? incoming.start, earliestExit: earliestExit)
        if outSteady, incSteady, let matched = beatmatched(ends) { return matched }
        if let blend = blend(ends) { return blend }
        let entry = firstDownbeat(incoming, musicStart: ends.musicStart) ?? ends.musicStart
        let length = min(fadeLength, max(1, (ends.musicEnd - outgoing.start) / 2))
        var exit = max(outgoing.start, ends.musicEnd - length)
        if earliestExit > exit, earliestExit < ends.musicEnd - 1 {
            exit = earliestExit
        }
        return AutoMixPlan(style: .fade, exit: exit, entry: entry,
                           length: min(length, max(1, ends.musicEnd - exit)), rate: 1, recovery: 0, bassSwap: 0.5)
    }

    /// Both ends of a transition.
    struct Ends {
        var out: AudioAnalysis
        var outMiddle: AudioAnalysis?
        /// Where the outgoing track's music ends (its silence left out).
        var musicEnd: Double
        var inc: AudioAnalysis
        var incMiddle: AudioAnalysis?
        /// Where the incoming track's music starts.
        var musicStart: Double
        var earliestExit: Double
    }

    /// The end to plan on, and whether its tempo holds through the track.
    /// When the two disagree, the clearer pulse is the authority: an end
    /// read at another tempo than a clearer middle (a kick-less intro at
    /// 2/3, a breakdown at 3/4) is laid on a grid near the middle's tempo;
    /// a middle read at another tempo than a clearer end is checked again
    /// near the end's. A middle without a pulse (a breakdown) does not hold
    /// back an end that has a clear one.
    static func resolved(_ end: AudioAnalysis, middle: AudioAnalysis?) -> (analysis: AudioAnalysis, steady: Bool) {
        guard let middle else { return (end, true) }
        if steadyTempo(end, middle) { return (end, true) }
        guard let m = middle.bpm, middle.confidence >= minConfidence else {
            return (end, end.confidence >= clearConfidence)
        }
        if middle.confidence > end.confidence {
            let again = AudioAnalyzer.regrid(end, near: m)
            if again.confidence >= minConfidence, steadyTempo(again, middle) { return (again, true) }
        } else if let e = end.bpm {
            let again = AudioAnalyzer.regrid(middle, near: e)
            if again.confidence >= minConfidence, steadyTempo(end, again) { return (end, true) }
        }
        return (end, false)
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
            let mid = middle.map { m in
                (m.bpm.map { String(format: "%.1f", $0) } ?? "none") + " conf \(String(format: "%.2f", m.confidence))"
                    + (steadyTempo(a, m) ? " steady" : " UNSTEADY")
            } ?? "-"
            var line = "\(bpm) bpm conf \(String(format: "%.2f", a.confidence)) (middle \(mid))"
            let (r, steady) = resolved(a, middle: middle)
            if r.bpm != a.bpm {
                line += " regridded \(r.bpm.map { String(format: "%.1f", $0) } ?? "none") conf \(String(format: "%.2f", r.confidence))"
                    + (steady ? "" : " (kept apart)")
            }
            return line
        }
        let stretch = outgoing.bpm.flatMap { o in incoming.bpm.flatMap { stretch(from: $0, to: o, within: 1) } }
        return "out \(side(outgoing, outgoingMiddle)), in \(side(incoming, incomingMiddle)), stretch "
            + (stretch.map { String(format: "%+.1f %%", ($0 - 1) * 100) } ?? "-")
    }

    static func beatmatched(_ e: Ends) -> AutoMixPlan? {
        let out = e.out, inc = e.inc
        guard let outPeriod = out.beatPeriod, let inBPM = inc.bpm, let outBPM = out.bpm,
              out.confidence >= minConfidence, inc.confidence >= minConfidence,
              let rate = stretch(from: inBPM, to: outBPM) else { return nil }
        // On the energy: the incoming advances `outPeriod × rate` per outgoing beat.
        let longest = 32 * outPeriod <= matchedLongest ? 32 : 16
        if let a = anchored(e, beats: longest, incomingSecondsPerBeat: outPeriod * rate, beatmatched: true) {
            return AutoMixPlan(style: .beatmatched(beats: longest), exit: a.exit, entry: a.entry, length: Double(longest) * outPeriod,
                               rate: rate, recovery: recovery, bassSwap: a.swap)
        }
        guard let entry = firstDownbeat(inc, musicStart: e.musicStart) else { return nil }
        for beats in [32, 16, 8] where beats <= longest {
            let span = Double(beats) * outPeriod
            guard let exit = bestExit(out, span: span, musicEnd: e.musicEnd, earliestExit: e.earliestExit) else { continue }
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
    static func blend(_ e: Ends) -> AutoMixPlan? {
        let out = e.out, inc = e.inc
        guard let period = out.beatPeriod, out.confidence >= minConfidence else { return nil }
        let entry = firstDownbeat(inc, musicStart: e.musicStart) ?? e.musicStart
        for bars in [8, 4] {
            let span = Double(bars * 4) * period
            guard span <= blendLongest else { continue }
            // On the energy: at rate 1, the incoming advances in its own time.
            if let a = anchored(e, beats: bars * 4, incomingSecondsPerBeat: period, beatmatched: false) {
                return AutoMixPlan(style: .blend(beats: bars * 4), exit: a.exit, entry: a.entry, length: span,
                                   rate: 1, recovery: 0, bassSwap: a.swap)
            }
            guard let exit = bestExit(out, span: span, musicEnd: e.musicEnd, earliestExit: e.earliestExit) else { continue }
            return AutoMixPlan(style: .blend(beats: bars * 4), exit: exit, entry: entry, length: span,
                               rate: 1, recovery: 0, bassSwap: swapPoint(inc, entry: entry, span: span))
        }
        return nil
    }

    // MARK: Energy

    /// A beat at full energy: loudness within this of the track's full level…
    static let fullLoudnessDB: Float = 3
    /// …and bass within this.
    static let fullBassDB: Float = 6
    /// A section: 4 bars…
    static let sectionBeats = 16
    /// …of which at most this many beats dip (a fill).
    static let sectionDips = 2
    /// The longest intro skipped, in incoming beats (64 bars).
    static let longestSkip = 256
    /// An intro worth skipping is this much below full, in loudness or in
    /// bass: one nearly as loud as the drop plays as it is.
    static let weakIntroDB: Float = 4
    static let weakIntroBassDB: Float = 10
    /// A skipped intro holds no more voice-band tone than this, or is quiet
    /// or bass-less by this much (a DJ intro): a song's verse, sung over its
    /// bassline, is never skipped.
    static let skippableVoice: Float = 0.25
    static let skippableDB: Float = 6
    static let skippableBassDB: Float = 10
    /// The longest beatmatched overlap (32 beats of a tempo read at half
    /// time would last 25 s).
    static let matchedLongest: Double = 16.5

    struct Level: Equatable {
        var loud: Float
        var bass: Float
    }

    /// Per beat (to the next): power-mean loudness and bass, dB. A beat cut
    /// by the window's end is left out.
    static func beatLevels(_ a: AudioAnalysis) -> [Level] {
        guard let period = a.beatPeriod else { return [] }
        var levels: [Level] = []
        for i in a.beats.indices {
            let from = a.beats[i], to = i + 1 < a.beats.count ? a.beats[i + 1] : from + period
            guard to <= a.end else { break }
            levels.append(Level(loud: a.powerMean(a.loudness, from: from, to: to),
                                bass: a.bass.isEmpty ? 0 : a.powerMean(a.bass, from: from, to: to)))
        }
        return levels
    }

    /// The track's full level: the 90th percentile of its beats' (this end
    /// and its middle: an intro alone never reaches it).
    static func fullLevel(_ levels: [Level]) -> Level? {
        guard levels.count >= sectionBeats else { return nil }
        func p90(_ v: [Float]) -> Float {
            let s = v.sorted()
            return s[(s.count - 1) * 9 / 10]
        }
        return Level(loud: p90(levels.map(\.loud)), bass: p90(levels.map(\.bass)))
    }

    /// Which of `a`'s beats are at full energy, nil when it is too short to say.
    static func fullBeats(_ a: AudioAnalysis, middle: AudioAnalysis?) -> [Bool]? {
        let levels = beatLevels(a)
        guard let full = fullLevel(levels + (middle.map(beatLevels) ?? [])) else { return nil }
        return fullBeats(levels, full: full)
    }

    static func fullBeats(_ levels: [Level], full: Level) -> [Bool] {
        levels.map { $0.loud >= full.loud - fullLoudnessDB && $0.bass >= full.bass - fullBassDB }
    }

    static func isSection(_ full: [Bool], _ r: Range<Int>) -> Bool {
        r.lowerBound >= 0 && r.upperBound <= full.count && full[r].filter { !$0 }.count <= sectionDips
    }

    /// The incoming track's first drop: the first beat from `first` that
    /// starts a full section after quieter ones.
    static func firstDrop(_ full: [Bool], from first: Int) -> Int? {
        guard first >= 0, full.count - sectionBeats >= first else { return nil }
        return (first...(full.count - sectionBeats)).first { i in
            full[i] && (i == first || !full[i - 1]) && isSection(full, i..<(i + sectionBeats))
        }
    }

    /// The outgoing track's last peak end: the beat after its last full
    /// section where its outro or a breakdown starts (half of the next 8
    /// beats or more below full). Nil when it stays full to `last`.
    static func lastPeakEnd(_ full: [Bool], before last: Int) -> Int? {
        let end = min(last, full.count)
        guard end > sectionBeats else { return nil }
        return stride(from: end - 1, through: sectionBeats, by: -1).first { i in
            let next = full[i..<min(end, i + 8)]
            return !full[i] && full[i - 1] && isSection(full, (i - sectionBeats)..<i)
                && next.filter { !$0 }.count * 2 >= next.count
        }
    }

    /// Exit, entry and swap for an overlap of `beats` outgoing beats that
    /// starts at the outgoing track's last peak end and ends on the incoming
    /// track's first drop (with a short intro: the drop, and the peak end,
    /// on the bass swap). The incoming track advances
    /// `incomingSecondsPerBeat` per outgoing beat; not `beatmatched` (a
    /// blend), it enters on one of its own bars. Nil for music without a clear pulse, an intro with a voice, or a
    /// track at full energy from its first bar (today's plan then).
    /// The bar line nearest beat `i` (a beat `phase` apart from one by
    /// whole bars); a tie goes `later` or earlier. Within `0..<count`.
    static func onBar(_ i: Int, phase: Int, count: Int, later: Bool) -> Int? {
        let offset = ((i - phase) % 4 + 4) % 4
        let down = i - offset, up = down + 4
        let pick = offset < 2 || (offset == 2 && !later) ? down : up
        for j in [pick, pick == down ? up : down] where j >= 0 && j < count { return j }
        return nil
    }

    static func anchored(_ e: Ends, beats: Int, incomingSecondsPerBeat step: Double,
                         beatmatched: Bool) -> (exit: Double, entry: Double, swap: Double)? {
        let out = e.out, inc = e.inc
        let incLevels = beatLevels(inc)
        guard let period = out.beatPeriod, out.confidence >= clearConfidence, inc.confidence >= clearConfidence,
              let incFullLevel = fullLevel(incLevels + (e.incMiddle.map(beatLevels) ?? [])) else { return nil }
        let incFull = fullBeats(incLevels, full: incFullLevel)
        let firstBeat = inc.beats.firstIndex { $0 >= e.musicStart - 0.05 } ?? 0
        // On its bar: a crash or a pickup just before the drop counts as full.
        guard let found = firstDrop(incFull, from: firstBeat),
              let drop = onBar(found, phase: inc.downbeatPhase, count: inc.beats.count, later: true),
              drop - firstBeat >= 4, drop - firstBeat <= longestSkip else { return nil }
        let dropTime = inc.beats[drop]
        // Only an intro clearly below the drop is worth landing on it.
        let before = (from: inc.beats[firstBeat], to: dropTime)
        guard inc.powerMean(inc.loudness, from: before.from, to: before.to) <= incFullLevel.loud - weakIntroDB
                || (!inc.bass.isEmpty && inc.powerMean(inc.bass, from: before.from, to: before.to) <= incFullLevel.bass - weakIntroBassDB)
        else { return nil }
        // Outgoing beats of the overlap before the drop: all of it, so the
        // drop comes once the outgoing track is gone and its build-up is
        // heard over the outgoing outro; fewer (whole bars) when the drop
        // comes soon after the music starts.
        var lead = beats
        while lead > 4, dropTime - Double(lead) * step < e.musicStart - 0.05 { lead -= 4 }
        var entry = dropTime - Double(lead) * step
        guard entry >= e.musicStart - 0.05 else { return nil }
        // The drop after the overlap: the basses swap halfway. Within it:
        // on the drop.
        var dropAfter = lead >= beats
        var swap = dropAfter ? 0.5 : Double(lead) / Double(beats)
        if beatmatched {
            // On the incoming track's nearest beat (its grid and the outgoing one's agree).
            let entryTime = entry
            entry = inc.beats.min { abs($0 - entryTime) < abs($1 - entryTime) } ?? entryTime
            guard abs(entry - entryTime) < 0.03 else { return nil }
        } else {
            // Its own bar at or before that time; the swap on its drop, or on
            // its bar nearest the middle when the drop comes after the overlap.
            guard let bar = stride(from: drop, through: firstBeat, by: -4).first(where: { inc.beats[$0] <= entry + 0.03 })
            else { return nil }
            entry = inc.beats[bar]
            let dropAt = (dropTime - entry) / (Double(beats) * period)
            dropAfter = dropAt >= 0.95
            if dropAfter {
                swap = swapPoint(inc, entry: entry, span: Double(beats) * period)
            } else {
                swap = dropAt
                guard swap > 0.05 else { return nil }
                lead = Int((swap * Double(beats) / 4).rounded()) * 4
            }
        }
        // A sung intro over its bassline is the song's, not to be skipped.
        if entry - e.musicStart > 4 * period, inc.mean(inc.voice, from: e.musicStart, to: entry) > skippableVoice,
           inc.powerMean(inc.loudness, from: e.musicStart, to: entry) > incFullLevel.loud - skippableDB,
           inc.bass.isEmpty || inc.powerMean(inc.bass, from: e.musicStart, to: entry) > incFullLevel.bass - skippableBassDB {
            return nil
        }
        let span = Double(beats) * period
        let fits: (Int) -> Bool = { j in
            // On an outgoing bar, as `bestExit`'s, so the bars of both tracks line up.
            j >= 0 && j < out.beats.count && ((j - out.downbeatPhase) % 4 + 4) % 4 == 0
                && out.beats[j] >= e.earliestExit && out.beats[j] + span <= e.musicEnd + period / 2
        }
        let lastBeat = out.beats.lastIndex { $0 < e.musicEnd }.map { $0 + 1 } ?? 0
        // The drop after the overlap: the overlap starts at the peak end (the
        // outro under the build-up), up to half of it before with a short
        // outro. The drop within it: the peak end on the swap, with a short
        // outro whole bars later in the overlap.
        let anchoredExit = fullBeats(out, middle: e.outMiddle).flatMap { lastPeakEnd($0, before: lastBeat) }
            .flatMap { onBar($0, phase: out.downbeatPhase, count: out.beats.count, later: false) }
            .flatMap { end in
                (dropAfter ? stride(from: end, through: end - beats / 2, by: -4)
                           : stride(from: end - lead, through: end - beats, by: -4)).first(where: fits)
            }
            .map { out.beats[$0] }
        guard let exit = anchoredExit ?? bestExit(out, span: span, musicEnd: e.musicEnd, earliestExit: e.earliestExit)
        else { return nil }
        return (exit, entry, swap)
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
    static func bestExit(_ out: AudioAnalysis, span: Double, musicEnd: Double, earliestExit: Double = 0) -> Double? {
        guard let period = out.beatPeriod else { return nil }
        let exits = out.downbeats.filter { $0 + span <= musicEnd + period / 2 && $0 >= earliestExit }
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
