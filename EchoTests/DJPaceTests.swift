import XCTest
@testable import EchoKit

final class DJPaceTests: XCTestCase {
    /// iOS closes an app that computes for 48 s within 60 in the background.
    func testItNeverComputesMoreThanTheSystemAllows() {
        var budget = DJPace.Budget(), now = 1000.0, computed = 300.0, log: [(Double, Double)] = []
        while now < 1300 {
            now += budget.wait(at: now, computed: computed)
            // A piece of work of half a second, on one core.
            now += 0.5
            computed += 0.5
            log.append((now, computed))
        }
        for (end, total) in log {
            let before = log.last { $0.0 <= end - 60 }?.1 ?? 300
            XCTAssertLessThan(total - before, 40)
        }
        XCTAssertGreaterThan(computed - 300, 140)
    }

    /// In front, nothing waits: what was computed there is not owed for long.
    func testABusyTimeInFrontIsSoonForgotten() {
        var budget = DJPace.Budget()
        for second in 0..<600 { _ = budget.wait(at: Double(second), computed: Double(second)) }
        XCTAssertLessThanOrEqual(budget.wait(at: 600, computed: 600), 30)
    }

    func testATimeWithoutWorkGivesNoMoreThanAFewSeconds() {
        var budget = DJPace.Budget()
        XCTAssertEqual(budget.wait(at: 0, computed: 0), 0)
        XCTAssertEqual(budget.wait(at: 3600, computed: 1), 0)
        XCTAssertEqual(budget.wait(at: 3606, computed: 10), 2, accuracy: 0.001)
    }
}
