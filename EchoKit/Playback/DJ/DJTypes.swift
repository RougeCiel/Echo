import Foundation

// AutoMix DJ: what its parts hand to each other. The analysis (`DJAnalyzer`)
// describes a whole file, the planner (`DJPlanner`) picks a recipe and its
// cues, the renderer (`DJRenderer`) makes the transition in advance as one
// file the player plays (`DJBridge`).

/// A whole file, beat by beat. Times are in seconds of the file as decoded
/// (sample 0 is 0 s, for AVAudioFile as for AVPlayer).
public struct DJTrack: Codable, Equatable, Sendable {
    /// Raised when the analysis changes: older ones are worked out again.
    public static let version = 6

    public var version = DJTrack.version
    public var sampleRate: Double
    /// The real end of the audio, not the announced one.
    public var duration: Double
    /// The audible music.
    public var musicStart: Double
    public var musicEnd: Double
    public var bpm: Double
    /// The attack of the file's first beat, even before any kick (a hair
    /// under 0 when the file cuts into it); beat n is at `firstBeat + n × 60 / bpm`.
    public var firstBeat: Double
    /// nil: precise enough for DJ cuts, else why not (for the log).
    public var refusal: String?
    /// First beat of 16, the kick coming back after a break; attack to the millisecond.
    public var drops: [DJDrop]
    /// Per beat, from beat 0 (all the same count). A kick has its lows: one filtered out does not count.
    public var kick: [Bool]
    /// Level of each beat in dB: below 150 Hz, 150-600, 600-2000, 2000-6000, above.
    public var bands: [[Float]]
    /// Full-band level of each beat, in dB.
    public var level: [Float]
    /// 0…1, how likely a voice is; all 0 when the detector could not run.
    public var vocal: [Float]
    /// The level of its loud beats (80th percentile), in dB.
    public var groove: Float
    /// Highest sample, above 1 for most lossy files.
    public var peak: Float
    /// Voice alone or nearly, the best first.
    public var phrases: [DJClip]
    /// 4 or 8 beats of its groove, without voice, that repeat well: its recognisable beat.
    public var hooks: [DJClip]
    /// 0…11 (C…B), minor or not; nil: unclear.
    public var key: DJKey?
    /// Where beats strike when the tempo sways (a band, a vinyl), `bpm` and
    /// `firstBeat` then only its average; empty: a clock, as nearly always.
    public var anchors: [DJAnchor]
    /// The voice detector was refused (it may be in the background): to be heard again.
    public var voiceless: Bool
    /// Twelve bytes per beat: how much each note, C to B, stands out in it. Empty: not known.
    public var notes: Data
    /// Four bytes per beat: how sharply something above 600 Hz strikes on each of its sixteenths. Empty: not known.
    public var rhythm: Data
    /// Four bytes per beat: where its kick strikes around it, by its thump then by its click, whole then without its bass,
    /// in fifths of a ms from -25 (255: unclear). Empty: not known.
    public var attacks: Data

    public init(sampleRate: Double, duration: Double, musicStart: Double, musicEnd: Double, bpm: Double, firstBeat: Double,
                refusal: String? = nil, drops: [DJDrop] = [], kick: [Bool] = [], bands: [[Float]] = [], level: [Float] = [],
                vocal: [Float] = [], groove: Float = 0, peak: Float = 1, phrases: [DJClip] = [], hooks: [DJClip] = [], key: DJKey? = nil,
                anchors: [DJAnchor] = [], voiceless: Bool = false, notes: Data = Data(), rhythm: Data = Data(), attacks: Data = Data()) {
        self.sampleRate = sampleRate
        self.duration = duration
        self.musicStart = musicStart
        self.musicEnd = musicEnd
        self.bpm = bpm
        self.firstBeat = firstBeat
        self.refusal = refusal
        self.drops = drops
        self.kick = kick
        self.bands = bands
        self.level = level
        self.vocal = vocal
        self.groove = groove
        self.peak = peak
        self.phrases = phrases
        self.hooks = hooks
        self.key = key
        self.anchors = anchors
        self.voiceless = voiceless
        self.notes = notes
        self.rhythm = rhythm
        self.attacks = attacks
    }

