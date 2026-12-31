import Foundation

/// Plans and renders the transitions of AutoMix DJ. `analysis` describes a
/// file (`DJAnalyzer`), kept by its owner from one call to the next.
public struct DJMixer: DJMixing {
    private let analysis: @Sendable (URL) async throws -> DJTrack
    /// Twice what a transition was seen to hold, in bytes.
    private static let room = 512 << 20

    public init(analysis: @escaping @Sendable (URL) async throws -> DJTrack) {
        self.analysis = analysis
    }

    public func plan(_ request: DJRequest) async throws -> DJPlan {
        guard DJSamples.hasRoom(Self.room) else { throw DJRefusal("no memory") }
        // Both before any analysis, which costs the most. A file that does not open is the analysis's to refuse.
        for url in [request.outgoing, request.incoming] {
            if let rate = (try? DJReader(url))?.rate, rate > DJSchedule.highestRate { throw DJRefusal("a file at \(Int(rate / 1000)) kHz") }
        }
        // One after the other: two whole files at once would take twice the memory.
        let outgoing = try await whole(request.outgoing)
        let incoming = try await whole(request.incoming)
        return try DJPlanner.plan(from: outgoing, to: incoming, request: request)
    }

    /// Its analysis, refused if it stopped before the end: the player gets past
    /// a damaged spot, the transition would lose all that follows it.
    private func whole(_ url: URL) async throws -> DJTrack {
        let track = try await analysis(url)
        if let file = try? DJReader(url), track.duration < file.duration - DJReader.slack {
            throw DJRefusal("a file unreadable from \(Int(track.duration)) s on")
        }
        return track
    }

    public func render(_ plan: DJPlan, for request: DJRequest, in directory: URL) async throws -> DJBridge {
        guard DJSamples.hasRoom(Self.room) else { throw DJRefusal("no memory") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try await Task.detached(priority: .utility) { [plan] in
            var refusals: [String] = []
            var left = Self.attempts(plan, for: request)
            while !left.isEmpty {
                let candidate = left.removeFirst()
                try Task.checkCancellation()
                do {
                    var bridge = try autoreleasepool { try DJRenderer.render(candidate, request: request, into: directory) }
                    bridge.beats = candidate.length
                    return bridge
                } catch let refusal as DJRefusal {
                    refusals.append(refusal.description)
                    left = Self.others(left, after: candidate, refused: refusal.description)
                } catch let broken as DJUnreadable {
                    // The others would read the same file.
                    throw DJRefusal(broken.description)
                }
            }
            throw DJRefusal(refusals.joined(separator: "; "))
        }.cancellable()
    }

    /// The plan, then what stands in for it if its render is refused, never sooner than the exit announced.
    static func attempts(_ plan: DJPlan, for request: DJRequest) -> [DJPlan] {
        var later = request
        later.earliestExit = max(request.earliestExit, plan.exit)
        let others = (try? DJPlanner.plans(from: plan.outgoing, to: plan.incoming, request: later)) ?? []
        let new = others.filter { $0.recipe != plan.recipe || abs($0.target - plan.target) > 1 || $0.drop != plan.drop || $0.match?.entry != plan.match?.entry || $0.match?.lead != plan.match?.lead || $0.match?.tune != plan.match?.tune }
        // Two tracks that may meet have several places for it, before anything else is tried.
        let again = plan.recipe == .meeting ? new.filter { $0.recipe == .meeting } : []
        return [plan] + (again.prefix(1) + new.filter { $0.recipe != .meeting || again.isEmpty } + again.dropFirst(1)).prefix(5)
    }

    /// What a refusal says of those still to be tried, in the order to try them.
    static func others(_ left: [DJPlan], after plan: DJPlan, refused why: String) -> [DJPlan] {
        guard let match = plan.match else { return left }
        func ours(_ other: DJPlan) -> Bool { abs(other.target - plan.target) < 1 }
        func theirs(_ other: DJPlan) -> Bool { abs(other.drop - plan.drop) < 1 }
        // The same two passages have the same notes.
        var left = why.contains("melodies") ? left.filter { !(ours($0) && theirs($0) && $0.match?.tune == match.tune && $0.match?.pitched == match.pitched) } : left
        // One of the two hides the other's beat there: two other passages first. Whatever else is heard of the two together,
        // another way in does not change it: other passages first. Only the kicks may be better laid by other bars,
        // and the notes by another pitch.
        let last: ((DJPlan) -> Bool)? = why.contains(DJPeak.lostBeat) ? { ours($0) || theirs($0) } : why.contains("kicks") || why.contains("melodies") ? nil : { ours($0) && theirs($0) }
        if let last {
            let places = left.indices.filter { left[$0].match != nil }, meetings = places.map { left[$0] }
            for (place, plan) in zip(places, meetings.filter { !last($0) } + meetings.filter(last)) { left[place] = plan }
        }
        return left
    }
}

private extension Task where Failure == Error {
    /// Its value; cancelled when who awaits it is.
    func cancellable() async throws -> Success {
        try await withTaskCancellationHandler { try await value } onCancel: { cancel() }
    }
}
