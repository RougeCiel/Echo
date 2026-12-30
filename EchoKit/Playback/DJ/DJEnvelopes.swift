import Accelerate
import AVFoundation

/// A whole file as energy per millisecond, band by band. The audio itself is
/// decoded, filtered and let go a few seconds at a time: six minutes held
/// whole would take over 100 MB.
struct DJEnvelopes {
    /// The file's own rate: nothing is resampled, so times stay exact at 48 kHz too.
    var sampleRate: Double
    /// Samples per envelope step, about 1 ms.
    var hop: Int
    /// The real end of the audio, in seconds.
    var duration: Double
    var peak: Float
    /// Mean power around each step: below 150 Hz, 150-600, 600-2000, 2000-6000, above.
    var bands: [[Float]]
    var full: [Float]
    /// 300-3400 Hz, where a voice is.
    var voice: [Float]
    /// The audio below 2 kHz, one sample in `decimation`: for the key and for comparing passages.
    var wave: [Float]

    static let decimation = 8

    /// Steps per second.
    var rate: Double { sampleRate / Double(hop) }
    var waveRate: Double { sampleRate / Double(Self.decimation) }
    var count: Int { full.count }

    /// Mean power of `x` between two times.
    func mean(_ x: [Float], from a: Double, to b: Double) -> Float {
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
        let unit = hop * decimation
        // The filters run both ways on each piece, with enough audio around
        // it for their start to have died out.
        let margin = unit * 8, body = unit * 512
        let low = DJLowPass(150, rate), voiceLow = DJLowPass(300, rate), body600 = DJLowPass(600, rate), to2k = DJLowPass(2000, rate),
            voiceHigh = DJLowPass(3400, rate), to6k = DJLowPass(6000, rate)
        var out = DJEnvelopes(sampleRate: rate, hop: hop, duration: 0, peak: 0, bands: Array(repeating: [], count: 5), full: [], voice: [],
                              wave: [])
        // At their final size at once: growing arrays would hold up to twice that.
        let expected = Int(min(source.announced, 3600) * rate) + 2 * body
        for i in out.bands.indices { out.bands[i].reserveCapacity(expected / hop) }
        out.full.reserveCapacity(expected / hop)
        out.voice.reserveCapacity(expected / hop)
        out.wave.reserveCapacity(expected / decimation)
        var held = [Float](repeating: 0, count: margin), total = 0, ended = false
        while true {
            try Task.checkCancellation()
            while !ended, held.count < margin + body + margin {
                let more = autoreleasepool { source.next() }
                if more.isEmpty { ended = true } else { held += more; total += more.count }
            }
            let left = held.count - margin
            guard left > 0 else { break }
            let steps = min(512 * decimation, (left + hop - 1) / hop)
            // Silence after the end.
            let x = held + [Float](repeating: 0, count: max(0, 2 * margin + body - held.count))
            let a = low.both(x), v0 = voiceLow.both(x), b = body600.both(x), c = to2k.both(x), v1 = voiceHigh.both(x), d = to6k.both(x)
            func add(_ x: [Float], _ half: Int, to e: inout [Float]) {
                let squared = vDSP.square(x), window = [Float](repeating: 1 / Float(2 * half), count: 2 * half)
                var y = [Float](repeating: 0, count: steps)
                squared.withUnsafeBufferPointer {
                    vDSP_desamp($0.baseAddress! + margin - half, vDSP_Stride(hop), window, &y, vDSP_Length(steps), vDSP_Length(2 * half))
                }
                e += y
            }
            // Longer windows where a wave is longer.
            let ms = Double(hop)
            add(a, Int(2.5 * ms), to: &out.bands[0])
            add(vDSP.subtract(b, a), Int(1.5 * ms), to: &out.bands[1])
            add(vDSP.subtract(c, b), hop, to: &out.bands[2])
            add(vDSP.subtract(d, c), hop, to: &out.bands[3])
            add(vDSP.subtract(x, d), hop, to: &out.bands[4])
            add(x, hop, to: &out.full)
            add(vDSP.subtract(v1, v0), 3 * hop, to: &out.voice)
            out.wave += stride(from: margin, to: margin + min(body, left), by: decimation).map { c[$0] }
            if ended, left <= body { break }
            held.removeFirst(body)
        }
        out.duration = Double(total) / rate
        out.peak = source.peak
        return total > 0 ? out : nil
    }
}