    /// Seconds per beat, on average when the tempo sways.
    public var beat: Double { 60 / bpm }
    /// The only two ways from beats to times and back: exact where the tempo sways too.
    public func time(ofBeat n: Double) -> Double { anchors.time(ofBeat: n, first: firstBeat, beat: beat) }
    public func beat(at time: Double) -> Double { anchors.beat(at: time, first: firstBeat, beat: beat) }

    /// The same track with the one tempo and phase that suit best between two
    /// times, the beats counted the same, and how far a beat strikes from
    /// them there, in seconds. Itself when its tempo does not sway.
    public func straight(from a: Double, to b: Double) -> (track: DJTrack, apart: Double) {
        guard !anchors.isEmpty else { return (self, 0) }
        let first = beat(at: min(a, b)).rounded(.down), last = max(first + 8, beat(at: max(a, b)).rounded(.up))
        let beats = Array(stride(from: first, through: last, by: 1)), times = beats.map { time(ofBeat: $0) }
        let n = Double(beats.count), middle = beats.reduce(0, +) / n, mean = times.reduce(0, +) / n
        let slope = zip(beats, times).reduce(0) { $0 + ($1.0 - middle) * ($1.1 - mean) } / beats.reduce(0) { $0 + ($1 - middle) * ($1 - middle) }
        var track = self
        track.anchors = []
        track.bpm = 60 / slope
        track.firstBeat = mean - middle * slope
        return (track, zip(beats, times).map { abs(track.time(ofBeat: $0) - $1) }.max() ?? 0)
    }
}

/// A beat whose time is known.
public struct DJAnchor: Codable, Equatable, Sendable {
    public var beat: Double
    public var time: Double

    public init(beat: Double, time: Double) {
        self.beat = beat
        self.time = time
    }
}

extension [DJAnchor] {
    /// Straight lines between the anchors, the usual tempo before and after them.
    func time(ofBeat n: Double, first: Double, beat: Double) -> Double {
        guard let start = self.first, let end = last else { return first + n * beat }
        if n <= start.beat { return start.time + (n - start.beat) * beat }
        guard let next = firstIndex(where: { $0.beat > n }) else { return end.time + (n - end.beat) * beat }
        let a = self[next - 1], b = self[next]
        return a.time + (n - a.beat) * (b.time - a.time) / (b.beat - a.beat)
    }

    func beat(at time: Double, first: Double, beat: Double) -> Double {
        guard let start = self.first, let end = last else { return (time - first) / beat }
        if time <= start.time { return start.beat + (time - start.time) / beat }
        guard let next = firstIndex(where: { $0.time > time }) else { return end.beat + (time - end.time) / beat }
        let a = self[next - 1], b = self[next]
        return a.beat + (time - a.time) * (b.beat - a.beat) / (b.time - a.time)
    }
}

public struct DJDrop: Codable, Equatable, Sendable {
    /// The kick's attack, in seconds.
    public var time: Double
    /// Beats without a kick just before (a stray one or two aside), and with
    /// one after (holes of less than 8 beats included).
    public var breakBeats: Int
    public var kickBeats: Int
    /// Its first 16 beats against the track's groove, in dB: under -1.5, not its full power.
    public var level: Float

    public init(time: Double, breakBeats: Int, kickBeats: Int, level: Float) {
        self.time = time
        self.breakBeats = breakBeats
        self.kickBeats = kickBeats
        self.level = level
    }
}

public struct DJClip: Codable, Equatable, Sendable {
    public var start: Double
    public var beats: Double
    /// 0…1.
    public var score: Float

    public init(start: Double, beats: Double, score: Float) {
        self.start = start
        self.beats = beats
        self.score = score
    }
}

public struct DJKey: Codable, Equatable, Sendable {
    public var tonic: Int
    public var minor: Bool

    public init(tonic: Int, minor: Bool) {
        self.tonic = tonic
        self.minor = minor
    }
}

