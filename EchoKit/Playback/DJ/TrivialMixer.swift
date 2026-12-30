#if DEBUG
import AVFoundation

/// The plainest `DJMixing`, to test the player's side alone: the outgoing
/// track untouched for `lead` seconds, then a hard cut to the incoming at `entry`.
public struct TrivialMixer: DJMixing {
    /// Outgoing time of the bridge's start; nil: as early as allowed.
    public var exit: Double?
    public var lead: Double
    /// Incoming time of the cut.
    public var entry: Double
    /// Seconds each step takes on top, to test a slow device.
    public var delay: Double

    public init(exit: Double? = nil, lead: Double = 8, entry: Double = 30, delay: Double = 0) {
        self.exit = exit
        self.lead = lead
        self.entry = entry
        self.delay = delay
    }

    public func plan(_ request: DJRequest) async throws -> DJPlan {
        try await Task.sleep(for: .seconds(delay))
        let out = try Source(request.outgoing), inc = try Source(request.incoming)
        guard out.rate == inc.rate, out.channels == 2, inc.channels == 2 else { throw DJRefusal("formats differ") }
        // On a sample of the outgoing file.
        let start = ((max(exit ?? 0, request.earliestExit)) * out.rate).rounded(.up) / out.rate
        guard start + lead < out.duration, entry < inc.duration else { throw DJRefusal("too late") }
        let tracks = [out, inc].map {
            DJTrack(sampleRate: $0.rate, duration: $0.duration, musicStart: 0, musicEnd: $0.duration, bpm: 150, firstBeat: 0)
        }
        return DJPlan(recipe: .bassSwap, drop: entry, target: start + lead, beats: Int(lead * 150 / 60), rampBeats: 0, exit: start,
                      outgoing: tracks[0], incoming: tracks[1], seed: request.seed)
    }

    public func render(_ plan: DJPlan, for request: DJRequest, in directory: URL) async throws -> DJBridge {
        try await Task.sleep(for: .seconds(delay))
        let out = try Source(request.outgoing), inc = try Source(request.incoming)
        let file = directory.appendingPathComponent("dj-\(UUID().uuidString).caf")
        let part = file.appendingPathExtension("part")
        let length = Int((lead * out.rate).rounded())
        do {
            let writer = try AVAudioFile(forWriting: part, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: out.rate, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVAudioFileTypeKey: kAudioFileCAFType,
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
            // The outgoing's level, for a tap that applies the incoming's gain.
            let level = request.outgoingGain / request.incomingGain * pow(10, request.outgoingTrimDB / 20)
            let fade = DJBridge.handover * out.rate
            try out.copy(from: Int((plan.exit * out.rate).rounded()), frames: length, to: writer) { i in
                DJBridge.scale * level * Float(min(1, Double(i) / fade))
            }
            try inc.copy(from: Int((plan.drop * inc.rate).rounded()), frames: .max, to: writer) { _ in DJBridge.scale }
        } catch {
            try? FileManager.default.removeItem(at: part)
            throw error
        }
        try FileManager.default.moveItem(at: part, to: file)
        let drop = Double(length) / out.rate
        return DJBridge(recipe: plan.recipe, file: file, exit: plan.exit, drop: drop, verbatim: drop, shift: plan.drop - drop, trimDB: 0,
                        outgoingTimes: [.init(item: 0, file: plan.exit), .init(item: drop, file: plan.exit + drop)], beats: plan.beats)
    }

    private struct Source {
        let file: AVAudioFile
        var rate: Double { file.processingFormat.sampleRate }
        var channels: Int { Int(file.processingFormat.channelCount) }
        var duration: Double { Double(file.length) / rate }

        init(_ url: URL) throws { file = try AVAudioFile(forReading: url) }

        func copy(from start: Int, frames: Int, to writer: AVAudioFile, gain: (Int) -> Float) throws {
            let chunk = 1 << 16
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(chunk)) else {
                throw DJRefusal("no buffer")
            }
            file.framePosition = AVAudioFramePosition(start)
            var done = 0
            while done < frames, file.framePosition < file.length {
                try Task.checkCancellation()
                // Asked past the end, AVAudioFile loses its last frames.
                let count = min(chunk, frames - done, Int(file.length - file.framePosition))
                try file.read(into: buffer, frameCount: AVAudioFrameCount(count))
                guard buffer.frameLength > 0, let samples = buffer.floatChannelData else { break }
                for i in 0..<Int(buffer.frameLength) {
                    let g = gain(done + i)
                    for c in 0..<channels { samples[c][i] *= g }
                }
                try writer.write(from: buffer)
                done += Int(buffer.frameLength)
            }
        }
    }
}
#endif
