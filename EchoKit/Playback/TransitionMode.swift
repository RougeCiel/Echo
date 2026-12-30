import Foundation

/// How one track hands over to the next (Réglages › Lecture › Transitions).
/// Each falls back on the one before it when two tracks do not suit it.
public enum TransitionMode: String, CaseIterable, Codable, Sendable {
    /// The crossfade setting; 0 s: gapless.
    case fade
    /// Beatmatched overlap (`AutoMixPlanner`).
    case automix
    /// Rendered in advance, with loops, cuts and drops (`DJBridge`).
    case dj

    /// The tempos and beats of both tracks count.
    public var beatmatches: Bool { self != .fade }

    /// The mode stored in the settings; nil or unknown: what the switch it replaces said.
    public static func stored(_ raw: String?, oldAutomix: Bool) -> TransitionMode {
        raw.flatMap(Self.init(rawValue:)) ?? (oldAutomix ? .automix : .fade)
    }
}
