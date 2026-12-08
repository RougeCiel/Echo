import Foundation

/// How one track hands over to the next: gapless (queued right after it) or a
/// crossfade of 1 to 12 s with an equal-power curve. Pure logic.
public enum TransitionPolicy {
    /// The crossfade choices offered in the settings, in seconds; 0: gapless.
    public static let crossfadeChoices: [TimeInterval] = [0, 1, 2, 3, 5, 8, 12]

    public enum Plan: Equatable, Sendable {
        /// Nothing to do yet.
        case wait
        /// Queue the next item right after the current one (gapless).
        case enqueue
        /// Start the next track now, fading over `duration` seconds.
        case crossfade(duration: TimeInterval)
    }

    /// `remaining`: seconds left in the current track (nil: unknown).
    /// `nextReady`: the next track can start at once (its file is on disk).
    /// `alreadyHandled`: it is already queued or fading in.
    public static func plan(crossfade: TimeInterval, remaining: TimeInterval?, duration: TimeInterval,
                            nextReady: Bool, alreadyHandled: Bool) -> Plan {
        guard nextReady, !alreadyHandled else { return .wait }
        guard crossfade > 0 else { return .enqueue }
        guard let remaining else { return .wait }
        // Never more than half the track: a short track still plays.
        let fade = min(crossfade, max(0, duration / 2))
        guard fade > 0 else { return .enqueue }
        return remaining <= fade ? .crossfade(duration: max(0.1, remaining)) : .wait
    }

    /// Equal-power gains at `progress` (0…1) of a crossfade: the sum of their
    /// squares is 1, so the loudness holds through the fade.
    public static func gains(progress: Double) -> (outgoing: Float, incoming: Float) {
        let p = min(1, max(0, progress))
        return (Float(cos(p * .pi / 2)), Float(sin(p * .pi / 2)))
    }
}
