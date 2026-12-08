import MonochromeKit
import XCTest

final class StallPolicyTests: XCTestCase {
    func testWaitsTwelveSecondsThenReopens() {
        var p = StallPolicy()
        for t in 0..<12 { XCTAssertEqual(p.tick(now: TimeInterval(t), waiting: true, failed: false, downloading: false), .none) }
        XCTAssertEqual(p.tick(now: 12, waiting: true, failed: false, downloading: false), .reopen)
    }

    func testMovingAgainClearsTheStall() {
        var p = StallPolicy()
        _ = p.tick(now: 0, waiting: true, failed: false, downloading: false)
        _ = p.tick(now: 10, waiting: false, failed: false, downloading: false)
        XCTAssertEqual(p.tick(now: 15, waiting: true, failed: false, downloading: false), .none, "a new stall starts at 15")
        XCTAssertEqual(p.tick(now: 27, waiting: true, failed: false, downloading: false), .reopen)
    }

    func testAFailedItemIsReopenedAtOnce() {
        var p = StallPolicy()
        XCTAssertEqual(p.tick(now: 0, waiting: false, failed: true, downloading: true), .reopen)
    }

    func testASlowDownloadIsWaitedForLonger() {
        var p = StallPolicy()
        XCTAssertEqual(p.tick(now: 0, waiting: true, failed: false, downloading: true), .none)
        XCTAssertEqual(p.tick(now: 20, waiting: true, failed: false, downloading: true), .none)
        XCTAssertEqual(p.tick(now: 36, waiting: true, failed: false, downloading: true), .reopen)
    }

    func testTwoReopensPerMinuteThenFail() {
        var p = StallPolicy()
        XCTAssertEqual(p.tick(now: 0, waiting: false, failed: true, downloading: false), .reopen)
        XCTAssertEqual(p.tick(now: 1, waiting: false, failed: true, downloading: false), .reopen)
        XCTAssertEqual(p.tick(now: 2, waiting: false, failed: true, downloading: false), .fail)
        p.reset()
        XCTAssertEqual(p.tick(now: 3, waiting: false, failed: true, downloading: false), .reopen)
        var q = StallPolicy()
        _ = q.tick(now: 0, waiting: false, failed: true, downloading: false)
        _ = q.tick(now: 1, waiting: false, failed: true, downloading: false)
        XCTAssertEqual(q.tick(now: 61, waiting: false, failed: true, downloading: false), .reopen, "a minute later")
    }
}
