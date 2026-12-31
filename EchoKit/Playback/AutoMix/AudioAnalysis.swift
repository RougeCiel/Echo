import Accelerate
import Foundation

/// What AutoMix knows of one end of a track (the last two minutes of the
/// outgoing one, the first two of the incoming one): loudness, bass, onsets,
/// beat grid with its downbeats, and how much voice-band tonal energy each
/// moment has (a stand-in for vocals, without stem separation).
public struct AudioAnalysis: Equatable, Sendable {
    /// Seconds per frame.
    public var hop: Double
    /// Where the analysed window starts in the track, in seconds.
    public var start: Double
    /// Per frame: RMS in dB (full scale), onset strength, low-band (kick) onset, voice score 0…1.
    public var loudness: [Float]
    public var onset: [Float]
    public var lowOnset: [Float]
    public var voice: [Float]
    /// Per frame: energy below 130 Hz (kick and bassline), dB. An intro or a
    /// breakdown has little; a drop has it all.
    public var bass: [Float] = []
    /// How much each note (C…B) stands out, for the key (`TrackKey`); read from a file only.
    public var notes: [Double] = []
    /// The tempo, nil when no steady pulse was found.
    public var bpm: Double?
    /// 0…1: how clearly the pulse stands out.
    public var confidence: Double
    /// Beat times in the track, in seconds.
    public var beats: [Double]
    /// Index in `beats` of the first downbeat (0…3).
    public var downbeatPhase: Int

    public var end: Double { start + Double(loudness.count) * hop }
    public var beatPeriod: Double? { bpm.map { 60 / $0 } }
    /// Beat times that start a bar.
    public var downbeats: [Double] { stride(from: downbeatPhase, to: beats.count, by: 4).map { beats[$0] } }

    public func frame(at time: Double) -> Int { Int(((time - start) / hop).rounded(.down)) }
    /// The track time a frame stands for (the middle of its window).
    public func time(ofFrame i: Int) -> Double { start + Double(i) * hop + 0.5 * Double(AudioAnalyzer.fftSize) / AudioAnalyzer.sampleRate }

    /// Mean level of dB `values` between two track times, by power (a
    /// sparse beat's silent gaps do not drag it down the way a mean of dB
    /// would).
    public func powerMean(_ values: [Float], from a: Double, to b: Double) -> Float {
        let i = max(0, frame(at: a)), j = min(values.count, frame(at: b))
        guard j > i else { return -120 }
        var sum: Double = 0
        for v in values[i..<j] { sum += pow(10, Double(v) / 10) }
        return Float(10 * log10(max(sum / Double(j - i), 1e-12)))
    }

    /// Mean of `values` between two track times.
    public func mean(_ values: [Float], from a: Double, to b: Double) -> Float {
        let i = max(0, frame(at: a)), j = min(values.count, frame(at: b))
        guard j > i else { return 0 }
        var m: Float = 0
        vDSP_meanv(Array(values[i..<j]), 1, &m, vDSP_Length(j - i))
        return m
    }
}

public enum AudioAnalyzer {
    public static let sampleRate: Double = 22050
    static let fftSize = 1024
    static let hopSize = 512

