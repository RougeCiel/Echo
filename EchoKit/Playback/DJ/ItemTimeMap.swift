import Foundation

/// What the player shows against what its item plays: an AutoMix item runs
/// off its file's time during its tempo curve, a DJ item holds two tracks.
public enum ItemTimeMap: Equatable, Sendable {
    /// An AutoMix composition.
    case curve(TempoCurve)
    /// A DJ item before its drop: the outgoing track is still the one shown,
    /// its time standing still during loops.
    case leaving(DJBridge)
    /// The same item from its drop on: the incoming track, at a constant distance.
    case entered(DJBridge)

    /// The shown file's time at `seconds` of the item.
    public func fileTime(forItem seconds: Double) -> Double {
        switch self {
        case .curve(let curve): return curve.fileTime(forItem: seconds)
        case .leaving(let bridge): return bridge.outgoingTime(atItem: seconds)
        // Never before the drop: a clock read just before a jump to it.
        case .entered(let bridge): return max(seconds, bridge.drop) + bridge.shift
        }
    }

    /// How fast the shown file's time runs at `seconds` of the item, for what
    /// extrapolates it (the lock screen): 0 in a loop.
    public func rate(atItem seconds: Double) -> Double {
        guard case .leaving(let bridge) = self else { return 1 }
        let points = bridge.outgoingTimes
        guard let next = points.firstIndex(where: { $0.item > seconds }) else { return 0 }
        guard next > 0 else { return 1 }
        let a = points[next - 1], b = points[next]
        return max(0, (b.file - a.file) / max(1e-9, b.item - a.item))
    }

    /// The item's time at `seconds` of the shown file. Not for a file time
    /// before `reopensBefore`, which the item does not hold.
    public func itemTime(forFile seconds: Double) -> Double {
        switch self {
        case .curve(let curve): return curve.itemTime(forFile: seconds)
        case .leaving(let bridge): return seconds - bridge.exit
        case .entered(let bridge): return seconds - bridge.shift
        }
    }

    /// A seek before this file time opens the file itself again: the item has
    /// it stretched, mixed with another track, or not at all.
    public var reopensBefore: Double? {
        switch self {
        case .curve(let curve): return curve.end
        case .leaving: return .infinity
        case .entered(let bridge): return bridge.drop + bridge.shift
        }
    }

    /// From this file time on the item plays the file as it is: the next
    /// transition may be worked out.
    public var settles: Double? {
        switch self {
        case .curve(let curve): return curve.end
        case .leaving: return .infinity
        case .entered(let bridge): return bridge.verbatim + bridge.shift
        }
    }

    /// The incoming track has not taken over yet.
    public var isLeaving: Bool { if case .leaving = self { return true } else { return false } }
}
