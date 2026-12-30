import Foundation

/// The end of an item's sound at a DJ hand-over, in the item's time: a
/// straight line to silence, while the same audio fades in on the next item.
public struct TapCut: Equatable, Sendable {
    public var at: Double
    public var length: Double

    public init(at: Double, length: Double = DJBridge.handover) {
        self.at = at
        self.length = length
    }

    /// 1 before, 0 after. Runs on the render thread.
    @inlinable
    public func gain(at time: Double) -> Float { Float(min(1, max(0, 1 - (time - at) / length))) }
}
