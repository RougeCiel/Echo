import Accelerate
import AVFoundation

/// A whole file as energy per millisecond, band by band. The audio itself is
/// decoded, filtered and let go a few seconds at a time, always in the same
/// buffers: six minutes held whole would take over 100 MB.
struct DJEnvelopes {
    /// The file's own rate: nothing is resampled, so times stay exact at 48 kHz too.
    var sampleRate: Double
    /// Samples per envelope step, about 1 ms.
    var hop: Int
    /// The real end of the audio, in seconds.
    var duration: Double
    var peak: Float
    /// Mean power around each step: below 150 Hz, 150-600, 600-2000, 2000-6000, above.
    var bands: [DJSamples]
    var full: DJSamples
    /// 300-3400 Hz, where a voice is.
    var voice: DJSamples
    /// The audio below 2 kHz, one sample in `decimation`: for the key and for comparing passages.
    var wave: DJSamples
    /// Power above 600 Hz of each run of `clickHop` samples, a quarter of a millisecond: where a kick opens.
    var click: DJSamples
    var clickHop: Int

    static let decimation = 8

    /// Steps per second.
    var rate: Double { sampleRate / Double(hop) }
    var waveRate: Double { sampleRate / Double(Self.decimation) }
    var clickRate: Double { sampleRate / Double(clickHop) }
    var count: Int { full.count }

    /// Mean power of `x` between two times.
    func mean(_ x: DJSamples, from a: Double, to b: Double) -> Float {
        let i = max(0, min(x.count, Int(a * rate))), j = max(i, min(x.count, Int(b * rate)))
        guard j > i else { return 0 }
        var m: Float = 0
        x.withUnsafeBufferPointer { vDSP_meanv($0.baseAddress! + i, 1, &m, vDSP_Length(j - i)) }
        return m
    }

    /// Reads and filters the file. Nil when it cannot be read; throws only when cancelled.
    static func read(_ url: URL) throws -> DJEnvelopes? {
        guard let source = DJAudioSource(url) else { return nil }
        let rate = source.rate, hop = max(8, Int((rate / 1000).rounded()))
        let clickHop = hop % 4 == 0 ? hop / 4 : hop % 2 == 0 ? hop / 2 : hop
        let unit = hop * decimation
        // The filters run both ways on each piece, with enough audio around
        // it for their start to have died out.
        let margin = unit * 8, body = unit * 512, size = margin + body + margin
        let filters = [150.0, 300, 600, 2000, 3400, 6000].map { DJLowPass($0, rate) }
        // At their final size at once: growing would hold up to twice that.
        let expected = Int(min(source.announced, 3600) * rate) + 2 * body
        func room(_ hop: Int) -> DJSamples {
            var x = DJSamples()
            x.reserve(expected / hop)
            return x
        }
        var out = DJEnvelopes(sampleRate: rate, hop: hop, duration: 0, peak: 0, bands: (0..<5).map { _ in room(hop) }, full: room(hop),
                              voice: room(hop), wave: room(decimation), click: room(clickHop), clickHop: clickHop)
        // The piece, silence before the start and after the end, then what the filters leave of it.
        var held = DJSamples(zeros: size + DJAudioSource.chunk), have = margin, total = 0, ended = false
        var under = filters.map { _ in DJSamples(zeros: size) }, scratch = DJSamples(zeros: size), steps = DJSamples(zeros: body / clickHop)
        while true {
            try Task.checkCancellation()
            while !ended, have < size {
                let more = autoreleasepool { held.withUnsafeMutableBufferPointer { source.next(into: $0.baseAddress! + have) } }
                if more == 0 { ended = true }
                have += more
                total += more
            }
            let left = have - margin
            guard left > 0 else { break }
            held.withUnsafeMutableBufferPointer { if have < size { vDSP_vclr($0.baseAddress! + have, 1, vDSP_Length(size - have)) } }
            for i in filters.indices {
                under[i].withUnsafeMutableBufferPointer { y in
                    held.withUnsafeBufferPointer { y.baseAddress!.update(from: $0.baseAddress!, count: size) }
                    filters[i].both(y.baseAddress!, size)
                }
            }
            let kept = min(body, left), count = (kept + hop - 1) / hop
            /// The mean power of `a - b` every `every` samples, over `half` on each side.
            func add(_ a: DJSamples, less b: DJSamples?, _ half: Int, to e: inout DJSamples) {
                scratch.withUnsafeMutableBufferPointer { y in
                    a.withUnsafeBufferPointer { a in
                        if let b {
                            b.withUnsafeBufferPointer { vDSP_vsub($0.baseAddress!, 1, a.baseAddress!, 1, y.baseAddress!, 1, vDSP_Length(size)) }
                            vDSP_vsq(y.baseAddress!, 1, y.baseAddress!, 1, vDSP_Length(size))
                        } else {
                            vDSP_vsq(a.baseAddress!, 1, y.baseAddress!, 1, vDSP_Length(size))
                        }
                    }
                    let window = [Float](repeating: 1 / Float(2 * half), count: 2 * half)
                    steps.withUnsafeMutableBufferPointer {
                        vDSP_desamp(y.baseAddress! + margin - half, vDSP_Stride(hop), window, $0.baseAddress!, vDSP_Length(count), vDSP_Length(2 * half))
                        e.append(UnsafeBufferPointer(rebasing: $0[..<count]))
                    }
                }
            }
            // Longer windows where a wave is longer.
            let ms = Double(hop)
            add(under[0], less: nil, Int(2.5 * ms), to: &out.bands[0])
            add(under[2], less: under[0], Int(1.5 * ms), to: &out.bands[1])
            add(under[3], less: under[2], hop, to: &out.bands[2])
            add(under[5], less: under[3], hop, to: &out.bands[3])
            add(held, less: under[5], hop, to: &out.bands[4])
            add(held, less: nil, hop, to: &out.full)
            add(under[4], less: under[1], 3 * hop, to: &out.voice)
            scratch.withUnsafeMutableBufferPointer { y in
                let runs = kept / clickHop, window = [Float](repeating: 1 / Float(clickHop), count: clickHop)
                held.withUnsafeBufferPointer { x in
                    under[2].withUnsafeBufferPointer { vDSP_vsub($0.baseAddress!, 1, x.baseAddress!, 1, y.baseAddress!, 1, vDSP_Length(size)) }
                }
                vDSP_vsq(y.baseAddress!, 1, y.baseAddress!, 1, vDSP_Length(size))
                steps.withUnsafeMutableBufferPointer {
                    vDSP_desamp(y.baseAddress! + margin, vDSP_Stride(clickHop), window, $0.baseAddress!, vDSP_Length(runs), vDSP_Length(clickHop))
                    out.click.append(UnsafeBufferPointer(rebasing: $0[..<runs]))
                }
                let waves = (kept + decimation - 1) / decimation
                under[3].withUnsafeBufferPointer { x in for i in 0..<waves { y[i] = x[margin + i * decimation] } }
                out.wave.append(UnsafeBufferPointer(rebasing: y[..<waves]))
            }
            if ended, left <= body { break }
            held.withUnsafeMutableBufferPointer { _ = memmove($0.baseAddress!, $0.baseAddress! + body, (have - body) * MemoryLayout<Float>.stride) }
            have -= body
        }
        out.duration = Double(total) / rate
        out.peak = source.peak
        return total > 0 ? out : nil
    }
}

