import Accelerate
import AVFoundation

/// A file whose audio stops before its end.
struct DJUnreadable: Error, CustomStringConvertible {
    var description: String
}

/// Decodes any part of a file at a chosen sample rate, sample 0 at 0 s.
final class DJReader {
    private let file: AVAudioFile
    let rate: Double
    /// In samples, as announced.
    var length: Int { Int(file.length) }
    var duration: Double { Double(file.length) / rate }
    /// How much sooner than announced a sound file may end, in seconds.
    static let slack = 0.1

    init(_ url: URL) throws {
        file = try AVAudioFile(forReading: url)
        rate = file.processingFormat.sampleRate
        guard file.length > 0, rate > 0 else { throw DJRefusal("unreadable file") }
    }

    /// Two channels, silent before the start and after the end.
    func read(_ start: Int, _ count: Int) throws -> DJWindow {
        var out = (0..<2).map { _ in DJSamples(zeros: count) }
        try stream(from: max(0, start), to: start + count) { buffer, at, frames in
            let mono = Int(buffer.format.channelCount) == 1
            for c in 0..<2 {
                out[c].withUnsafeMutableBufferPointer { $0.baseAddress!.advanced(by: at - start).update(from: buffer.floatChannelData![mono ? 0 : c], count: frames) }
            }
        }
        return DJWindow(start: start, channels: out)
    }

    /// The same at another sample rate, `start` and `count` counted in it.
    func read(_ start: Int, _ count: Int, at wanted: Double) throws -> DJWindow {
        guard wanted != rate else { return try read(start, count) }
        let ratio = rate / wanted, from = Int(Double(start) * ratio) - 32
        let source = try read(from, Int(Double(count) * ratio) + 96)
        let channels = DJStretch.varispeed(source.channels, count: count, cutoff: min(1, 0.95 / ratio)) { (Double(start) + $0) * ratio - Double(from) }
        return DJWindow(start: start, channels: channels)
    }

    /// Whole chunks, never asked past the end (the last one would be lost).
    func stream(from: Int, to: Int = .max, _ body: (AVAudioPCMBuffer, _ at: Int, _ frames: Int) throws -> Void) throws {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1 << 16) else { throw DJRefusal("no memory") }
        // An MP3's first samples after a seek are wrong: read, then thrown away.
        file.framePosition = AVAudioFramePosition(max(0, min(from - 4608, Int(file.length))))
        while file.framePosition < file.length, file.framePosition < to {
            try DJStop.check()
            let at = Int(file.framePosition)
            // The announced length may be a little too long: the real end shows as an error or nothing. A damaged spot too, but sooner.
            guard (try? file.read(into: buffer, frameCount: AVAudioFrameCount(min(1 << 16, Int(file.length) - at)))) != nil, buffer.frameLength > 0 else {
                guard length - at <= Int(Self.slack * rate) else { throw DJUnreadable(description: String(format: "unreadable at %.1f s", Double(at) / rate)) }
                return
            }
            let skipped = max(0, from - at), frames = min(Int(buffer.frameLength), to - at) - skipped
            guard frames > 0 else { continue }
            if skipped > 0 {
                for c in 0..<Int(buffer.format.channelCount) {
                    let p = buffer.floatChannelData![c]
                    memmove(p, p + skipped, frames * MemoryLayout<Float>.size)
                }
            }
            try body(buffer, at + skipped, frames)
        }
    }
}

/// A transition as rendered, before it is written: what the checks look at.
struct DJTake {
    var plan: DJPlan
    var clock: DJClock
    /// Sample of the drop, from the bridge's start.
    var drop: Int
    /// Its end, where the untouched incoming file goes on.
    var seam: Int
    /// The incoming file's sample of its drop.
    var source: Int
    var mix: [DJSamples]
    /// Each side alone, one channel, before the limiter; `effects` has the echoes, `voice` the announced phrase, both empty without any.
    var outgoing: DJSamples
    var incoming: DJSamples
    var voice: DJSamples
    var effects: DJSamples
    /// The limiter's gain, every `DJCurve.step` samples.
    var limiter: [Float]
    /// Gains of each side (linear), and the outgoing's once at the incoming's level.
    var outgoingGain: Float
    var incomingGain: Float
    var ride: Double
    /// Loudness of the outgoing's beat once there: what the drop must match.
    var groove: Double
    /// That of its beat as it was heard all along.
    var usual: Double
    /// Samples of outgoing left untouched at the start.
    var untouched: Int
    /// The beats two pieces of a deck are joined on, in samples.
    var edits: [Int] = []
    /// Beats where the outgoing's kick comes from elsewhere in it: a loop, a held ending.
    var looped: [Double] = []
    /// Beats where a cue of the incoming plays over the outgoing's kick, for `hotCueTrade`.
    var answers: [Double] = []
    /// Those of a kick laid alone under its break.
    var knocks: [Double] = []
    /// Where each kick heard while a wide gap is closed must strike, in samples.
    var slid: [Double] = []
}

/// Makes a plan heard: the lanes of `DJScore`, mixed in one file.
enum DJRenderer {
    static func render(_ plan: DJPlan, request: DJRequest, into directory: URL, inspect: ((DJTake) -> Void)? = nil) throws -> DJBridge {
        try made(plan, request: request, inspect: inspect).written(into: directory)
    }

    /// A transition let through, not on disk yet: its file holds the whole
    /// incoming track, written only for the one that plays.
    struct Made {
        fileprivate let take: DJTake
        fileprivate let incoming: DJReader
        var bridge: DJBridge

        func written(into directory: URL) throws -> DJBridge {
            var bridge = bridge
            bridge.file = directory.appendingPathComponent("dj-\(UUID().uuidString.lowercased()).caf")
            try write(take, incoming: incoming, to: bridge.file)
            return bridge
        }
    }

    static func made(_ plan: DJPlan, request: DJRequest, inspect: ((DJTake) -> Void)? = nil) throws -> Made {
        let incoming = try DJReader(request.incoming), outgoing = try DJReader(request.outgoing)
        var (take, bridge) = try mix(plan, request: request, outgoing: outgoing, incoming: incoming)
        inspect?(take)
        let faults = DJCheck.faults(take)
        guard faults.isEmpty else { throw DJRefusal("\(plan.recipe.rawValue): " + faults.joined(separator: ", ")) }
        take.outgoing = []
        take.incoming = []
        take.voice = []
        take.effects = []
        return Made(take: take, incoming: incoming, bridge: bridge)
    }

