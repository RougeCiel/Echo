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
        // Both before any analysis, which costs the most.
        for url in [request.outgoing, request.incoming] { try Self.check(url) }
        // One after the other: two whole files at once would take twice the memory.
        let outgoing = try await whole(request.outgoing)
        let incoming = try await whole(request.incoming)
        return try DJPlanner.plan(from: outgoing, to: incoming, request: request)
    }

    /// Refuses what would take too much memory. A file that does not open is the analysis's to refuse.
    static func check(_ url: URL) throws {
        guard DJSamples.hasRoom(room) else { throw DJRefusal("no memory") }
        if let rate = (try? DJReader(url))?.rate, rate > DJSchedule.highestRate { throw DJRefusal("a file at \(Int(rate / 1000)) kHz") }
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
            let deadline = request.deadline
            let made = try Self.best(plan, among: Self.others(than: plan, for: request), until: deadline?.end ?? .infinity, clock: { deadline?.time ?? Self.noHurry }) { candidate in
                try DJPace.check()
                var moment: DJPeak.Moment?
                var made = try autoreleasepool {
                    try DJRenderer.made(candidate, request: request) { take in
                        if take.plan.match != nil { moment = DJPeak.moment(take.mix, incoming: take.incoming, usual: take.usual, plan: take.plan, clock: take.clock, drop: take.drop) }
                    }
                }
                made.bridge.beats = candidate.length
                return (made, moment)
            } discard: { _ in }
            do { return try autoreleasepool { try DJPace.$isUrgent.withValue(true) { try made.written(into: directory) } } } catch let error as DJUnreadable { throw DJRefusal(error.description) }
        }.cancellable()
    }

    /// The first of the plan and its stand-ins whose render is let through. A meeting that is good without being plainly
    /// a peak is kept while two others at most are heard: only a render tells which is the strongest. It is what plays if
    /// time runs short. `clock`: where the outgoing is, `end`: where it is when no render is waited for any more.
    static func best<Made>(_ plan: DJPlan, among others: [DJPlan], until end: Double = .infinity, clock: @escaping @Sendable () -> Double = { noHurry },
                           render: (DJPlan) throws -> (Made, DJPeak.Moment?), discard: (Made) -> Void) throws -> Made {
        var refusals: [String] = [], left = attempts(plan, among: others), tried = 0
        var kept: (made: Made, strength: Double, end: Double)?, longest = 0.0
        /// When a render of it must be over, for the player to have it in time.
        func due(_ plan: DJPlan) -> Double { min(end, plan.exit - DJSchedule.giveUpLead) - margin }
        do {
            while !left.isEmpty {
                let candidate = left.removeFirst(), start = clock()
                // One is ready: another is heard only if there is time for it, and dropped if it takes longer than thought.
                let limit = kept.map { min($0.end, due(candidate)) } ?? .infinity
                if kept != nil, start + 1.5 * longest >= limit { continue }
                if kept == nil, tried > 0, start >= candidate.exit - DJSchedule.giveUpLead {
                    refusals.append("\(candidate.recipe.rawValue): too late for it")
                    continue
                }
                tried += 1
                do {
                    let (made, moment) = try DJStop.$isLate.withValue({ clock() >= limit }) { try render(candidate) }
                    longest = max(longest, clock() - start)
                    if kept == nil, clock() > candidate.exit - DJSchedule.armLatest {
                        discard(made)
                        throw DJRefusal("\(candidate.recipe.rawValue): ready too late")
                    }
                    guard let moment else { return made }
                    if kept == nil { left = rivals(of: candidate, among: others, most: most - tried) }
                    if let last = kept, last.strength >= moment.strength { discard(made) } else {
                        if let kept { discard(kept.made) }
                        kept = (made, moment.strength, due(candidate))
                    }
                    if moment.risen >= DJPeak.clear { break }
                } catch let refusal as DJRefusal {
                    longest = max(longest, clock() - start)
                    refusals.append(refusal.description)
                    if kept == nil { left = Self.others(left, after: candidate, refused: refusal.description) }
                } catch is CancellationError where kept != nil && clock() >= limit {
                    break
                }
            }
        } catch {
            if let kept { discard(kept.made) }
            // The others would read the same file.
            throw (error as? DJUnreadable).map { DJRefusal($0.description) } ?? error
        }
        if let kept { return kept.made }
        throw DJRefusal(refusals.joined(separator: "; "))
    }

    /// Renders for one transition, at most.
    static let most = 6

    /// Seconds between the last moment for a render and the one it is given up at: the player looks once a second, and
    /// the one that plays is still to be written.
    private static let margin = 3.0
    /// The clock of a render nobody waits for.
    static let noHurry = -Double.greatestFiniteMagnitude

    /// All that could be played in the place of a plan: what leaves with it or later, then what leaves sooner but not
    /// before the request's `earliestExit`; those heard too often lately after all that suit.
    static func others(than plan: DJPlan, for request: DJRequest) -> [DJPlan] {
        var later = request
        later.earliestExit = max(request.earliestExit, plan.exit)
        let after = (try? DJPlanner.plans(from: plan.outgoing, to: plan.incoming, request: later)) ?? []
        let before = (try? DJPlanner.plans(from: plan.outgoing, to: plan.incoming, request: request, leavingBefore: plan.exit)) ?? []
        func suits(_ other: DJPlan) -> Bool { DJPlanner.chance(other.recipe, after: request.recent) > 0 }
        let first = after.prefix(while: suits)
        return (first + before.filter(suits) + after.dropFirst(first.count) + before.filter { !suits($0) }).filter { $0.recipe != plan.recipe || abs($0.target - plan.target) > 1 || $0.drop != plan.drop || $0.match?.entry != plan.match?.entry || $0.match?.lead != plan.match?.lead || $0.match?.tune != plan.match?.tune }
    }

    /// The plan, then what stands in for it if its render is refused.
    static func attempts(_ plan: DJPlan, among new: [DJPlan]) -> [DJPlan] {
        // Two tracks that may meet have several places for it, before anything else is tried.
        let again = plan.recipe == .meeting ? new.filter { $0.recipe == .meeting } : []
        return [plan] + (again.prefix(2) + new.filter { $0.recipe != .meeting || again.isEmpty } + again.dropFirst(2)).prefix(most - 1)
    }

    /// Two other passages of the outgoing where the tracks may meet, to compare with one that was let through.
    static func rivals(of plan: DJPlan, among new: [DJPlan], most: Int) -> [DJPlan] {
        var found: [DJPlan] = []
        for other in new where other.recipe == .meeting && other.match?.worth.fallen ?? 0 <= plan.match?.worth.fallen ?? 0 && !(found + [plan]).contains(where: { abs($0.target - other.target) < 1 }) { found.append(other) }
        return Array(found.prefix(max(0, min(2, most))))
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

/// Whether the render under way is still wanted.
enum DJStop {
    /// Its time is over, and another is ready.
    @TaskLocal static var isLate: @Sendable () -> Bool = { false }
    static func check() throws {
        try DJPace.check(isLate: isLate)
    }
}

private extension Task where Failure == Error {
    /// Its value; cancelled when who awaits it is.
    func cancellable() async throws -> Success {
        try await withTaskCancellationHandler { try await value } onCancel: { cancel() }
    }
}
