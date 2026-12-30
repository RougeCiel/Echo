import Foundation

/// Plans and renders the transitions of AutoMix DJ. `analysis` describes a
/// file (`DJAnalyzer`), kept by its owner from one call to the next.
public struct DJMixer: DJMixing {
    private let analysis: @Sendable (URL) async throws -> DJTrack

    public init(analysis: @escaping @Sendable (URL) async throws -> DJTrack) {
        self.analysis = analysis
    }

    public func plan(_ request: DJRequest) async throws -> DJPlan {
        // One after the other: two whole files at once would take twice the memory.
        let outgoing = try await analysis(request.outgoing)
        let incoming = try await analysis(request.incoming)
        return try DJPlanner.plan(from: outgoing, to: incoming, request: request)
    }

    public func render(_ plan: DJPlan, for request: DJRequest, in directory: URL) async throws -> DJBridge {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try await Task.detached(priority: .utility) { [plan] in
            var refusals: [String] = []
            for candidate in Self.attempts(plan, for: request) {
                try Task.checkCancellation()
                do {
                    return try autoreleasepool { try DJRenderer.render(candidate, request: request, into: directory) }
                } catch let refusal as DJRefusal {
                    refusals.append(refusal.description)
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
        return [plan] + others.filter { $0.recipe != plan.recipe || abs($0.target - plan.target) > 1 || $0.drop != plan.drop }.prefix(5)
    }

}

private extension Task where Failure == Error {
    /// Its value; cancelled when who awaits it is.
    func cancellable() async throws -> Success {
        try await withTaskCancellationHandler { try await value } onCancel: { cancel() }
    }
}