    static func mix(_ plan: DJPlan, request: DJRequest, outgoing: DJReader, incoming: DJReader) throws -> (DJTake, DJBridge) {
        let rate = incoming.rate, plan = try steady(plan), tempo = DJTempo(from: plan.outgoing, to: plan.incoming)
        guard tempo.rate != nil else { throw DJRefusal("tempos too far apart") }
        var clock = DJClock(rate: rate, beat: plan.incoming.beat * rate)
        if plan.match != nil { clock.slide = DJClock.Slide(end: -Double(plan.beats), beats: Double(plan.rampBeats), from: tempo.beat * rate) }
        let tail = Double(plan.tail)
        // Half a beat later: between two kicks.
        let seam = Int(clock.sample(tail + 0.5)), source = Int((plan.drop * rate).rounded())

        // Levels, in the file's own: the player's tap applies the incoming's gain to all of it.
        let base = request.outgoingGain / max(1e-4, request.incomingGain) * DJEffects.gain(Double(request.outgoingTrimDB))
        guard plan.outgoing.peak * base < 1.99 else { throw DJRefusal("outgoing too loud beside the incoming") }

        // The incoming around its drop.
        let ahead = plan.match.map { Int(Double($0.loop == nil ? $0.entry : 16) * clock.beat) + 4096 } ?? Int(-clock.sample(-Double(max(16, plan.beats)))) + 4096
        let inWindow = try incoming.read(source - ahead, ahead + max(seam, Int(33 * clock.beat)) + 4096)

        // Its beat as loud as the outgoing's or a hair over: the outgoing is ridden to it, then what is too much is taken off the incoming.
        let ourLevel = try groove(plan.outgoing, outgoing, rate: rate) + DJEffects.dB(base * base)
        let theirLevel = loudness(inWindow, zero: source, step: clock.beat, beats: (0..<16).map(Double.init), rate: rate)
        // Where they meet, the two together make the level: the outgoing comes down to what the incoming is once alone, not to a softer phrase it comes in on.
        let lift = plan.lift
        // Where it opens up as the outgoing leaves, what comes in is less than its beat: hardly lower than the outgoing, for the rest to stand over it.
        let trimDB = trim(ours: ourLevel, theirs: theirLevel, under: plan.pays ? 0.5 : 1, from: plan.outgoing, to: plan.incoming, request: request)
        let trim = DJEffects.gain(trimDB), ride = min(highestRide, max(-5, theirLevel + lift + trimDB - ourLevel - 0.5))
        // Not before a meeting: the two together play at the outgoing's own level, and a beat that sinks on the way there gives it away.
        let settled = abs(ride) < 0.1 || plan.match != nil && ride < 0 ? 0 : ride
        guard ride >= DJPlanner.deepestRide - 0.05 else { throw DJRefusal(String(format: "drop too quiet, %.1f dB to come down", ride)) }

        // The outgoing up to its last beat heard.
        var warp = Warp(plan: plan, tempo: tempo, clock: clock)
        let open = Int(warp.source(warp.rampStart) - (DJPlanner.lead - 0.2) * tempo.beat * rate)
        // `dropSwap` is laid on the kicks of the drop it takes the place of.
        let last = max(plan.recipe == .doubleDrop ? 30.0 : plan.recipe == .dropSwap ? 17 : Double(plan.match?.ride ?? 0) + 0.5, plan.cover > 0 ? Double(plan.cover) + 2 : 0)
        var raw = try outgoing.read(open - 1024, Int(warp.source(clock.sample(last))) - open + 4096, at: rate)

        // Both files' kicks, by the same measure: a beat may sit some milliseconds before its kick, on either side.
        let heard = DJAttacks(raw.mono, rate: rate), coming = DJAttacks(inWindow.mono, rate: rate)
        let reach = 0.02 * rate
        let entering = { (beats: Int) in (0..<beats).map { Double($0) * clock.beat - Double(inWindow.start - source) } }
        var click = false
        // A crash over the first bars: more of them.
        var theirs = coming.offset(entering(16), within: reach) ?? coming.offset(entering(32), within: reach)
        // Where they will be heard with the incoming's: before the drop, or after a double one.
        let listened = plan.recipe == .doubleDrop ? 0..<28 : plan.recipe == .dropSwap ? 0..<16 : -max(28, plan.beats)..<(-4)
        let leaving = plan.kicks(in: listened).map { warp.source(clock.sample(plan.source($0))) - Double(raw.start) }.filter { $0 > 0 }
        var ours = heard.offset(leaving, within: reach)
        if ours == nil || theirs == nil {
            // A thump blurred by its bass: the click alone, on both sides.
            click = true
            let coming = DJAttacks(inWindow.mono, rate: rate, click: true)
            theirs = coming.offset(entering(16), within: reach) ?? coming.offset(entering(32), within: reach)
            ours = DJAttacks(raw.mono, rate: rate, click: true).offset(leaving, within: reach)
        }
        if let ours, let theirs {
            guard abs(ours) <= 0.012 * rate, abs(theirs) <= 0.012 * rate else { throw DJRefusal("kicks off the grid") }
            warp.zero += ours - theirs * warp.rate
        } else if DJPlanner.isTight(plan.recipe) {
            throw DJRefusal("kicks not clear enough to align")
        }
        warp.settle()

        let hand = Int(DJBridge.handover * rate), end = Int(clock.sample(last))
        var quiet = 0, main: [DJSamples] = [], pulse: (beats: [Int], kicks: [Int]) = ([], [])
        for attempt in 0..<2 {
            // The bridge starts in the quietest 20 ms of a beat, the outgoing untouched for 4 beats at least.
            let from = max(raw.start + 64, Int(warp.source(warp.rampStart) - (DJPlanner.lead - 0.5) * tempo.beat * rate))
            quiet = stride(from: from, to: from + Int(tempo.beat * rate), by: 64).min {
                raw.energy($0 - raw.start, hand) < raw.energy($1 - raw.start, hand)
            } ?? from
            // The outgoing as it would run without any move.
            let ramp = Int(warp.rampStart.rounded(.up))
            if warp.isWide { pulse = Self.pulse(heard, warp: warp, raw: raw, clock: clock, last: last) }
            let attacks = warp.isWide ? pulse.beats : (abs(warp.rate - 1) > 0.0001 && !warp.isPitched || warp.pitch != 1) ? kicks(heard, warp: warp, raw: raw, clock: clock, last: last) : []
            main = []
            let bent = warp.bend(raw, from: ramp, count: end - ramp, attacks: attacks)
            main = zip(raw.channels, bent).map { own, bent in
                var x = DJSamples()
                x.reserve(ramp + warp.whole - quiet + bent.count)
                x.append(own[quiet - raw.start..<ramp + warp.whole - raw.start])
                x.append(bent)
                return x
            }
            guard attempt == 0, ours != nil, theirs != nil else { break }
            // Measured again once at the incoming's tempo, where the two meet: what is left is taken off.
            let left = gap(DJWindow(start: quiet - warp.whole, channels: main), plan: plan, clock: clock, coming: inWindow, source: source)
            guard let left, abs(left) > 0.0007 * rate, abs(left) < 0.004 * rate else { break }
            warp.zero += left * warp.rate
            warp.settle()
        }
        // The kicks of a wide gap, where the curve puts them.
        let slid = pulse.kicks.map { warp.time(of: Double($0 + raw.start)) }.filter { $0 > warp.rampStart && $0 < warp.overlap }
        let rampStart = Int(warp.rampStart.rounded(.up)), start = quiet - warp.whole, count = seam - start
        raw.channels = [[], []]

        let settledFrom = clock.sample(-Double(plan.beats + plan.steady))

        var voice: DJVoice.Take?
        if plan.recipe == .longBlend, let singer = plan.singer {
            voice = try words(of: singer, plan: plan, entered: request.entered, reader: singer == .outgoing ? outgoing : incoming, tempo: tempo, clock: clock)
            // Nothing else of the incoming would be heard in the first phrase.
            if voice == nil, plan.entry < plan.beats { throw DJRefusal("no phrase to announce it with") }
        }
        if plan.recipe == .vocalTease {
            let half = Int(rate / 2)
            var refusal = DJRefusal("no phrase")
            for clip in DJPlanner.phrases(plan.incoming) where voice == nil {
                do {
                    voice = try DJVoice.prepare(incoming.read(Int(clip.start * rate) - half, Int(clip.beats * clock.beat) + 3 * half), clip: clip, beat: clock.beat, rate: rate)
                } catch let other as DJRefusal { refusal = other }
            }
            if voice == nil { throw refusal }
        }
        let deck = Deck(plan: plan, clock: clock, main: DJWindow(start: start, channels: main), incoming: inWindow, source: source,
                        voice: voice, warp: warp, readers: (outgoing, incoming),
                        // Its beats may have been moved since: what is left of the delay.
                        late: (ours.map { $0 - (warp.zero - plan.target * rate) }, theirs), click: click)
        main = []

        var mix = (0..<2).map { _ in DJSamples(zeros: count) }
        // Empty until something is heard in them.
        var stems = [DJSamples](repeating: [], count: 4)
        // The outgoing once it rides on the incoming, from the drop on: both channels.
        var riding: [DJSamples] = []
        func note(_ stem: Int, _ x: DJSamples, at: Int) {
            if stems[stem].isEmpty { stems[stem] = DJSamples(zeros: count) }
            stems[stem].add(x, at: at, gain: 0.5)
        }
        let opening = clock.beats(at: Double(start))
        let lanes = DJScore.lanes(plan, open: opening, roll: plan.recipe == .loopRide ? plan.ride : plan.roll, phrase: voice?.phrase)
        for lane in lanes {
            try DJStop.check()
            guard let first = lane.cuts.map(\.at).min(), let final = lane.cuts.map({ $0.at + $0.beats }).max() else { continue }
            let a = max(start, Int(clock.sample(first)) - 512), b = min(seam, Int(clock.sample(max(final, lane.sends.map(\.until).max() ?? final))) + 512)
            for c in 0..<2 {
                var x = try deck.assemble(lane, channel: c, from: a, to: b)
                if let drive = lane.drive { DJEffects.drive(&x, amount: drive, start: a, clock: clock) }
                DJEffects.equalize(&x, low: lane.low, mid: lane.mid, high: lane.high, start: a, clock: clock)
                if let highPass = lane.highPass { DJEffects.highPass(&x, cutoff: highPass, start: a, clock: clock) }
                DJEffects.fade(&x, gainDB: lane.gain, start: a, clock: clock)
                switch lane.deck {
                case .outgoing:
                    if base != 1 { vDSP.multiply(base, x, result: &x) }
                    if settled != 0 {
                        DJEffects.fade(&x, gainDB: DJCurve([(clock.beats(at: Double(rampStart)), 0), (clock.beats(at: settledFrom), settled)]), start: a, clock: clock)
                    }
                case .incoming, .cue: if trim != 1 { vDSP.multiply(trim, x, result: &x) }
                case .voice:
                    // As loud as a beat, whatever the phrase was in its track.
                    let level = DJEffects.dB(voice?.energy ?? 1), wanted = Double(plan.incoming.groove) + trimDB - 6
                    vDSP.multiply(DJEffects.gain(min(9, max(-9, wanted - level))), x, result: &x)
                }
                mix[c].add(x, at: a - start)
                if lane.deck == .outgoing, let ride = plan.match?.ride {
                    let from = max(a, 0), to = min(b, Int(clock.sample(Double(ride))))
                    if to > from { riding.append(DJSamples(x[(from - a)..<(to - a)])) }
                }
                note(lane.deck == .outgoing ? 0 : lane.deck == .voice ? 2 : 1, x, at: a - start)
                for send in lane.sends {
                    // Only while something goes in or rings: the rest is silence.
                    let from = max(0, Int(clock.sample(send.from)) - a - 1024) / DJCurve.step * DJCurve.step
                    let to = min(x.count, Int(clock.sample(send.until)) - a + 1024)
                    guard to > from else { continue }
                    let wet = effect(send, on: DJSamples(x[from..<to]), start: a + from, channel: c, clock: clock)
                    mix[c].add(wet, at: a + from - start)
                    note(3, wet, at: a + from - start)
                }
            }
        }
        let ceiling = min(1.98, max(plan.outgoing.peak * base, plan.incoming.peak * trim))
        let before = plan.match?.entry ?? plan.beats
        let busy = ceiling * (plan.match == nil ? 0.79 : 1), meet = Int(clock.sample(-Double(before))) - start, quietUntil = rampStart - start
        settle(&mix, &stems, under: busy, before: -start, beats: before, clock: clock)
        // Where the two meet nothing gets smaller: nobody should tell when.
        if plan.match == nil { tighten(&mix, &stems, before: -start, clock: clock) }
        if riding.count == 2 { DJPeak.balance(&mix, &stems, &riding, usual: ourLevel, under: ceiling, plan: plan, clock: clock, drop: -start) }
        // Both are heard on for a while after the drop.
        let together = plan.recipe == .doubleDrop || plan.match != nil ? 32.0 : plan.cover > 0 ? Double(plan.cover) + 4 : 0
        let limiter = DJEffects.limit(&mix, rate: rate, top: ceiling) { at in
            // Untouched at both ends: each file's own peaks pass.
            if at < quietUntil || at >= (together > 0 ? Int(together * clock.beat) : -512) - start { return ceiling }
            // Two tracks that meet at their fullest, or a whole drop with a thin melody over it: no more held back than the drop alone.
            if plan.match != nil || plan.cover > 0 && at >= -512 - start { return ceiling }
            return at < meet ? ceiling * 0.92 : at >= -512 - start ? ceiling * 0.85 : busy
        }
        for c in 0..<2 { for i in 0..<min(hand, count) { mix[c][i] *= (Float(i) + 0.5) / Float(hand) } }

        let take = DJTake(plan: plan, clock: clock, drop: -start, seam: count, source: source, mix: mix, outgoing: stems[0], incoming: stems[1],
                          voice: stems[2], effects: stems[3], limiter: limiter, outgoingGain: base, incomingGain: trim, ride: settled, groove: ourLevel + settled, usual: ourLevel,
                          untouched: rampStart - start,
                          edits: Set(lanes.flatMap { lane in lane.cuts.flatMap { [$0.at, $0.at + $0.beats] }.map { Int(deck.place($0, in: lane).rounded()) - start } }).sorted(),
                          looped: lanes.filter { $0.deck == .outgoing && !$0.follows }.flatMap(\.cuts).flatMap { plan.looped($0) },
                          answers: plan.recipe != .hotCueTrade ? [] : lanes.filter { $0.deck == .cue }.flatMap(\.cuts).filter { $0.beats >= 2 }.flatMap { cut in
                              stride(from: cut.at, to: cut.at + cut.beats, by: 1).filter { plan.kicks(at: $0) }
                          },
                          knocks: lanes.filter(\.follows).flatMap(\.cuts).map(\.at).filter { $0 == $0.rounded() },
                          slid: slid.map { $0 - Double(start) })
        let bridge = DJBridge(recipe: plan.recipe, file: request.incoming, exit: Double(quiet) / rate, drop: Double(-start) / rate,
                              verbatim: Double(count) / rate, shift: Double(source + start) / rate, trimDB: Float(trimDB),
                              outgoingTimes: times(plan, warp: warp, start: start, clock: clock))
        return (take, bridge)
    }

