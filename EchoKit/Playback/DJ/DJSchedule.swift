import Foundation

/// When each step of a DJ transition happens, and which tracks may have one.
/// Pure logic, in seconds of the outgoing file.
public enum DJSchedule {
    /// Seconds left at which a transition not rendered is given up. AutoMix
    /// analyses the last two minutes: it keeps its whole window. When less was
    /// left from the start (a short track, or one entered on its drop), DJ has
    /// `chance` seconds, and AutoMix never less than `shortest`.
    public static func answerBy(from remaining: Double) -> Double { min(window, max(shortest, remaining - chance)) }
    public static let window: Double = 125
    public static let chance: Double = 40
    public static let shortest: Double = 60
    /// The render starts this long before the exit: earlier, a skip or a queue
    /// edit would waste it.
    public static let renderLead: Double = 75
    /// …or this long before AutoMix's turn, for an exit near the end.
    public static let renderMargin: Double = 40
    /// Not rendered this close to the exit: given up.
    public static let giveUpLead: Double = 8
    /// The second player is prepared this long before the exit.
    public static let armLead: Double = 6
    /// Its audio tap works ahead of the sound: a tenth of a second on a
    /// speaker, more on some outputs. The outgoing sound is told where to end
    /// this long before the tap gets there.
    public static let tapMargin: Double = 1
    /// Further ahead, no transition: too much would be prepared for nothing.
    public static let longestTapLead: Double = 10
    /// The same, for a tap `tapLead` ahead.
    public static func armLead(tapLead: Double) -> Double { max(armLead, tapLead + tapMargin + 3) }
    public static func startLead(tapLead: Double) -> Double { max(startLead, tapLead + tapMargin) }
    /// Too late to prepare it (a pause, a seek): it takes up to a second, and
    /// a start scheduled less than `scheduleLead` ahead may lose its first samples.
    public static let armLatest: Double = 3
    public static let scheduleLead: Double = 1.5
    /// …so it is scheduled this long before the exit: the output's clock drifts
    /// from the host's, by a tenth of a millisecond in five seconds.
    public static let startLead: Double = 2.5
    /// No exit sooner than this after the plan is asked for.
    public static let planLead: Double = 20
    /// Left before AutoMix's turn, at the least, to plan a second time after a missed exit.
    public static let planAgain: Double = 15
    /// Shorter ones are excerpts, longer ones would take over 100 MB once rendered.
    public static let lengths: ClosedRange<Double> = 90...600
    /// Above it, analysis and render hold over 300 MB: iOS may close the app in the background.
    public static let highestRate: Double = 96_000

    public enum Stage: Equatable, Sendable {
        case planning
        case planned(exit: Double)
        case rendering(exit: Double)
        case ready(exit: Double)
    }

    public enum Step: Equatable, Sendable {
        case wait, render, arm
        /// The exit has gone by: another may be planned.
        case missed
        /// AutoMix's turn.
        case giveUp
    }

    /// What to do at `now`, with `remaining` seconds left.
    public static func step(_ stage: Stage, now: Double, remaining: Double, answerBy: Double = window, armLead: Double = armLead) -> Step {
        switch stage {
        case .planning:
            return remaining <= answerBy ? .giveUp : .wait
        case .planned(let exit):
            if now >= exit - giveUpLead { return .missed }
            if remaining <= answerBy { return .giveUp }
            let end = now + remaining
            return now >= min(exit - renderLead, end - answerBy - renderMargin) ? .render : .wait
        case .rendering(let exit):
            if now >= exit - giveUpLead { return .missed }
            return remaining <= answerBy ? .giveUp : .wait
        case .ready(let exit):
            if now > exit - armLatest { return .missed }
            return now >= exit - armLead ? .arm : .wait
        }
    }

    /// When the render of a plan that leaves at `exit` is given up by `step`.
    public static func renderEnd(exit: Double, now: Double, remaining: Double, answerBy: Double) -> Double {
        min(exit - giveUpLead, now + remaining - answerBy)
    }

    /// The soonest exit of what may stand in for that plan, its render starting now. On time, it does not depend on
    /// which moment of that second it is: the same two tracks have the same stand-ins. Late, one may still leave where that plan does.
    public static func soonestStandIn(exit: Double, now: Double, remaining: Double, answerBy: Double) -> Double {
        let due = min(exit - renderLead, now + remaining - answerBy - renderMargin)
        return min(exit, (now < due + 2 ? due + 2 : now) + planLead)
    }

    /// Why these two tracks have no DJ transition, known before any analysis; nil: they may.
    /// `duration`: 0 when unknown (the analysis tells).
    public static func refusal(outgoing: Track, outgoingFile: URL, outgoingDuration: Double,
                               incoming: Track, incomingFile: URL) -> String? {
        if outgoing.isDJSet || incoming.isDJSet { return "a DJ set" }
        // Streamed, it needs its complete file, to be analysed and mixed.
        guard outgoingFile.isFileURL else { return "the current track's file is not complete" }
        guard incomingFile.isFileURL else { return "the next track is streamed" }
        for duration in [outgoingDuration, incoming.duration] where duration > 0 && !lengths.contains(duration) {
            return "a track of \(Int(duration)) s"
        }
        return nil
    }

    /// Bytes a transition may take: the rest of the incoming track and the
    /// bridge (`DJPlan.longestBridge`), 16-bit stereo, at the incoming's sample rate.
    public static func bytes(incomingDuration: Double, bridge: Double = 60, sampleRate: Double) -> Int64 {
        Int64((incomingDuration + max(60, bridge)) * sampleRate * 4)
    }
    /// Free space left to the system on top of it.
    public static let spareBytes: Int64 = 200 << 20

    /// The same two tracks always mix the same way.
    public static func seed(outgoing: String, incoming: String) -> UInt64 {
        // FNV-1a: `hashValue` changes at each launch.
        "\(outgoing)>\(incoming)".utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
    }
}