public enum DJRecipe: String, Codable, CaseIterable, Sendable {
    /// The incoming build over the outgoing kick, the bass swapped on the drop.
    case bassSwap
    /// Loops of the outgoing getting shorter, half a beat of silence, the drop.
    case rollSlam
    /// The incoming voice announced over the outgoing beat, then its drop.
    case vocalTease
    /// The incoming beat looped under the outgoing, as from a third deck.
    case loopRide
    /// The incoming answers by hot cues over the beat of the outgoing.
    case hotCueTrade
    /// The outgoing leaves in an echo.
    case echoOut
    /// Both drops at once, one bass.
    case doubleDrop
    /// A false drop, chopped, before the real one.
    case fakeDrop
    /// The outgoing's own break and build, and the incoming's drop where its own would come.
    case dropSwap
    /// The outgoing record braked by hand for a beat, its pitch falling into the drop.
    case brake
    /// Both tracks together for 48 beats or more under the outgoing's kick, one of the two voices going from one to the other.
    case longBlend
    /// The passages of the two tracks that fit best, laid on each other: the incoming's beat under the outgoing, then the outgoing riding on it.
    case meeting
}

/// A transition ready to play: one file, the bridge then the rest of the
/// incoming track to its end, at the incoming file's sample rate.
public struct DJBridge: Equatable, Sendable {
    public var recipe: DJRecipe
    /// CAF, 16-bit, samples × `scale` (lossy files decode above 1): the tap divides by it.
    public var file: URL
    public static let scale: Float = 0.5
    /// The outgoing file's time at which the bridge starts. It begins with the
    /// outgoing audio untouched, faded in over `handover` while the tap of the
    /// outgoing item fades out as much (linear: the same audio on both sides).
    public var exit: Double
    public static let handover = 0.02
    /// Item time of the incoming drop: the title changes there.
    public var drop: Double
    /// From this item time on, the incoming file untouched but for `trim`: its time is item + `shift`.
    public var verbatim: Double
    public var shift: Double
    /// Gain applied to the incoming samples for the whole file, in dB (its groove at the others' level).
    public var trimDB: Float
    /// Before the drop, the outgoing file's time by item time, straight lines between (title, elapsed, going back).
    public var outgoingTimes: [Point]
    /// `DJPlan.beats` of the plan it was made from.
    public var beats: Int

    public struct Point: Equatable, Sendable {
        public var item: Double
        public var file: Double
        public init(item: Double, file: Double) {
            self.item = item
            self.file = file
        }
    }

    public init(recipe: DJRecipe, file: URL, exit: Double, drop: Double, verbatim: Double, shift: Double, trimDB: Float,
                outgoingTimes: [Point], beats: Int = 0) {
        self.recipe = recipe
        self.file = file
        self.exit = exit
        self.drop = drop
        self.verbatim = verbatim
        self.shift = shift
        self.trimDB = trimDB
        self.outgoingTimes = outgoingTimes
        self.beats = beats
    }

    /// The outgoing file's time at `item`, before the drop.
    public func outgoingTime(atItem item: Double) -> Double {
        guard let first = outgoingTimes.first, let last = outgoingTimes.last else { return exit + item }
        if item <= first.item { return first.file + (item - first.item) }
        guard let next = outgoingTimes.firstIndex(where: { $0.item > item }) else { return last.file }
        let a = outgoingTimes[next - 1], b = outgoingTimes[next]
        return a.file + (b.file - a.file) * (item - a.item) / max(1e-9, b.item - a.item)
    }
}

/// What the player asks for.
public struct DJRequest: Sendable {
    public var outgoing: URL
    public var incoming: URL
    /// The outgoing file's time before which the bridge must not start.
    public var earliestExit: Double
    /// Where the outgoing was entered by the last mix (0: from its start): enough of it must have been heard.
    public var entered: Double
    /// ReplayGain and preamp of each, linear: the item's tap applies the incoming's to the whole file.
    public var outgoingGain: Float
    public var incomingGain: Float
    /// The trim the outgoing already plays with, in dB (it may itself come from a bridge).
    public var outgoingTrimDB: Float
    /// The last transitions, the newest last.
    public var recent: [DJRecipe]
    /// Their `DJPlan.beats`, the newest last: short and long ones take turns (told from the recipes when empty).
    public var recentBeats: [Int]
    /// Same seed, same transition.
    public var seed: UInt64
    /// For a render: when it must be over; nil: no hurry.
    public var deadline: DJDeadline?