    /// The plan with, for each track, the one tempo and phase of the part
    /// that will be heard. A track whose tempo sways is bent like the others
    /// if it holds still enough there.
    private static func steady(_ plan: DJPlan) throws -> DJPlan {
        guard !plan.outgoing.anchors.isEmpty || !plan.incoming.anchors.isEmpty else { return plan }
        let tail = Double(plan.tail), tempo = DJTempo(from: plan.outgoing, to: plan.incoming)
        let head = Double(plan.beats + plan.steady + plan.rampBeats) + DJPlanner.lead
        let out = plan.outgoing.straight(from: plan.target - head * tempo.beat, to: plan.target + max(plan.recipe == .doubleDrop ? 30 : plan.recipe == .dropSwap ? 17 : Double(plan.match?.ride ?? 0) + 1, Double(plan.cover)) * tempo.beat)
        let inc = plan.incoming.straight(from: plan.drop - Double(max(16, plan.length)) * plan.incoming.beat, to: plan.drop + tail * plan.incoming.beat)
        guard max(out.apart, inc.apart) <= 0.004 else { throw DJRefusal(String(format: "the beat sways by %.1f ms there", max(out.apart, inc.apart) * 1000)) }
        var plan = plan
        // Its own beat again: the planner counted from a drop at the usual tempo.
        if !plan.outgoing.anchors.isEmpty { plan.target = out.track.time(ofBeat: out.track.beat(at: plan.target).rounded()) }
        plan.outgoing = out.track
        plan.incoming = inc.track
        return plan
    }