/// A file decoded to mono, piece by piece.
final class DJAudioSource {
    static let chunk = 1 << 16
    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer
    private(set) var peak: Float = 0
    let rate: Double
    /// What the file says it lasts, in seconds: at least what it holds.
    var announced: Double { Double(file.length) / rate }

    init?(_ url: URL) {
        guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate >= 8000,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(Self.chunk)) else { return nil }
        self.file = file
        self.buffer = buffer
        rate = file.processingFormat.sampleRate
    }

    /// Writes the next samples, `chunk` at most, and says how many: 0 at the
    /// end. A file can announce more than it holds, and a read past its end
    /// loses the last piece.
    func next(into out: UnsafeMutablePointer<Float>) -> Int {
        let left = file.length - file.framePosition
        guard left > 0, (try? file.read(into: buffer, frameCount: AVAudioFrameCount(min(Int64(Self.chunk), left)))) != nil else { return 0 }
        let n = Int(buffer.frameLength), channels = Int(buffer.format.channelCount)
        guard n > 0, let data = buffer.floatChannelData else { return 0 }
        vDSP_vclr(out, 1, vDSP_Length(n))
        for c in 0..<channels {
            var top: Float = 0, share = 1 / Float(channels)
            vDSP_maxmgv(data[c], 1, &top, vDSP_Length(n))
            peak = max(peak, top)
            vDSP_vsma(data[c], 1, &share, out, 1, out, 1, vDSP_Length(n))
        }
        return n
    }
}

/// Second-order low-pass run forwards then backwards, so that nothing is delayed.
struct DJLowPass {
    private let coefficients: [Double]

    init(_ cutoff: Double, _ rate: Double) {
        let w = 2 * .pi * min(cutoff, rate * 0.45) / rate, alpha = sin(w) / 2.0.squareRoot(), c = cos(w), a0 = 1 + alpha
        coefficients = [(1 - c) / 2 / a0, (1 - c) / a0, (1 - c) / 2 / a0, -2 * c / a0, (1 - alpha) / a0]
    }

    /// In place.
    func both(_ x: UnsafeMutablePointer<Float>, _ count: Int) {
        guard count > 2, let setup = vDSP_biquad_CreateSetup(coefficients, 1) else { return }
        defer { vDSP_biquad_DestroySetup(setup) }
        for _ in 0..<2 {
            var delay = [Float](repeating: 0, count: 4)
            vDSP_biquad(setup, &delay, x, 1, x, 1, vDSP_Length(count))
            vDSP_vrvrs(x, 1, vDSP_Length(count))
        }
    }
}

/// Decibels of a power, never infinite (JSON has no word for it).
func djDecibels(_ power: Float) -> Float { 10 * log10(max(power, 1e-12)) }

extension AccelerateBuffer where Element == Float {
    /// The value that `share` of the others are under.
    func djPercentile(_ share: Double) -> Float {
        guard count > 0 else { return 0 }
        var sorted = DJSamples(self)
        sorted.withUnsafeMutableBufferPointer { vDSP_vsort($0.baseAddress!, vDSP_Length($0.count), 1) }
        return sorted[Swift.min(count - 1, Int(Double(count) * share))]
    }
}
