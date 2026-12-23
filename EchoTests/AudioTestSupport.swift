import Foundation
@testable import EchoKit

/// A four-on-the-floor loop at `AudioAnalyzer.sampleRate`: a kick (low
/// thump) on every beat, louder on the first of each bar, and a hi-hat
/// between beats. `gain` scales the drums.
func loop(bpm: Double, seconds: Double, offset: Double = 0, silenceAfter: Double? = nil, tone: Bool = false,
          gain: Float = 1) -> [Float] {
    let sr = AudioAnalyzer.sampleRate
    let n = Int(seconds * sr)
    var out = [Float](repeating: 0, count: n)
    let period = 60 / bpm
    var k = 0
    var t = offset
    while t < seconds {
        let start = Int(t * sr)
        let accent: Float = k % 4 == 0 ? 1 : 0.6
        for i in 0..<Int(0.12 * sr) where start + i < n {
            let x = Double(i) / sr
            out[start + i] += gain * accent * Float(sin(2 * .pi * 55 * x) * exp(-x * 30))
        }
        let hat = Int((t + period / 2) * sr)
        for i in 0..<Int(0.02 * sr) where hat + i < n {
            out[hat + i] += gain * 0.15 * Float.random(in: -1...1) * Float(exp(-Double(i) / sr * 200))
        }
        t += period
        k += 1
    }
    if tone {
        for i in 0..<n { out[i] += 0.2 * Float(sin(2 * .pi * 440 * Double(i) / sr) + 0.5 * sin(2 * .pi * 880 * Double(i) / sr)) }
    }
    if let s = silenceAfter { for i in Int(s * sr)..<n { out[i] = 0 } }
    return out
}