    /// The first phrase of that track that is clean once alone, at the incoming's tempo; nil: none, a blend does without.
    private static func words(of singer: DJPlan.Singer, plan: DJPlan, entered: Double, reader: DJReader, tempo: DJTempo, clock: DJClock) throws -> DJVoice.Take? {
        let ours = singer == .outgoing, rate = clock.rate, half = Int(rate / 2), speed = ours ? tempo.rate ?? 1 : 1, beat = clock.beat * speed
        for clip in ours ? DJPlanner.reminders(plan, entered: entered) : DJPlanner.phrases(plan.incoming) {
            // Told to stop: not for want of a voice.
            try DJStop.check()
            let beats = clip.beats * (ours ? plan.outgoing.beat / tempo.beat : 1)
            let window = try reader.read(Int(clip.start * rate) - half, Int(beats * beat) + 3 * half, at: rate)
            guard var take = try? DJVoice.prepare(window, clip: DJClip(start: clip.start, beats: beats, score: clip.score), beat: beat, rate: rate, ringing: ours) else { continue }
            if speed != 1 {
                // As its track is played now, at the same pitch.
                take.channels = DJStretch.wsola(take.channels, count: Int(Double(take.channels[0].count) / speed), attacks: []) { $0 * speed }
                take.head = Int(Double(take.head) / speed)
            }
            return take
        }
        return nil
    }

    /// How late the outgoing's kicks still are against the incoming's, in
    /// samples: the thump and the click of the kicks have the same say.
    private static func gap(_ main: DJWindow, plan: DJPlan, clock: DJClock, coming: DJWindow, source: Int) -> Double? {
        let ours = main.mono, theirs = coming.mono, reach = 0.02 * clock.rate, beats = plan.meeting
        let found = [false, true].compactMap { click -> Double? in
            guard let a = DJAttacks(ours, rate: clock.rate, click: click).offset(plan.kicks(in: beats.ours).map { clock.sample($0) - Double(main.start) }, within: reach),
                  let b = DJAttacks(theirs, rate: clock.rate, click: click).offset(beats.theirs.map { clock.sample(Double($0)) + Double(source - coming.start) }, within: reach)
            else { return nil }
            return a - b
        }
        return found.isEmpty ? nil : found.reduce(0, +) / Double(found.count)
    }

    /// Loudness of a track's groove, in LU: three phrases as loud as the
    /// analysis says it usually is, for where it leaves may be quieter or
    /// louder, set right by how far they are from its loud beats: a beat with
    /// holes in it is heard as loud as its kicks.
    private static func groove(_ track: DJTrack, _ reader: DJReader, rate: Double) throws -> Double {
        let phrases = track.usualPhrases, powers = try phrases.flatMap { first -> [Float] in
            let from = max(0, Int((track.firstBeat + Double(first) * track.beat) * rate))
            return Self.powers(try reader.read(from, Int(17 * track.beat * rate), at: rate), zero: from, step: track.beat * rate,
                               beats: (0..<16).map(Double.init), rate: rate)
        }
        guard !powers.isEmpty else { return Double(track.groove) }
        let loud = track.level.indices.map { track.loudness($0..<$0 + 1) }.sorted()[track.level.count * 8 / 10]
        let theirs = phrases.map { pow(10, track.loudness($0..<$0 + 16) / 10) }.reduce(0, +) / Double(phrases.count)
        return DJEffects.dB(powers.reduce(0, +) / Float(powers.count)) + loud - 10 * log10(theirs + 1e-9)
    }

