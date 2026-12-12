import AVFoundation

public extension AudioAnalyzer {
    /// Analyses `seconds` of a local file from `from` (negative: from the end),
    /// decoded to mono at `sampleRate`. Nil when the file cannot be read.
    static func analyze(file url: URL, from: Double, seconds: Double) -> (analysis: AudioAnalysis, duration: Double)? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let rate = format.sampleRate
        let duration = Double(file.length) / rate
        let start = max(0, from < 0 ? duration + from : from)
        let count = AVAudioFrameCount(min(Double(file.length) - start * rate, seconds * rate))
        guard count > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return nil }
        file.framePosition = AVAudioFramePosition(start * rate)
        guard (try? file.read(into: input, frameCount: count)) != nil else { return nil }
        let capacity = AVAudioFrameCount(Double(input.frameLength) * sampleRate / rate) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return input
        }
        guard error == nil, let channel = output.floatChannelData?[0] else { return nil }
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
        return (analyze(samples, start: start), duration)
    }
}
