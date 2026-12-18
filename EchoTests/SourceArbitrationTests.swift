import EchoKit
import XCTest

final class SourceArbitrationTests: XCTestCase {
    func testNoMetadataForTwentySeconds() {
        var a = SourceArbitration()
        a.reset(now: 100)
        for t in 100..<120 {
            XCTAssertEqual(a.tick(now: TimeInterval(t), hasMetadata: false, downloadSpeed: 0, bufferingProgress: 0), .wait, "t=\(t)")
        }
        XCTAssertEqual(a.tick(now: 120, hasMetadata: false, downloadSpeed: 0, bufferingProgress: 0), .useYouTube)
    }

    func testStuckFifteenSecondsAfterTheMetadata() {
        var a = SourceArbitration()
        a.reset(now: 0)
        XCTAssertEqual(a.tick(now: 1, hasMetadata: false, downloadSpeed: 0, bufferingProgress: 0), .wait)
        for t in 2..<17 {
            XCTAssertEqual(a.tick(now: TimeInterval(t), hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0), .wait, "t=\(t)")
        }
        XCTAssertEqual(a.tick(now: 17, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0), .useYouTube)
    }

    func testMetadataStopsTheNoMetadataRule() {
        var a = SourceArbitration()
        a.reset(now: 0)
        XCTAssertEqual(a.tick(now: 19, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0), .wait)
        XCTAssertEqual(a.tick(now: 25, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0), .wait, "stuck since 19 only")
        XCTAssertEqual(a.tick(now: 34, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0), .useYouTube)
    }

    func testProgressResetsTheStuckTimer() {
        var a = SourceArbitration()
        a.reset(now: 0)
        _ = a.tick(now: 0, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0)
        XCTAssertEqual(a.tick(now: 10, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0.1), .wait, "buffering moved")
        XCTAssertEqual(a.tick(now: 11, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0.1), .wait)
        XCTAssertEqual(a.tick(now: 25, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0.1), .wait, "stuck since 11")
        XCTAssertEqual(a.tick(now: 26, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0.1), .useYouTube)
    }

    func testBytesComingInResetTheStuckTimer() {
        var a = SourceArbitration()
        a.reset(now: 0)
        _ = a.tick(now: 0, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0)
        XCTAssertEqual(a.tick(now: 14, hasMetadata: true, downloadSpeed: 60_000, bufferingProgress: 0), .wait)
        XCTAssertEqual(a.tick(now: 15, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0), .wait)
        XCTAssertEqual(a.tick(now: 30, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0), .useYouTube)
    }

    /// Seen live: a torrent at a few KB/s, buffering frozen at 0 %, held the load to the cap.
    func testATrickleIsStuck() {
        var a = SourceArbitration()
        a.reset(now: 0)
        for t in 0..<15 {
            XCTAssertEqual(a.tick(now: TimeInterval(t), hasMetadata: true, downloadSpeed: 3_000, bufferingProgress: 0), .wait, "t=\(t)")
        }
        XCTAssertEqual(a.tick(now: 15, hasMetadata: true, downloadSpeed: 39_999, bufferingProgress: 0), .useYouTube)
    }

    func testProgressBelowTheBestSeenIsNoProgress() {
        var a = SourceArbitration()
        a.reset(now: 0)
        XCTAssertEqual(a.tick(now: 0, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0.5), .wait)
        XCTAssertEqual(a.tick(now: 1, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0.2), .wait)
        XCTAssertEqual(a.tick(now: 16, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0.4), .useYouTube)
    }

    func testLoadCapWhateverTheState() {
        var a = SourceArbitration()
        a.reset(now: 0)
        for t in 0..<45 {
            XCTAssertEqual(a.tick(now: TimeInterval(t), hasMetadata: true, downloadSpeed: 50_000, bufferingProgress: Double(t) / 100),
                           .wait, "t=\(t)")
        }
        XCTAssertEqual(a.tick(now: 45, hasMetadata: true, downloadSpeed: 50_000, bufferingProgress: 0.45), .useYouTube)
    }

    func testResetStartsOver() {
        var a = SourceArbitration()
        a.reset(now: 0)
        XCTAssertEqual(a.tick(now: 30, hasMetadata: false, downloadSpeed: 0, bufferingProgress: 0), .useYouTube)
        a.reset(now: 100)
        XCTAssertEqual(a.tick(now: 101, hasMetadata: false, downloadSpeed: 0, bufferingProgress: 0), .wait)
        XCTAssertEqual(a.tick(now: 119, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0), .wait)
        a.reset(now: 200)
        XCTAssertEqual(a.tick(now: 210, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0), .wait, "the stuck timer starts over")
        XCTAssertEqual(a.tick(now: 225, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0), .useYouTube)
        XCTAssertEqual(a, {
            var b = SourceArbitration()
            b.reset(now: 200)
            _ = b.tick(now: 210, hasMetadata: true, downloadSpeed: 0, bufferingProgress: 0)
            return b
        }())
    }

    func testWithoutResetTheFirstTickStarts() {
        var a = SourceArbitration()
        XCTAssertEqual(a.tick(now: 1_000, hasMetadata: false, downloadSpeed: 0, bufferingProgress: 0), .wait)
        XCTAssertEqual(a.tick(now: 1_019, hasMetadata: false, downloadSpeed: 0, bufferingProgress: 0), .wait)
        XCTAssertEqual(a.tick(now: 1_020, hasMetadata: false, downloadSpeed: 0, bufferingProgress: 0), .useYouTube)
    }

    func testThresholds() {
        XCTAssertEqual(SourceArbitration.noMetadataGrace, 20)
        XCTAssertEqual(SourceArbitration.stuckGrace, 15)
        XCTAssertEqual(SourceArbitration.loadCap, 45)
        XCTAssertEqual(SourceArbitration.usefulSpeed, 40_000)
    }
}