    /// The outgoing is never turned up more than that before the drop, nor the incoming down more for its whole file, in dB.
    private static let highestRide = 1.0, lowestTrim = -5.0
    /// The incoming's highest gain, and the peak it may reach with more than the usual 1.5 dB.
    private static let highestTrim = 3.5, usualPeak = 1.45
    /// The loudness most of these tracks have.
    private static let usualLoudness = -8.0

    /// The incoming's gain for its whole file: every track's beat as loud to
    /// the ear, unless ReplayGain already sees to it, and never far from the
    /// outgoing. `ours`, `theirs`: loudness of each beat, gains included; `under`: how far the second may stay below the first.
    static func trim(ours: Double, theirs: Double, under: Double = 1, from out: DJTrack, to inc: DJTrack, request: DJRequest) -> Double {
        let tagged = abs(request.outgoingGain - request.incomingGain) > 0.001
        let wanted = min(max(tagged ? 0 : usualLoudness - theirs, ours - under - theirs), ours + 1.5 - theirs)
        // A quiet track has room for more: up to the peaks of most files as they come, or of the one just heard.
        let heard = Double(out.peak * request.outgoingGain / max(1e-4, request.incomingGain) * DJEffects.gain(Double(request.outgoingTrimDB)))
        let peak = Double(max(0.1, inc.peak)), most = min(highestTrim, 20 * log10(max(usualPeak, min(1.7, heard)) / peak))
        // The loudest sample still fits in the file.
        return max(lowestTrim, min(min(max(1.5, most), 20 * log10(1.98 / peak)), wanted))
    }

    /// Loudness of the beats given, in LU.
    private static func loudness(_ x: DJWindow, zero: Int, step: Double, beats: [Double], rate: Double) -> Double {
        let sum = powers(x, zero: zero, step: step, beats: beats, rate: rate)
        return sum.isEmpty ? -10 : DJEffects.dB(sum.reduce(0, +) / Float(sum.count))
    }

    /// Weighted power of each of them; none when they are out of `x`.
    private static func powers(_ x: DJWindow, zero: Int, step: Double, beats: [Double], rate: Double) -> [Float] {
        guard let first = beats.first, let last = beats.last else { return [] }
        let place = { (beat: Double) in max(0, Int(beat * step) + zero - x.start) }
        let from = place(first), to = min(x.count, place(last + 1))
        guard to > from else { return [] }
        var sum = [Float](repeating: 0, count: beats.count)
        for channel in x.channels {
            let y = DJEffects.weighted(channel[from..<to], rate: rate)
            for (i, beat) in beats.enumerated() { sum[i] += DJEffects.energy(y, place(beat) - from, place(beat + 1) - from) / 2 }
        }
        return sum
    }

    /// Two tracks and their effects add up: the faders come down beat by beat
    /// where the limiter alone would crush them, and back up on the drop.
    private static func settle(_ mix: inout [DJSamples], _ stems: inout [DJSamples], under ceiling: Float, before drop: Int, beats: Int, clock: DJClock) {
        let start = -drop
        let need = (-beats..<0).map { beat -> Double in
            let a = max(0, Int(clock.sample(Double(beat))) + drop), b = min(mix[0].count, Int(clock.sample(Double(beat + 1))) + drop - 256)
            let peak = b > a ? mix.map { vDSP.maximumMagnitude($0[a..<b]) }.max() ?? 0 : 0
            return min(0, 20 * log10(Double(ceiling / max(peak, 1e-6))) + 1.5)
        }
        guard need.contains(where: { $0 < 0 }) else { return }
        var points = [(Double(-beats) - 4, 0.0)]
        for i in need.indices { points.append((Double(i - beats), min(need[i], i > 0 ? need[i - 1] : 0))) }
        points += [(0, need[need.count - 1]), (0, 0)]
        let curve = DJCurve(points)
        for c in mix.indices { DJEffects.fade(&mix[c], gainDB: curve, start: start, clock: clock) }
        for c in stems.indices { DJEffects.fade(&stems[c], gainDB: curve, start: start, clock: clock) }
    }

    /// A drop is only as big as what comes just before it is small: the last
    /// bar's faders come down by what is missing, whatever the two tracks have in it.
    private static func tighten(_ mix: inout [DJSamples], _ stems: inout [DJSamples], before drop: Int, clock: DJClock) {
        let bar = max(0, drop + Int(clock.sample(-4))), end = min(mix[0].count, drop + Int(clock.sample(16)))
        let sides = mix.map { DJEffects.weighted(DJSamples($0[bar..<end]), rate: clock.rate) }
        func level(_ a: Int, _ b: Int) -> Double { DJEffects.dB((DJEffects.energy(sides[0], a - bar, b - bar) + DJEffects.energy(sides[1], a - bar, b - bar)) / 2) }
        let missing = max(-5, level(drop, end) - 4.3 - level(bar, drop))
        guard missing < 0 else { return }
        let curve = DJCurve([(-6, 0), (-4, missing), (0, missing), (0, 0)])
        for c in mix.indices { DJEffects.fade(&mix[c], gainDB: curve, start: -drop, clock: clock) }
        for c in stems.indices { DJEffects.fade(&stems[c], gainDB: curve, start: -drop, clock: clock) }
    }

    /// The outgoing's kicks up to a beat, in `raw`.
    private static func kicks(_ heard: DJAttacks, warp: Warp, raw: DJWindow, clock: DJClock, last: Double) -> [Int] {
        // The outgoing's own beats, in its file.
        let first = ((warp.source(warp.rampStart) - warp.zero) / warp.beat).rounded(.down) - 1
        var found: [Int] = []
        for n in stride(from: first, through: last, by: 1) {
            if let kick = heard.near(warp.zero + n * warp.beat - Double(raw.start), within: 0.02 * clock.rate) { found.append(Int(kick)) }
        }
        return found
    }

    /// The same for a wide gap, `beats` for all of them: where nothing strikes, or something else
    /// than the kick, the beat with the kicks' usual delay.
    private static func pulse(_ heard: DJAttacks, warp: Warp, raw: DJWindow, clock: DJClock, last: Double) -> (beats: [Int], kicks: [Int]) {
        let zero = warp.source(0), first = ((warp.source(warp.rampStart) - zero) / warp.beat).rounded(.down) - 1
        let grid = stride(from: first, through: last, by: 1).map { zero + $0 * warp.beat - Double(raw.start) }
        let late = grid.map { beat in heard.near(beat, within: 0.02 * clock.rate).map { $0 - beat } }, known = late.compactMap { $0 }.sorted()
        let usual = known.isEmpty ? 0 : known[known.count / 2]
        let kicks = zip(grid, late).map { beat, late in late.flatMap { abs($0 - usual) < 0.005 * clock.rate ? Int(beat + $0) : nil } }
        return (zip(grid, kicks).map { $1 ?? Int($0 + usual) }, kicks.compactMap { $0 })
    }

