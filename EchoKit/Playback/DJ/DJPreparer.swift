import Foundation
import Observation

/// Analyses a list of files for AutoMix DJ before they play, one at a time.
/// Playback goes first (`playbackWorks`); each analysis is kept as soon as it
/// is done.
@MainActor
@Observable
public final class DJPreparer {
    public struct Item: Equatable, Sendable {
        public let id: String
        public let url: URL
        public init(id: String, url: URL) {
            self.id = id
            self.url = url
        }
    }

    public struct Progress: Equatable, Sendable {
        /// Tracks whose file is there.
        public var total: Int
        public var ready = 0
        /// Not for the DJ (no steady beat, too long…): AutoMix mixes them.
        public var left = 0
        /// Beyond the number of analyses kept.
        public var beyond = 0
        /// Their file is not on the device.
        public var missing: Int
        /// Waits for the device to cool down.
        public var isHot = false
        /// Ended early: the analyses can no longer be written.
        public var isNotKept = false
        public var isOver = false

        public var done: Int { ready + left }
    }

    public enum Wait: Sendable { case hot, hidden }

    /// Of the last list, once started.
    public private(set) var progress: Progress?
    public var isRunning: Bool { progress?.isOver == false }

    /// The player analyses or renders its next transition: what is under way
    /// here stops, and starts again after.
    public var playbackWorks = false {
        didSet { if playbackWorks { current?.cancel() } }
    }

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var current: Task<DJTrack, Error>?
    private let kept: @Sendable (URL) async -> DJTrack?
    private let analyse: @Sendable (URL) async throws -> DJTrack
    private let wait: @MainActor () -> Wait?
    private let poll: Duration

    /// `kept`: the analysis already on disk; `analyse`: makes one and keeps
    /// it; `wait`: why nothing may be analysed right now.
    public init(kept: @escaping @Sendable (URL) async -> DJTrack?, analyse: @escaping @Sendable (URL) async throws -> DJTrack,
                wait: @escaping @MainActor () -> Wait?, poll: Duration = .seconds(2)) {
        self.kept = kept
        self.analyse = analyse
        self.wait = wait
        self.poll = poll
    }

    /// Starts on `items`, instead of the list under way. `limit`: how many
    /// analyses are kept (0: all), no more are made. `left`, `missing`: tracks
    /// of the list already known not to be analysed. `found`: each analysis,
    /// new or not. `over`: every item was seen, or none can be
    /// kept any more (not after `stop`).
    public func start(_ items: [Item], limit: Int = 0, left: Int = 0, missing: Int = 0,
                      found: @escaping @MainActor (String, DJTrack) -> Void = { _, _ in },
                      over: @escaping @MainActor (Progress) -> Void = { _ in }) {
        stop()
        let wanted = limit > 0 ? Array(items.prefix(limit)) : items
        progress = Progress(total: wanted.count + left, left: left, beyond: items.count - wanted.count, missing: missing)
        task = Task { [weak self] in await self?.run(wanted, found: found, over: over) }
    }

    /// What is done is kept.
    public func stop() {
        task?.cancel()
        task = nil
        current?.cancel()
        current = nil
        progress = nil
    }

    private func run(_ items: [Item], found: @MainActor (String, DJTrack) -> Void, over: @MainActor (Progress) -> Void) async {
        func note(_ item: Item, _ track: DJTrack) {
            if track.refusal == nil { progress?.ready += 1 } else { progress?.left += 1 }
            found(item.id, track)
        }
        // Those already there first: marked as just used, the new ones do not push them out.
        var todo: [Item] = []
        for item in items {
            let track = await kept(item.url)
            guard !Task.isCancelled else { return }
            if let track { note(item, track) } else { todo.append(item) }
        }
        list: for item in todo {
            while true {
                await untilFree()
                guard !Task.isCancelled else { return }
                let work = Task(priority: .utility) { [analyse] in try await analyse(item.url) }
                current = work
                let result = await work.result
                guard !Task.isCancelled else { return }
                current = nil
                switch result {
                case .success(let track): note(item, track)
                // Playback took over: this one again, after.
                case .failure where work.isCancelled: continue
                case .failure(is DJAnalyses.NotKept):
                    progress?.isNotKept = true
                    break list
                case .failure: progress?.left += 1
                }
                break
            }
        }
        guard var progress else { return }
        progress.isOver = true
        self.progress = progress
        over(progress)
    }

    private func untilFree() async {
        while !Task.isCancelled {
            let why = wait()
            if progress?.isHot != (why == .hot) { progress?.isHot = why == .hot }
            guard why != nil || playbackWorks else { return }
            try? await Task.sleep(for: poll)
        }
    }
}
