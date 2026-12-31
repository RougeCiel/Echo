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
        var analysis = analyze(read.mono, start: start)
        analysis.notes = TrackKey.notes(read.mono)
        return (analysis, duration)
    }

    /// Up to `seconds` of `file` from `start` (stopping at its real end),
    /// downmixed to mono at `sampleRate`, converted a chunk at a time (two
    /// minutes of a 96 kHz file would otherwise be held whole first).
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
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(chunk) * sampleRate / rate) + 4096)
        else { return nil }
        converter.downmix = true
        file.framePosition = AVAudioFramePosition(start * rate)
        var mono: [Float] = []
        mono.reserveCapacity(Int(seconds * sampleRate) + 4096)
        var read: AVAudioFrameCount = 0
        var reachedEnd = false
        func convert(_ input: AVAudioPCMBuffer?) -> Bool {
            var fed = false
            var error: NSError?
            output.frameLength = 0
            converter.convert(to: output, error: &error) { _, status in
                guard let input, !fed else {
                    status.pointee = input == nil ? .endOfStream : .noDataNow
                    return nil
                }
                fed = true
                status.pointee = .haveData
                return input
            }
            guard error == nil, let channel = output.floatChannelData?[0] else { return false }
            mono.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
            return true
        }
        // A whole read throws at an end that comes early, losing it all: by chunks.
        while read < capacity {
            do {
                try file.read(into: piece, frameCount: min(chunk, capacity - read))
            } catch {
                reachedEnd = true
                break
            }
            guard piece.frameLength > 0 else { reachedEnd = true; break }
            read += piece.frameLength
            guard convert(piece) else { return nil }
        }
        if file.framePosition >= file.length { reachedEnd = true }
        guard read > 0 else { return ([], 0, reachedEnd) }
        // What the converter still holds.
        _ = convert(nil)
        return (mono, Double(read) / rate, reachedEnd)
    }
}