    private static func effect(_ send: DJSend, on x: DJSamples, start: Int, channel: Int, clock: DJClock) -> DJSamples {
        var input = x
        DJEffects.fade(&input, gainDB: DJCurve([(send.from, -80), (send.from, send.level), (send.to, send.level), (send.to, -80)]), start: start, clock: clock)
        var wet: DJSamples
        if let seconds = send.room {
            let thin = DJEffects.filter(input, DJEffects.section(highPass: true, cutoff: send.lowCut, q: 0.7071, rate: clock.rate))
            wet = DJEffects.room(thin, seconds: seconds, side: channel, rate: clock.rate)
        } else {
            wet = DJEffects.echo(input, delay: Int((send.delay * clock.beat).rounded()), feedback: Float(send.feedback), lowCut: send.lowCut,
                                 highCut: send.highCut, rate: clock.rate)
        }
        DJEffects.fade(&wet, gainDB: DJCurve([(send.until, 0), (send.until, -80)]), start: start, clock: clock)
        return wet
    }

    /// What the outgoing's title and progress bar say until the drop: still while a loop plays.
    private static func times(_ plan: DJPlan, warp: Warp, start: Int, clock: DJClock) -> [DJBridge.Point] {
        let held: Double = switch plan.recipe {
        case .rollSlam: -Double(plan.beats)
        case .fakeDrop: -16
        case .doubleDrop, .dropSwap, .meeting: 0
        case .brake: -1
        default: -4
        }
        let from = warp.rampStart, to = warp.overlap, stop = clock.sample(plan.hold > 0 ? min(held, -Double(plan.hold)) : max(held, -Double(plan.beats)))
        var at = [Double(start)] + (0...8).map { from + (to - from) * Double($0) / 8 }
        if stop > to { at.append(stop) }
        var points = at.map { DJBridge.Point(item: ($0 - Double(start)) / clock.rate, file: warp.source($0) / clock.rate) }
        if stop < 0 { points.append(DJBridge.Point(item: Double(-start) / clock.rate, file: points[points.count - 1].file)) }
        return points
    }

    // MARK: The outgoing's tempo

    /// Which sample of the outgoing file (at the output's rate) plays at each output sample, 0 the drop.
    struct Warp {
        /// The one that falls on the drop.
        var zero: Double
        let rate: Double
        /// Its beat, in its own samples.
        let beat: Double
        let overlap: Double
        let ramp: Double
        /// Before the ramp: source = t + whole, a whole number so that the samples are copied.
        private(set) var whole = 0
        private let hz: Double
        private var rest = 0.0
        /// Small gaps are played faster or slower as on a turntable, the others keep their pitch.
        let isPitched: Bool
        /// Wide ones by whole pieces rather than grains.
        let isWide: Bool
        /// How much higher it is once there (1: as it is).
        let pitch: Double

        init(plan: DJPlan, tempo: DJTempo, clock: DJClock) {
            rate = tempo.rate ?? 1
            pitch = pow(2, Double(plan.match?.tune ?? 0) / 12)
            isWide = tempo.glides
            hz = clock.rate
            beat = tempo.beat * clock.rate
            zero = plan.target * clock.rate
            overlap = clock.sample(-Double(plan.beats + plan.steady))
            // As many of its beats as planned go by while its speed changes.
            ramp = 2 * Double(plan.rampBeats) * beat / (1 + rate)
            // Not under another melody for long: a tenth of a semitone at most.
            let together = plan.recipe == .longBlend || plan.recipe == .doubleDrop || plan.match != nil || plan.cover > 0
            isPitched = plan.match?.pitched == true ? true : together ? abs(rate - 1) <= 0.006 : rate >= 0.98 && rate <= 1.03
            settle()
        }

        var rampStart: Double { overlap - ramp }

        mutating func settle() {
            let at = zero + overlap * rate - ramp * (1 + rate) / 2 - rampStart
            whole = Int(at.rounded())
            rest = at - Double(whole)
        }

        func source(_ t: Double) -> Double {
            if t >= overlap { return zero + t * rate }
            let u = t - rampStart
            if u <= 0 { return t + Double(whole) }
            return t + Double(whole) + rest * (2 * u / ramp - u * u / ramp / ramp) + (rate - 1) * u * u / (2 * ramp)
        }

        /// The output sample at which that one plays, in the ramp or before.
        func time(of sample: Double) -> Double { time(ofBeat: (sample - zero) / beat) }

        /// When one of its beats is heard, those of the timeline once at the incoming's tempo.
        func time(ofBeat n: Double) -> Double {
            guard n * beat < overlap * rate else { return n * beat / rate }
            var a = min(rampStart, zero + n * beat - Double(whole)) - 1, b = overlap
            for _ in 0..<50 { if source((a + b) / 2) < zero + n * beat { a = (a + b) / 2 } else { b = (a + b) / 2 } }
            return (a + b) / 2
        }

        func bend(_ raw: DJWindow, from: Int, count: Int, attacks: [Int]) -> [DJSamples] {
            let shift = Double(raw.start)
            if pitch != 1, !attacks.isEmpty {
                return DJStretch.tuned(raw.channels, count: count, attacks: attacks, wide: isWide ? hz : nil, pitch: { t in
                    let at = Double(from) + t
                    return at >= overlap ? pitch : at <= rampStart ? 1 : pow(pitch, (at - rampStart) / ramp)
                }) { source(Double(from) + $0) - shift }
            }
            if rate == 1, rest == 0 { return raw.channels.map { DJSamples($0[from + whole - raw.start..<from + whole - raw.start + count]) } }
            if isWide, !attacks.isEmpty { return DJStretch.splice(raw.channels, count: count, beats: attacks, rate: hz) { source(Double(from) + $0) - shift } }
            if isPitched || attacks.isEmpty { return DJStretch.varispeed(raw.channels, count: count) { source(Double(from) + $0) - shift } }
            return DJStretch.wsola(raw.channels, count: count, attacks: attacks) { source(Double(from) + $0) - shift }
        }
    }

    // MARK: Decks

    private final class Deck {
        let plan: DJPlan, clock: DJClock, main: DJWindow, incoming: DJWindow, source: Int, voice: DJVoice.Take?, warp: Warp
        let readers: (outgoing: DJReader, incoming: DJReader)
        /// The usual delay of each side's kicks after its beats, in samples: a loop from elsewhere may have another.
        let late: (outgoing: Double?, incoming: Double?)
        /// Measured on the click of the kicks alone.
        let click: Bool
        /// Loops taken elsewhere than in what is already decoded, by their first beat.
        private var loops: [String: DJWindow] = [:]

