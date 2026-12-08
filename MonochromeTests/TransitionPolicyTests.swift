import MonochromeKit
import XCTest

final class TransitionPolicyTests: XCTestCase {
    func testGaplessQueuesAsSoonAsTheNextIsReady() {
        XCTAssertEqual(TransitionPolicy.plan(crossfade: 0, remaining: 120, duration: 200, nextReady: true, alreadyHandled: false), .enqueue)
        XCTAssertEqual(TransitionPolicy.plan(crossfade: 0, remaining: 120, duration: 200, nextReady: false, alreadyHandled: false), .wait)
        XCTAssertEqual(TransitionPolicy.plan(crossfade: 0, remaining: 120, duration: 200, nextReady: true, alreadyHandled: true), .wait)
    }

    func testCrossfadeStartsAtTheFadeLength() {
        XCTAssertEqual(TransitionPolicy.plan(crossfade: 5, remaining: 6, duration: 200, nextReady: true, alreadyHandled: false), .wait)
        XCTAssertEqual(TransitionPolicy.plan(crossfade: 5, remaining: 5, duration: 200, nextReady: true, alreadyHandled: false), .crossfade(duration: 5))
        XCTAssertEqual(TransitionPolicy.plan(crossfade: 5, remaining: 3, duration: 200, nextReady: true, alreadyHandled: false), .crossfade(duration: 3),
                       "ready late: fades over what is left")
        XCTAssertEqual(TransitionPolicy.plan(crossfade: 5, remaining: nil, duration: 200, nextReady: true, alreadyHandled: false), .wait)
    }

    func testAShortTrackFadesOverHalfItsLength() {
        XCTAssertEqual(TransitionPolicy.plan(crossfade: 12, remaining: 11, duration: 20, nextReady: true, alreadyHandled: false), .wait)
        XCTAssertEqual(TransitionPolicy.plan(crossfade: 12, remaining: 10, duration: 20, nextReady: true, alreadyHandled: false), .crossfade(duration: 10))
    }

    func testEqualPowerGains() {
        for p in stride(from: 0.0, through: 1.0, by: 0.1) {
            let g = TransitionPolicy.gains(progress: p)
            XCTAssertEqual(Double(g.outgoing * g.outgoing + g.incoming * g.incoming), 1, accuracy: 0.0001)
        }
        XCTAssertEqual(TransitionPolicy.gains(progress: 0).outgoing, 1, accuracy: 0.0001)
        XCTAssertEqual(TransitionPolicy.gains(progress: 1).incoming, 1, accuracy: 0.0001)
        XCTAssertEqual(TransitionPolicy.gains(progress: 2).incoming, 1, accuracy: 0.0001)
    }
}
