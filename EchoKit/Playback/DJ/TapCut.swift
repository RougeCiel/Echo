import Foundation

/// The end of an item's sound at a DJ hand-over, in its tap's times
/// (`TapClock`): a straight line to silence, while the same audio fades in on
/// the next item.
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

/// The level a track inherits from the one before it, given back so slowly
/// that it is not heard: without it, a track following one AutoMix DJ turned
/// down would come in louder by as much.
public struct TapGlide: Equatable, Sendable {
    public var decibels: Float
    /// Held up to this time of the item, then on its way to 0 dB.
    public var from: Double
    /// Seconds per decibel.
    public static let pace: Double = 10

    /// nil when there is nothing to give back.
    public init?(decibels: Float, from: Double) {
        guard decibels != 0 else { return nil }
        self.decibels = decibels
        self.from = from
    }

    /// Linear. Once per buffer is enough: a hundredth of a decibel at a time.
    public func gain(at time: Double) -> Float {
        let left = 1 - max(0, time - from) / (Double(abs(decibels)) * Self.pace)
        return left <= 0 ? 1 : Float(pow(10, Double(decibels) * left / 20))
    }
}

/// An item's time as its tap counts it. The time a tap is told wanders by
/// up to 11 ms from one buffer to the next, while its samples follow each
/// other exactly: they are counted, from the last jump (a seek, a new output).
public struct TapClock: Sendable {
    /// Further than this from what was expected is a jump, not the wandering.
    static let jump = 0.03

    /// The time told where the count began.
    private var anchor = 0.0
    /// How many times it has begun again: a time taken before the last one is void.
    public private(set) var jumps = 0
    private var count = 0

    public init() {}

    /// The time of a buffer told to be at `told` (NaN: unknown, it follows the last one).
    public mutating func start(told: Double, rate: Double) -> Double {
        let expected = anchor + Double(count) / rate
        guard told.isFinite, abs(told - expected) > Self.jump else { return expected }
        anchor = told
        count = 0
        jumps += 1
        return told
    }

    /// After the buffer: its samples are counted.
    public mutating func advance(_ frames: Int) { count += frames }
}
