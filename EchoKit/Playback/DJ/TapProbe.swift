import Accelerate
import AVFoundation
import os

/// Finds how far an audio tap's times are from the sound in its buffers. A
/// tap placed after the time-pitch algorithm is told the time that enters it,
/// not the one that leaves: 93 ms apart with the spectral one on macOS 27, 1
/// to 11 ms the other way with the default one. Enough to hear both tracks
/// double at a hand-over. The gap is undocumented, so it is measured, a few
/// samples from the tap found again in the file.
public final class TapProbe: @unchecked Sendable {
    /// Samples compared: about 90 ms.
    public static let length = 4096
    /// Searched this far, in seconds: a buffer's sound is later than its time says.
    static let range: ClosedRange<Double> = -0.05...0.25

    /// `writing`: a tap has it, any other passes by.
    private enum State { case idle, wanted, writing, filled }
    private let state = OSAllocatedUnfairLock<State>(initialState: .idle)
    /// These belong to the tap that made it `writing`, then to `take` once `filled`.
    private let samples = UnsafeMutablePointer<Float>.allocate(capacity: TapProbe.length)
    private var count = 0
    private var start = 0.0
    private var rate = 0.0
    private var clock = TapClock()

    public struct Sample: Sendable {
        public var samples: [Float]
        public var time: Double
        public var rate: Double
        /// The clock `time` is on.
        public var clock: TapClock
    }

    public init() {}
    deinit { samples.deallocate() }

    public func ask() {
        state.withLock { if $0 == .idle || $0 == .filled { count = 0; $0 = .wanted } }
    }

    /// From the tap: untouched samples of its first channel, and their time on `clock`.
    public func feed(_ buffer: UnsafePointer<Float>, frames: Int, time: Double, rate: Double, clock: TapClock) {
        // Two items may share these controls for a moment, each with its render thread.
        guard frames > 0, state.withLock({
            guard $0 == .wanted else { return false }
            $0 = .writing
            return true
        }) else { return }
        // A jump (a seek): from the start again.
        if count > 0, clock.jumps != self.clock.jumps { count = 0 }
        if count == 0 { start = time; self.rate = rate; self.clock = clock }
        let n = min(frames, Self.length - count)
        (samples + count).update(from: buffer, count: n)
        count += n
        let filled = count == Self.length
        state.withLock { $0 = filled ? .filled : .wanted }
    }

    /// The samples asked for, once there.
    public func take() -> Sample? {
        guard state.withLock({ $0 == .filled }) else { return nil }
        defer { state.withLock { $0 = .idle } }
        return Sample(samples: Array(UnsafeBufferPointer(start: samples, count: Self.length)), time: start, rate: rate, clock: clock)
    }

    /// How much later than their time says `samples` are in `file`, in
    /// seconds. nil: too quiet, not found, or found at several places (a held
    /// note). `likeness`: 1 for the very same samples; a stream played against
    /// its complete file must be that close, or it is another version of it.
    public static func offset(of samples: [Float], time: Double, rate: Double, in url: URL, likeness: Double = 0.98) -> Double? {
        guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate == rate else { return nil }
        let first = Int((time * rate).rounded()) + Int(range.lowerBound * rate)
        let lags = Int((range.upperBound - range.lowerBound) * rate)
        // An MP3 decoder needs a few frames before its samples are right.
        let warmUp = min(max(0, first), 4608)
        guard first >= 0, first + lags + samples.count <= file.length,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(warmUp + lags + samples.count)) else { return nil }
        file.framePosition = AVAudioFramePosition(first - warmUp)
        // A read may stop short of what it is asked.
        guard (try? file.read(into: buffer)) != nil, Int(buffer.frameLength) == warmUp + lags + samples.count,
              let data = buffer.floatChannelData?[0] else { return nil }
        let reference = Array(UnsafeBufferPointer(start: data + warmUp, count: lags + samples.count))
        guard let lag = lag(of: samples, in: reference, apart: Int(0.002 * rate), likeness: likeness) else { return nil }
        return Double(first + lag) / rate - time
    }

    /// Whether an item opened without precise timing (streamed, or opened in
    /// another mode) still plays its file where its clock says after a seek:
    /// with a table of its samples (MP4) it does; a FLAC or an MP3 lands on a
    /// packet nearby. Never moved, it always does.
    public static func seeksExactly(_ file: URL) -> Bool { ["m4a", "mp4"].contains(file.pathExtension.lowercased()) }

    /// …and whether what `offset` found says so too: `late` is in the range its
    /// algorithm has when all is right. A packet beside is over 20 ms away.
    public static func holds(late: Double, rate: Double, spectral: Bool) -> Bool {
        spectral ? abs(late - Double(length) / rate) < 0.001 : (-0.014...0.001).contains(late)
    }

    /// Where `samples` are in `reference`; nil unless at one place only.
    static func lag(of samples: [Float], in reference: [Float], apart: Int, likeness least: Double = 0.98) -> Int? {
        let n = samples.count, lags = reference.count - n
        var own: Float = 0
        vDSP_svesq(samples, 1, &own, vDSP_Length(n))
        guard lags > 0, own / Float(n) > 1e-6 else { return nil }
        var products = [Float](repeating: 0, count: lags)
        vDSP_conv(reference, 1, samples, 1, &products, 1, vDSP_Length(lags), vDSP_Length(n))
        // Level left aside, so that a loud passage does not win over the right one.
        var energy = reference.prefix(n).reduce(0.0) { $0 + Double($1) * Double($1) }
        var likeness = [Double](repeating: 0, count: lags)
        for i in 0..<lags {
            likeness[i] = Double(products[i]) / (Double(own) * max(energy, 1e-9)).squareRoot()
            energy += Double(reference[i + n]) * Double(reference[i + n]) - Double(reference[i]) * Double(reference[i])
        }
        guard let best = likeness.indices.max(by: { likeness[$0] < likeness[$1] }), likeness[best] > least else { return nil }
        let elsewhere = likeness.indices.contains { abs($0 - best) > apart && likeness[$0] > likeness[best] - 0.005 }
        return elsewhere ? nil : best
    }
}