        init(plan: DJPlan, clock: DJClock, main: DJWindow, incoming: DJWindow, source: Int, voice: DJVoice.Take?, warp: Warp,
             readers: (outgoing: DJReader, incoming: DJReader), late: (outgoing: Double?, incoming: Double?), click: Bool) {
            self.plan = plan
            self.clock = clock
            self.main = main
            self.incoming = incoming
            self.source = source
            self.voice = voice
            self.warp = warp
            self.readers = readers
            self.late = late
            self.click = click
        }

        /// The sample a beat of a lane falls on.
        func place(_ beat: Double, in lane: DJLane) -> Double {
            lane.follows && beat < -Double(plan.beats + plan.steady) ? warp.time(ofBeat: beat) : clock.sample(beat)
        }

        /// The cuts of a lane one after the other, joined over 3 ms just before each beat.
        func assemble(_ lane: DJLane, channel c: Int, from a: Int, to b: Int) throws -> DJSamples {
            var out = DJSamples(zeros: b - a)
            let lead = Int(clock.lead), fade = Int(clock.fade)
            for cut in lane.cuts {
                let at = Int(place(cut.at, in: lane).rounded()), end = Int(place(cut.at + cut.beats, in: lane).rounded())
                let begin = max(a, at - lead - fade), stop = min(b, end - lead)
                guard stop > begin else { continue }
                var (window, shift) = try material(lane.deck, cut: cut, at: at)
                let release = max(fade, Int(cut.release * clock.rate)), opens = begin > a, closes = stop < b || cut.release > 0.003
                var x = window.channels[c]
                if cut.brake {
                    let length = Double(max(1, end - at)), first = Double(at + shift)
                    x = DJStretch.varispeed([x], count: stop - begin) { q in
                        let t = Double(begin - at) + q
                        return first + (t <= 0 ? t : t - t * t / (2 * length))
                    }[0]
                    shift = -begin
                }
                for i in begin..<stop {
                    let j = i + shift
                    guard j >= 0, j < x.count else { continue }
                    var g: Float = 1
                    if opens, i < begin + fade { g = (Float(i - begin) + 0.5) / Float(fade) }
                    if closes, i >= stop - release { g *= (Float(stop - i) - 0.5) / Float(release) }
                    out[i - a] += g * x[j]
                }
            }
            return out
        }

        /// The samples of a cut: `i + shift` is the window's index for output sample i.
        private func material(_ deck: DJLane.Deck, cut: DJCut, at: Int) throws -> (DJWindow, Int) {
            switch deck {
            case .voice:
                guard let voice else { throw DJRefusal("no voice") }
                return (DJWindow(start: 0, channels: voice.channels), voice.head + Int((cut.from * clock.beat).rounded()) - at)
            case .incoming where clock.slide.map { cut.at < $0.end } ?? false:
                return bent(incoming, from: source - incoming.start + Int((cut.from * clock.beat).rounded()), cut: cut, at: at)
            case .incoming:
                return (incoming, source - incoming.start + Int((cut.from * clock.beat).rounded()) - Int((cut.at * clock.beat).rounded()))
            case .cue:
                let from = source + Int((cut.from * clock.beat).rounded())
                // Its first bar, as it is.
                let slides = clock.slide.map { cut.at < $0.end } ?? false
                if cut.from >= 0, cut.from < 4 { return slides ? bent(incoming, from: from - incoming.start, cut: cut, at: at) : (incoming, from - incoming.start - at) }
                let window = try loop("cue \(cut.from)") {
                    let raw = try readers.incoming.read(from - 2048, Int(8 * clock.beat) + 4096), kicks = DJAttacks(raw.mono, rate: clock.rate, click: click)
                    // Laid by its kicks on the outgoing's: unheard, they could be a flam away.
                    guard let own = kicks.offset((0..<8).map { 2048 + Double($0) * clock.beat }, within: 0.02 * clock.rate) else {
                        throw DJRefusal("the loop's kicks are not clear")
                    }
                    let off = Int(max(-1024, min(1024, own - (late.incoming ?? own))))
                    return DJWindow(start: 0, channels: raw.channels.map { DJSamples($0[(1536 + off)...]) })
                }
                if slides { return bent(window, from: 512, cut: cut, at: at) }
                return (window, 512 - at)
            case .outgoing:
                let from = Int(clock.sample(cut.from).rounded())
                // Running on, or a loop of what has just been heard at this tempo: in the ramp, its beats are not where the clock says.
                if cut.from == cut.at || (cut.from >= -Double(plan.beats + plan.steady) && from + Int(cut.beats * clock.beat) <= main.start + main.count) {
                    return (main, from - main.start - at)
                }
                let beats = max(4, cut.beats.rounded(.up)), step = clock.beat
                let window = try loop("out \(cut.from) \(beats)") {
                    let first = Int(warp.source(0) + cut.from * warp.beat), count = Int(beats * step) + 1024
                    let raw = try readers.outgoing.read(first - 4096, Int(Double(count) * warp.rate) + 8192, at: clock.rate)
                    let heard = DJAttacks(raw.mono, rate: clock.rate, click: click), lead = self.warp.source(0) + cut.from * warp.beat - Double(raw.start)
                    let own = heard.offset((0..<Int(beats)).map { lead + Double($0) * warp.beat }, within: 0.02 * clock.rate)
                    // On its own kicks when both can be told, else on the grid.
                    let off = own.flatMap { own in late.outgoing.map { own - $0 } } ?? 0
                    let kicks = (0...Int(beats)).compactMap { heard.near(4096 + Double($0) * warp.beat, within: 0.02 * clock.rate).map { Int($0) } }
                    let place = { (t: Double) in (t - 512) * self.warp.rate + lead + off }
                    let channels = warp.isPitched || kicks.isEmpty ? DJStretch.varispeed(raw.channels, count: count, source: place)
                        : DJStretch.wsola(raw.channels, count: count, attacks: kicks, source: place)
                    return DJWindow(start: 0, channels: channels)
                }
                return (window, 512 - at)
            }
        }

