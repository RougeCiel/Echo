import EchoKit
import Foundation

/// Where an import looks for the songs the catalog lacks: YouTube, then
/// SoundCloud. Each is asked a moment apart (they take bursts for bots);
/// after five failures in a row it is left alone a while, longer each
/// time, then asked again. The songs meanwhile are kept all the same, and
/// YouTube searches them when they are played.
enum ImportSources {
    static func fallback() -> ImportFallback {
        let youtube = Gate(interval: 0.6)
        let soundcloud = Gate(interval: 0.4)
        return ImportFallback(
            youtube: { track in
                guard await youtube.open() else { return .unknown }
                await youtube.wait()
                if let match = await YouTubeSource.shared.match(for: track) {
                    await youtube.succeeded()
                    return .found(artwork: artwork(of: match))
                }
                if await YouTubeSource.shared.knowsNoVideo(of: track) {
                    await youtube.succeeded()
                    return .none
                }
                await youtube.failed()
                return .unknown
            },
            soundcloud: { track in
                guard await soundcloud.open() else { return nil }
                await soundcloud.wait()
                do {
                    let hit = try await SoundCloudSource.shared.find(track)
                    await soundcloud.succeeded()
                    return hit
                } catch {
                    await soundcloud.failed()
                    return nil
                }
            })
    }

    /// The video's still: the cover itself for a song uploaded by its label
    /// (a square in the middle of the 16:9 frame).
    static func artwork(of match: YouTubeMatch) -> URL? {
        URL(string: "https://i.ytimg.com/vi/\(match.videoId)/hqdefault.jpg")
    }

    /// Spaces the requests out, and pauses after repeated failures.
    private actor Gate {
        private let interval: TimeInterval
        private var next = Date.distantPast
        private var failures = 0
        private var pauses = 0
        private var closedUntil = Date.distantPast

        init(interval: TimeInterval) { self.interval = interval }

        /// False while paused: 30 s after five failures in a row, then 1, 2, 4 min…
        func open() -> Bool {
            guard Date() >= closedUntil else { return false }
            if failures >= 5 {
                // Asked again after the pause; another failure pauses it at once.
                failures = 4
            }
            return true
        }

        /// Takes the next slot (before waiting: the order holds whoever waits).
        func wait() async {
            let slot = max(Date(), next)
            next = slot.addingTimeInterval(interval)
            let delay = slot.timeIntervalSinceNow
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        }

        func succeeded() {
            failures = 0
            pauses = 0
        }

        func failed() {
            failures += 1
            guard failures >= 5 else { return }
            closedUntil = Date().addingTimeInterval(30 * pow(2, Double(min(pauses, 4))))
            pauses += 1
        }
    }
}
