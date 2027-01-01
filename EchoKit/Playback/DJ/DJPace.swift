import Foundation
import os

/// Holds back the DJ's computing where it costs too much: iOS closes an app
/// in the background that computes for 48 s within 60, and a warm device only
/// gets hotter. Half of one core at most there, 5 s ahead.
public enum DJPace {
    /// Set by the app as it leaves and comes back to the front.
    public static var isInBackground: Bool {
        get { state.withLock { $0.isInBackground } }
        set { state.withLock { $0.isInBackground = newValue } }
    }

    private struct State {
        var isInBackground = false
        var budget = Budget()
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    /// What may still be computed, in seconds: `share` of the time that passes, `ahead` at most.
    struct Budget {
        static let share = 0.5, ahead = 5.0
        /// More owed would make it wait long after a busy minute in front, where nothing is held back.
        static let owed = 15.0
        private var left = Self.ahead
        private var last: (time: Double, computed: Double)?

        /// How long to wait, `computed` being all the app has computed so far.
        mutating func wait(at time: Double, computed: Double) -> Double {
            if let last { left = min(Self.ahead, max(-Self.owed, left + (time - last.time) * Self.share - (computed - last.computed))) }
            last = (time, computed)
            return max(0, -left / Self.share)
        }
    }

    /// A short piece of work the player waits for: not held back.
    @TaskLocal static var isUrgent = false

    /// Between two pieces of work: waits if too much was computed lately.
    /// Throws when cancelled, or when `isLate`.
    static func check(isLate: () -> Bool = { false }) throws {
        func stop() throws { if Task.isCancelled || isLate() { throw CancellationError() } }
        try stop()
        #if !os(macOS)
        guard !isUrgent else { return }
        while true {
            let wait = state.withLock { state in
                let wait = state.budget.wait(at: ProcessInfo.processInfo.systemUptime, computed: computed())
                return state.isInBackground || ProcessInfo.processInfo.thermalState != .nominal ? wait : 0
            }
            guard wait > 0 else { return }
            Thread.sleep(forTimeInterval: min(wait, 0.25))
            try stop()
        }
        #endif
    }

    /// Seconds of processor the app has used, playback included.
    private static func computed() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}