        /// The incoming while the tempo is not its own yet: its beats fall on the
        /// outgoing's, at the same pitch. `first`: the sample of the cut's first beat in `x`.
        private func bent(_ x: DJWindow, from first: Int, cut: DJCut, at: Int) -> (DJWindow, Int) {
            let margin = Int(clock.lead + clock.fade) + 64, start = at - margin, count = Int(clock.sample(cut.at + cut.beats)) + margin - start
            let place = { (t: Double) in Double(first) + (self.clock.beats(at: Double(start) + t) - cut.at) * self.clock.beat }
            let window = loop("bent \(first) \(cut.at)") {
                let kicks = stride(from: -1, through: cut.beats + 1, by: 1).map { first + Int($0 * clock.beat + (late.incoming ?? 0)) }.filter { $0 > 0 }
                let slight = clock.slide.map { abs($0.from / clock.beat - 1) <= 0.006 } ?? true
                return DJWindow(start: 0, channels: slight ? DJStretch.varispeed(x.channels, count: count, source: place)
                    : DJStretch.wsola(x.channels, count: count, attacks: kicks, source: place))
            }
            return (window, -start)
        }

        private func loop(_ name: String, _ make: () throws -> DJWindow) rethrows -> DJWindow {
            if let known = loops[name] { return known }
            let made = try make()
            loops[name] = made
            return made
        }
    }

    // MARK: Writing

    /// 16 bits, samples × `DJBridge.scale`: the bridge, then the incoming file to its real end.
    private static func write(_ take: DJTake, incoming: DJReader, to url: URL) throws {
        let part = url.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: part)
        do {
            guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: incoming.rate, channels: 2, interleaved: true),
                  let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1 << 16) else { throw DJRefusal("no memory") }
            // Closed by its deinit, before the rename.
            try autoreleasepool {
                let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: incoming.rate, AVNumberOfChannelsKey: 2,
                                               AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                                               AVAudioFileTypeKey: kAudioFileCAFType]
                let file = try AVAudioFile(forWriting: part, settings: settings, commonFormat: .pcmFormatInt16, interleaved: true)
                func put(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>, _ frames: Int, gain: Float) throws {
                    let out = block.int16ChannelData![0], g = gain * DJBridge.scale * 32768
                    for (c, x) in [left, right].enumerated() {
                        for i in 0..<frames { out[2 * i + c] = Int16(max(-32768, min(32767, (x[i] * g).rounded()))) }
                    }
                    block.frameLength = AVAudioFrameCount(frames)
                    try file.write(from: block)
                }
                var i = 0
                while i < take.seam {
                    let frames = min(1 << 16, take.seam - i)
                    try take.mix[0].withUnsafeBufferPointer { l in
                        try take.mix[1].withUnsafeBufferPointer { r in try put(l.baseAddress! + i, r.baseAddress! + i, frames, gain: 1) }
                    }
                    i += frames
                }
                let from = take.source + take.seam - take.drop
                try incoming.stream(from: from) { buffer, _, frames in
                    let x = buffer.floatChannelData!
                    try put(x[0], x[buffer.format.channelCount > 1 ? 1 : 0], frames, gain: take.incomingGain)
                }
                let missing = take.seam + incoming.length - from - Int(file.length)
                guard abs(missing) <= Int(DJReader.slack * incoming.rate) else {
                    throw DJUnreadable(description: String(format: "%.1f s of the incoming missing", Double(missing) / incoming.rate))
                }
            }
            try FileManager.default.moveItem(at: part, to: url)
        } catch {
            try? FileManager.default.removeItem(at: part)
            throw error
        }
    }
}

extension DJPlan {
    /// Whether the outgoing has a kick on a beat of the timeline, nothing moved.
    func kicks(at beat: Double) -> Bool {
        let tempo = DJTempo(from: outgoing, to: incoming)
        let n = Int(outgoing.beat(at: target + source(beat) * tempo.beat).rounded())
        return outgoing.kick.indices.contains(n) && outgoing.kick[n]
    }

    func kicks(in beats: Range<Int>) -> [Double] { beats.map(Double.init).filter { kicks(at: $0) } }

    /// Those where both have one, where they meet: before the drop, the incoming's loop has one on each beat.
    func strikes(in beats: Range<Int>) -> [Double] {
        kicks(in: beats).filter { $0 < 0 && match?.loop != nil || answers($0) }
    }

    /// Whether the incoming has a kick on a beat of the timeline.
    func answers(_ beat: Double) -> Bool {
        let n = Int((incoming.beat(at: drop) + beat).rounded())
        return incoming.kick.indices.contains(n) && incoming.kick[n]
    }

    /// The beats where a cut taken from elsewhere brings a kick of the outgoing.
    func looped(_ cut: DJCut) -> [Double] {
        guard cut.from != cut.at, !cut.brake, cut.from == cut.from.rounded() else { return [] }
        return stride(from: 0, to: cut.beats - 0.4, by: 1).filter { cut.at + $0 == (cut.at + $0).rounded() && kicks(at: cut.from + $0) }.map { cut.at + $0 }
    }

    /// The beats that must agree: the outgoing's while it plays alone and
    /// unfiltered (a filter moves what is taken for the attack), the incoming's from its drop.
    var meeting: (ours: Range<Int>, theirs: Range<Int>) {
        switch recipe {
        case .rollSlam: (-beats - 16..<(-beats), 0..<16)
        case .brake: (-28..<(-6), 0..<16)
        case .echoOut: (-28..<(-12), 0..<16)
        case .loopRide: (-beats..<(-beats / 2), 0..<16)
        case .fakeDrop: (-beats..<(-16), 0..<16)
        // Before most of the answers, whose clicks come over it.
        case .hotCueTrade: (-beats - 16..<(-beats + 4), 0..<16)
        // Its own drop, not heard.
        case .dropSwap: (0..<16, 0..<16)
        case .bassSwap, .vocalTease: (-beats..<(-12), 0..<16)
        // While its mids are still whole, or nearly.
        case .longBlend: (-beats..<(-beats / 2), 0..<16)
        case .doubleDrop: (0..<28, 0..<28)
        // Its own build has no kick: by those of its drop then.
        case .meeting: (kicks(in: -beats..<0).count >= 6 ? -beats..<0 : 0..<16, 0..<16)
        }
    }

    /// The incoming's recognisable beat for `loopRide`, from its place on the timeline.
    var ride: Double? { DJPlanner.hook(incoming, after: drop).map { ((($0.start - drop) / incoming.beat) / 4).rounded() * 4 } }
}

private extension DJWindow {
    func energy(_ from: Int, _ count: Int) -> Float { channels.map { DJEffects.energy($0, from, from + count) }.reduce(0, +) }
}

extension DJSamples {
    mutating func add(_ x: DJSamples, at: Int, gain: Float = 1) {
        let from = Swift.max(0, -at), n = Swift.min(x.count, count - at) - from
        guard n > 0 else { return }
        withUnsafeMutableBufferPointer { out in
            x.withUnsafeBufferPointer { x in
                var g = gain
                vDSP_vsma(x.baseAddress! + from, 1, &g, out.baseAddress! + at + from, 1, out.baseAddress! + at + from, 1, vDSP_Length(n))
            }
        }
    }
}