    public init(outgoing: URL, incoming: URL, earliestExit: Double, entered: Double = 0, outgoingGain: Float = 1,
                incomingGain: Float = 1, outgoingTrimDB: Float = 0, recent: [DJRecipe] = [], recentBeats: [Int] = [], seed: UInt64 = 0) {
        self.outgoing = outgoing
        self.incoming = incoming
        self.earliestExit = earliestExit
        self.entered = entered
        self.outgoingGain = outgoingGain
        self.incomingGain = incomingGain
        self.outgoingTrimDB = outgoingTrimDB
        self.recent = recent
        self.recentBeats = recentBeats
        self.seed = seed
    }
}

/// When a render must be over, in the outgoing file's time as it plays on.
public struct DJDeadline: Sendable {
    /// Where the outgoing was when this was made.
    private let now: Double
    /// Not a clock that goes on while the device sleeps: the outgoing does not.
    private let since = SuspendingClock.now
    public var end: Double

    public init(now: Double, end: Double) {
        self.now = now
        self.end = end
    }

    /// Where the outgoing is, if it has not been paused since: it is never further.
    var time: Double { now + (SuspendingClock.now - since) / .seconds(1) }
}

/// Why there is no DJ transition: AutoMix takes over.
public struct DJRefusal: Error, Equatable, Sendable, CustomStringConvertible {
    public var description: String
    public init(_ description: String) { self.description = description }
}

/// The two steps the player drives, apart so that nothing is rendered for a
/// track that ends up skipped.
public protocol DJMixing: Sendable {
    /// Analyses both files (kept between calls) and picks recipe and cues.
    /// Throws `DJRefusal` when the pair does not suit.
    func plan(_ request: DJRequest) async throws -> DJPlan
    /// Renders and checks the transition into `directory`. Throws
    /// `DJRefusal` when the result is not good enough.
    func render(_ plan: DJPlan, for request: DJRequest, in directory: URL) async throws -> DJBridge
}

/// The recipe with its cues. Beats are at the incoming tempo, 0 the drop.
public struct DJPlan: Equatable, Sendable {
    public var recipe: DJRecipe
    /// The incoming file's time of its drop.
    public var drop: Double
    /// The outgoing file's time that falls on it (on a count of 16 beats from its own last drop).
    public var target: Double
    /// Beats of transition before the drop, tempo ramp not counted.
    public var beats: Int
    /// Beats of tempo ramp before them.
    public var rampBeats: Int
    /// Outgoing file's time where the bridge starts, about right until rendered.
    public var exit: Double
    public var outgoing: DJTrack
    public var incoming: DJTrack
    public var seed: UInt64
    /// Beats before the drop filled by the outgoing's last 16 over again, where its beat stops too early.
    public var hold: Int
    /// Whose words are heard in `longBlend`: the outgoing's as a reminder, the incoming's as an announcement; nil: no one's.
    public var singer: Singer?

    /// What `meeting` is made of.
    public var match: DJMatch?

    public enum Singer: Equatable, Sendable { case outgoing, incoming }

    /// Beats after the drop over which the outgoing's melody stays, where the incoming's comes in without its own; 0: it is gone by then.
    public var cover: Int

    public init(recipe: DJRecipe, drop: Double, target: Double, beats: Int, rampBeats: Int, exit: Double,
                outgoing: DJTrack, incoming: DJTrack, seed: UInt64, hold: Int = 0, singer: Singer? = nil, match: DJMatch? = nil, cover: Int = 0) {
        self.recipe = recipe
        self.drop = drop
        self.target = target
        self.beats = beats
        self.rampBeats = rampBeats
        self.exit = exit
        self.outgoing = outgoing
        self.incoming = incoming
        self.seed = seed
        self.hold = hold
        self.singer = singer
        self.cover = cover
        self.match = match
    }
}