    /// `samples`: mono at `sampleRate`, starting `start` seconds into the track.
    public static func analyze(_ samples: [Float], start: Double = 0) -> AudioAnalysis {
        let n = fftSize, hop = hopSize
        let frames = samples.count >= n ? (samples.count - n) / hop + 1 : 0
        var loudness = [Float](repeating: -120, count: frames)
        var onset = [Float](repeating: 0, count: frames)
        var low = [Float](repeating: 0, count: frames)
        var voice = [Float](repeating: 0, count: frames)
        var bass = [Float](repeating: -120, count: frames)
        let seconds = Double(hop) / sampleRate
        guard frames > 2, let setup = vDSP_create_fftsetup(vDSP_Length(log2(Double(n))), FFTRadix(kFFTRadix2)) else {
            return AudioAnalysis(hop: seconds, start: start, loudness: loudness, onset: onset, lowOnset: low, voice: voice,
                                 bass: bass, bpm: nil, confidence: 0, beats: [], downbeatPhase: 0)
        }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        let bins = n / 2
        let binHz = sampleRate / Double(n)
        let lowTop = Int(150 / binHz), lowBass = max(1, Int(130 / binHz)), voiceLow = Int(300 / binHz), voiceHigh = Int(3400 / binHz)
        var previous = [Float](repeating: 0, count: bins)
        var frame = [Float](repeating: 0, count: n)
        var real = [Float](repeating: 0, count: bins), imag = [Float](repeating: 0, count: bins)
        var power = [Float](repeating: 0, count: bins)
        var logMag = [Float](repeating: 0, count: bins)

        samples.withUnsafeBufferPointer { input in
            for f in 0..<frames {
                let base = input.baseAddress! + f * hop
                vDSP_vmul(base, 1, window, 1, &frame, 1, vDSP_Length(n))
                var ms: Float = 0
                vDSP_measqv(base, 1, &ms, vDSP_Length(n))
                loudness[f] = 10 * log10(max(ms, 1e-12))
                real.withUnsafeMutableBufferPointer { re in
                    imag.withUnsafeMutableBufferPointer { im in
                        var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                        frame.withUnsafeBufferPointer { fp in
                            fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: bins) {
                                vDSP_ctoz($0, 2, &split, 1, vDSP_Length(bins))
                            }
                        }
                        vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2(Double(n))), FFTDirection(FFT_FORWARD))
                        im[0] = 0 // Nyquist packed there.
                        vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(bins))
                    }
                }
                var lowPower: Float = 0
                for b in 1...lowBass { lowPower += power[b] }
                bass[f] = 10 * log10(max(lowPower / Float(n * n), 1e-12))
                var flux: Float = 0, lowFlux: Float = 0
                for b in 1..<bins {
                    let m = log(1 + 10 * sqrt(power[b]) / Float(n))
                    logMag[b] = m
                    let d = m - previous[b]
                    if d > 0 {
                        flux += d
                        if b <= lowTop { lowFlux += d }
                    }
                }
                swap(&previous, &logMag)
                onset[f] = flux
                low[f] = lowFlux
                // Voice band: its share of the energy, times how tonal it is
                // (1 - spectral flatness): drums are flat, voices are not.
                var bandSum: Float = 0, logSum: Float = 0, total: Float = 0
                vDSP_sve(power, 1, &total, vDSP_Length(bins))
                for b in voiceLow...voiceHigh {
                    bandSum += power[b]
                    logSum += log(power[b] + 1e-12)
                }
                let count = Float(voiceHigh - voiceLow + 1)
                let flatness = exp(logSum / count) / max(bandSum / count, 1e-12)
                voice[f] = total > 1e-9 ? min(1, (bandSum / total) * (1 - min(1, flatness))) : 0
            }
        }
        onset[0] = 0
        low[0] = 0
        let g = beatGrid(onset: onset, low: low, hop: seconds, start: start)
        return AudioAnalysis(hop: seconds, start: start, loudness: loudness, onset: onset, lowOnset: low, voice: voice,
                             bass: bass, bpm: g.bpm, confidence: g.confidence, beats: g.beats, downbeatPhase: g.phase)
    }

    /// The same window's beat grid found again near `bpm` (the tempo of the
    /// track's middle), from its stored onsets: no decoding. A kick-less
    /// intro read at 2/3 of the tempo, say, is laid on the right grid, which
    /// the drop's kicks later in the window pin down.
    public static func regrid(_ a: AudioAnalysis, near bpm: Double) -> AudioAnalysis {
        let g = beatGrid(onset: a.onset, low: a.lowOnset, hop: a.hop, start: a.start, near: bpm)
        var b = a
        (b.bpm, b.confidence, b.beats, b.downbeatPhase) = (g.bpm, g.confidence, g.beats, g.phase)
        return b
    }

    /// Tempo, confidence, beats (track times) and the first downbeat's index,
    /// from the onset envelopes; near `hint` when given.
    static func beatGrid(onset: [Float], low: [Float], hop seconds: Double, start: Double, near hint: Double? = nil)
        -> (bpm: Double?, confidence: Double, beats: [Double], phase: Int) {
        // The pulse: all onsets, the kick's weighed more (hi-hats between
        // beats would otherwise pull the grid onto the off-beats).
        let pulse = zip(normalized(onset), normalized(low)).map { $0 + 1.5 * $1 }
        let (estimate, confidence) = tempo(pulse, hop: seconds, near: hint)
        var beats: [Double] = []
        var phase = 0
        // A frame's onset belongs to the middle of its window.
        let center = Double(fftSize / 2) / sampleRate
        var bpm = estimate
        if let rough = estimate {
            // Period and phase together, ±3 % around the estimate: a small
            // tempo error would otherwise slide the grid off over a minute.
            let (period, first) = grid(pulse, period: 60 / rough / seconds)
            bpm = 60 / (period * seconds)
            var t = first
            while t < Double(onset.count) {
                beats.append(start + t * seconds + center)
                t += period
            }
            phase = downbeat(low, beats: beats.map { ($0 - center - start) / seconds })
        }
        return (bpm, confidence, beats, phase)
    }

    /// The window's tempo, a beat read at two thirds of its speed put right.
    /// Syncopated kicks make techno at 155 read as 103 (one window in
    /// fifteen, on 250 real tracks): when the kick falls about as often on
    /// the faster beat, that is the one. For what is said of a track;
    /// AutoMix keeps its own reading.
    public static func dancedTempo(_ a: AudioAnalysis) -> Double? {
        guard let bpm = a.bpm, (99...112).contains(bpm) else { return a.bpm }
        let low = normalized(a.lowOnset)
        let pulse = zip(normalized(a.onset), low).map { $0 + 1.5 * $1 }
        let sorted = low.sorted()
        let floor = max(0.08, sorted[sorted.count * 9 / 10] / 2)
        // The share of the beats at `tempo` that a kick falls on.
        func kicked(_ tempo: Double) -> (share: Double, bpm: Double) {
            let (period, first) = grid(pulse, period: 60 / tempo / a.hop)
            var hits = 0.0, beats = 0.0, t = first
            while t < Double(low.count) {
                let i = Int(t.rounded())
                if (max(0, i - 1)...min(low.count - 1, i + 1)).contains(where: { low[$0] > floor }) { hits += 1 }
                beats += 1
                t += period
            }
            return (beats > 0 ? hits / beats : 0, 60 / (period * a.hop))
        }
        let read = kicked(bpm), faster = kicked(bpm * 1.5)
        return faster.share > 0 && faster.share >= 0.65 * read.share ? faster.bpm : bpm
    }

    /// Tempo from the onset envelope's autocorrelation, 70–180 BPM, weighted
    /// toward 120 to settle double/half ambiguity, or tightly toward `hint`
    /// (its double or half too, whichever reads best).
    static func tempo(_ onset: [Float], hop: Double, near hint: Double? = nil) -> (bpm: Double?, confidence: Double) {
        if let hint {
            let folds = [hint, hint * 2, hint / 2].filter { (70...180).contains($0) }
            return folds.map { center in tempo(onset, hop: hop, prior: { bpm in exp(-0.5 * pow(log2(bpm / center) / 0.03, 2)) }) }
                .max { $0.confidence < $1.confidence } ?? (nil, 0)
        }
        return tempo(onset, hop: hop, prior: { bpm in exp(-0.5 * pow(log2(bpm / 120) / 0.9, 2)) })
    }

    private static func tempo(_ onset: [Float], hop: Double, prior: (Double) -> Double) -> (bpm: Double?, confidence: Double) {
        let env = normalized(onset)
        let minLag = Int((60 / 180 / hop).rounded(.down)), maxLag = Int((60 / 70 / hop).rounded(.up))
        guard env.count > maxLag * 4 else { return (nil, 0) }
        var scores: [Double] = []
        var raw: [Double] = []
        for lag in minLag...maxLag {
            var sum: Float = 0
            vDSP_dotpr(env, 1, Array(env[lag...]), 1, &sum, vDSP_Length(env.count - lag))
            let value = Double(sum) / Double(env.count - lag)
            raw.append(value)
            scores.append(value * prior(60 / (Double(lag) * hop)))
        }
        guard let best = scores.indices.max(by: { scores[$0] < scores[$1] }), raw[best] > 0 else { return (nil, 0) }
        // Parabolic refinement between neighbouring lags.
        var lag = Double(best + minLag)
        if best > 0, best < raw.count - 1 {
            let a = raw[best - 1], b = raw[best], c = raw[best + 1]
            let d = a - 2 * b + c
            if d < 0 { lag += 0.5 * (a - c) / d }
        }
        let mean = raw.reduce(0, +) / Double(raw.count)
        let confidence = max(0, min(1, (raw[best] - mean) / max(raw[best], 1e-9)))
        return (60 / (lag * hop), confidence)
    }

    /// Onsets with their local mean removed, negatives dropped, unit peak.
    static func normalized(_ onset: [Float]) -> [Float] {
        let w = 16
        var out = [Float](repeating: 0, count: onset.count)
        var sum: Float = 0
        for i in onset.indices {
            sum += onset[i]
            if i >= w { sum -= onset[i - w] }
            out[i] = max(0, onset[i] - sum / Float(min(i + 1, w)))
        }
        let peak = out.max() ?? 0
        if peak > 0 { out = out.map { $0 / peak } }
        return out
    }

    /// The period and offset (in frames) of the comb that lines up with the most onsets.
    static func grid(_ pulse: [Float], period rough: Double) -> (period: Double, phase: Double) {
        var best = (rough, 0.0), bestScore: Float = -1
        var p = rough * 0.97
        while p <= rough * 1.03 {
            let (phase, score) = beatPhase(pulse, period: p)
            if score > bestScore { bestScore = score; best = (p, phase) }
            p += rough * 0.0002
        }
        return best
    }

    /// The offset (in frames) of the comb of `period` that lines up with the most onsets.
    static func beatPhase(_ env: [Float], period: Double) -> (phase: Double, score: Float) {
        var best = 0.0, bestScore: Float = -1
        var phase = 0.0
        while phase < period {
            var score: Float = 0
            var t = phase
            while t < Double(env.count) {
                let i = Int(t.rounded())
                if i < env.count {
                    // A frame of slack either side.
                    score += max(env[i], i > 0 ? env[i - 1] * 0.5 : 0, i + 1 < env.count ? env[i + 1] * 0.5 : 0)
                }
                t += period
            }
            if score > bestScore { bestScore = score; best = phase }
            phase += 0.5
        }
        return (best, bestScore)
    }

    /// Which of every four beats carries the most kick: the bar's first.
    static func downbeat(_ low: [Float], beats: [Double]) -> Int {
        var sums = [Float](repeating: 0, count: 4)
        for (k, b) in beats.enumerated() {
            let i = Int(b.rounded())
            guard i >= 0, i < low.count else { continue }
            sums[k % 4] += low[i]
        }
        return sums.indices.max { sums[$0] < sums[$1] } ?? 0
    }
}
