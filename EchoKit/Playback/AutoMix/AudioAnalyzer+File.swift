import AVFoundation

public extension AudioAnalyzer {
    /// Analyses `seconds` of a local file from `from` (negative: from the end),
    /// decoded to mono at `sampleRate`, and the file's duration. Nil when the
    /// file cannot be read.
    ///
    /// An MP3 or a FLAC often announces a few seconds more than it holds: the
    /// read stops at the real end, which gives the duration, and a window from
    /// the end that came out short is read again from further back.
    static func analyze(file url: URL, from: Double, seconds: Double) -> (analysis: AudioAnalysis, duration: Double)? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let announced = Double(file.length) / file.processingFormat.sampleRate
        var start = max(0, from < 0 ? announced + from : from)
        guard var read = samples(of: file, from: start, seconds: seconds) else { return nil }
        // Where the file really ends, if this read reached it.
        let end = read.reachedEnd ? start + read.seconds : nil
        if from < 0, start > 0, read.seconds < seconds - 1 {
            let earlier = max(0, start - (seconds - read.seconds))
            if let again = samples(of: file, from: earlier, seconds: seconds), again.seconds > read.seconds {
                start = earlier
                read = again
            }
        }
        guard !read.mono.isEmpty else { return nil }
        let duration = end ?? (read.reachedEnd ? start + read.seconds : announced)
        return (analyze(read.mono, start: start), duration)
    }

    /// Up to `seconds` of `file` from `start` (stopping at its real end),
    /// downmixed to mono at `sampleRate`.
    private static func samples(of file: AVAudioFile, from start: Double, seconds: Double)
        -> (mono: [Float], seconds: Double, reachedEnd: Bool)? {
        let format = file.processingFormat
        let rate = format.sampleRate
        let chunk: AVAudioFrameCount = 1 << 16
        let capacity = AVAudioFrameCount(seconds * rate)
        guard capacity > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: target),
              let piece = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
              let all = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity),
              let dst = all.floatChannelData, let src = piece.floatChannelData else { return nil }
        converter.downmix = true
        file.framePosition = AVAudioFramePosition(start * rate)
        var reachedEnd = false
        // A whole read throws at an end that comes early, losing it all: by chunks.
        while all.frameLength < capacity {
            do {
                try file.read(into: piece, frameCount: min(chunk, capacity - all.frameLength))
            } catch {
                reachedEnd = true
                break
            }
            let n = Int(piece.frameLength)
            guard n > 0 else { reachedEnd = true; break }
            for c in 0..<Int(format.channelCount) {
                (dst[c] + Int(all.frameLength)).update(from: src[c], count: n)
            }
            all.frameLength += AVAudioFrameCount(n)
        }
        if file.framePosition >= file.length { reachedEnd = true }
        guard all.frameLength > 0 else { return ([], 0, reachedEnd) }
        let outCapacity = AVAudioFrameCount(Double(all.frameLength) * sampleRate / rate) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: outCapacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return all
        }
        guard error == nil, let channel = output.floatChannelData?[0] else { return nil }
        let mono = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
        return (mono, Double(all.frameLength) / rate, reachedEnd)
    }
}
