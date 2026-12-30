import AVFoundation
import SoundAnalysis

/// Where a voice is, by the system's own sound classifier: about half a
/// second precise, enough to find the zones but never to cut on.
enum DJVocals {
    struct Window {
        var start: Double
        var duration: Double
        var score: Float
    }

    private static let labels = ["singing", "choir_singing", "rapping", "speech", "shout", "yell", "screaming"]

    /// Whether the classifier runs now, on a second of silence.
    static func works() -> Bool {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1 << 16) else { return false }
        buffer.frameLength = 1 << 16
        guard let data = buffer.floatChannelData else { return false }
        data[0].update(repeating: 0, count: 1 << 16)
        var left = 1
        return ((try? windows(format) { analyzer in
            guard left > 0 else { return false }
            left -= 1
            analyzer.analyze(buffer, atAudioFramePosition: 0)
            return true
        }) ?? nil)?.isEmpty == false
    }

    /// Nil when the classifier fails or is refused (it may be, in the
    /// background): the track is then used without its voice for now.
    static func windows(_ url: URL) throws -> [Window]? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        // The analyzer may still hold the last buffer: a new one each time.
        return try windows(format) { analyzer in
            guard file.framePosition < file.length, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1 << 16) else { return false }
            let position = file.framePosition
            guard (try? file.read(into: buffer, frameCount: AVAudioFrameCount(min(1 << 16, file.length - position)))) != nil,
                  buffer.frameLength > 0 else { return false }
            analyzer.analyze(buffer, atAudioFramePosition: position)
            return true
        }
    }

    /// What it hears in the pieces `feed` gives it until it says there are no more.
    private static func windows(_ format: AVAudioFormat, feed: (SNAudioStreamAnalyzer) -> Bool) throws -> [Window]? {
        guard let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { return nil }
        request.windowDuration = CMTime(seconds: 0.975, preferredTimescale: 48_000)
        request.overlapFactor = 0.5
        let analyzer = SNAudioStreamAnalyzer(format: format), observer = Observer()
        guard (try? analyzer.add(request, withObserver: observer)) != nil else { return nil }
        while !observer.failed {
            try Task.checkCancellation()
            if !autoreleasepool(invoking: { feed(analyzer) }) { break }
        }
        analyzer.completeAnalysis()
        return observer.failed ? nil : observer.windows
    }

    private final class Observer: NSObject, SNResultsObserving {
        var windows: [Window] = []
        var failed = false

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            let score = labels.map { result.classification(forIdentifier: $0)?.confidence ?? 0 }.max() ?? 0
            windows.append(Window(start: result.timeRange.start.seconds, duration: result.timeRange.duration.seconds, score: Float(score)))
        }

        func request(_ request: SNRequest, didFailWithError error: Error) { failed = true }
    }
}