/// A file decoded to mono, piece by piece or around given times.
final class DJAudioSource {
    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer
    private(set) var peak: Float = 0
    let rate: Double
    /// What the file says it lasts, in seconds: at least what it holds.
    var announced: Double { Double(file.length) / rate }

    init?(_ url: URL) {
        guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate >= 8000,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1 << 16) else { return nil }
        self.file = file
        self.buffer = buffer
        rate = file.processingFormat.sampleRate
    }

    /// The next samples, none at the end. A file can announce more than it
    /// holds, and a read past its end loses the last piece.
    func next(_ most: Int = 1 << 16) -> [Float] {
        read(most) ? mono() : []
    }

    private func read(_ most: Int) -> Bool {
        let left = file.length - file.framePosition
        guard left > 0, (try? file.read(into: buffer, frameCount: AVAudioFrameCount(min(Int64(min(most, 1 << 16)), left)))) != nil else { return false }
        return buffer.frameLength > 0
    }

    /// `count` samples from `start` (silence outside of the file).
    func samples(from start: Int, count: Int) -> [Float] {
        // An MP3 decodes wrong for a few frames after a seek.
        let lead = min(max(0, start), 4608), first = max(0, start) - lead
        guard first < file.length else { return [Float](repeating: 0, count: count) }
        file.framePosition = AVAudioFramePosition(first)
        var got: [Float] = []
        let wanted = start + count - first
        while got.count < wanted {
            let more = next(wanted - got.count)
            if more.isEmpty { break }
            got += more
        }
        let before = [Float](repeating: 0, count: max(0, -start))
        var out = before + got.dropFirst(lead)
        out += [Float](repeating: 0, count: max(0, count - out.count))
        return Array(out.prefix(count))
    }

    private func mono() -> [Float] {
        let n = Int(buffer.frameLength), channels = Int(buffer.format.channelCount)
        guard n > 0, let data = buffer.floatChannelData else { return [] }
        var out = [Float](repeating: 0, count: n)
        for c in 0..<channels {
            var top: Float = 0
            vDSP_maxmgv(data[c], 1, &top, vDSP_Length(n))
            peak = max(peak, top)
            var share = 1 / Float(channels)
            out.withUnsafeMutableBufferPointer { vDSP_vsma(data[c], 1, &share, $0.baseAddress!, 1, $0.baseAddress!, 1, vDSP_Length(n)) }
        }
        return out
    }
}

/// Second-order low-pass run forwards then backwards, so that nothing is delayed.
struct DJLowPass {
    private let coefficients: [Double]

    init(_ cutoff: Double, _ rate: Double) {
        let w = 2 * .pi * min(cutoff, rate * 0.45) / rate, alpha = sin(w) / 2.0.squareRoot(), c = cos(w), a0 = 1 + alpha
        coefficients = [(1 - c) / 2 / a0, (1 - c) / a0, (1 - c) / 2 / a0, -2 * c / a0, (1 - alpha) / a0]
    }

    func both(_ x: [Float]) -> [Float] {
        guard x.count > 2, let setup = vDSP_biquad_CreateSetup(coefficients, 1) else { return x }
        defer { vDSP_biquad_DestroySetup(setup) }
        let n = vDSP_Length(x.count)
        var once = [Float](repeating: 0, count: x.count), twice = once
        var delay = [Float](repeating: 0, count: 4)
        vDSP_biquad(setup, &delay, x, 1, &once, 1, n)
        vDSP_vrvrs(&once, 1, n)
        delay = [Float](repeating: 0, count: 4)
        vDSP_biquad(setup, &delay, once, 1, &twice, 1, n)
        vDSP_vrvrs(&twice, 1, n)
        return twice
    }
}

/// Decibels of a power, never infinite (JSON has no word for it).
func djDecibels(_ power: Float) -> Float { 10 * log10(max(power, 1e-12)) }

extension [Float] {
    /// The value that `share` of the others are under.
    func djPercentile(_ share: Double) -> Float {
        guard !isEmpty else { return 0 }
        return vDSP.sort(copy: self)[Swift.min(count - 1, Int(Double(count) * share))]
    }
}

private extension vDSP {
    static func sort(copy x: [Float]) -> [Float] {
        var y = x
        vDSP.sort(&y, sortOrder: .ascending)
        return y
    }
}
