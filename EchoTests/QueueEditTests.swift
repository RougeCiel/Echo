import XCTest
@testable import EchoKit

final class QueueEditTests: XCTestCase {
    func testPlayNextGoesRightAfterTheCurrentTrack() {
        XCTAssertEqual(QueueEdit.nextSlot(current: 2), 3)
        XCTAssertEqual(QueueEdit.nextSlot(current: nil), 0)
    }

    func testAddToQueueGoesBeforeWhatAutoplayAppended() {
        let queue = ["a", "b", "c", "auto1", "auto2"]
        let slot = QueueEdit.laterSlot(in: queue, current: 1) { $0.hasPrefix("auto") }
        XCTAssertEqual(slot, 3)
        // No autoplay tracks: the end.
        XCTAssertEqual(QueueEdit.laterSlot(in: ["a", "b"], current: 0) { _ in false }, 2)
        // Autoplay tracks already played do not count.
        XCTAssertEqual(QueueEdit.laterSlot(in: ["auto0", "a", "b"], current: 1) { $0.hasPrefix("auto") }, 3)
        // The current track is the last one.
        XCTAssertEqual(QueueEdit.laterSlot(in: ["a"], current: 0) { _ in false }, 1)
    }

    func testShuffledInsertionFollowsTheSameTrackInTheOriginalOrder() {
        let original = ["a", "b", "c", "d"]
        let shuffled = ["c", "a", "d", "b"]
        // Inserted after "c" (slot 1): after "c" in the original too.
        XCTAssertEqual(QueueEdit.originalSlot(for: 1, in: shuffled, original: original) { $0 }, 3)
        XCTAssertEqual(QueueEdit.originalSlot(for: 0, in: shuffled, original: original) { $0 }, 0)
        XCTAssertEqual(QueueEdit.originalSlot(for: 4, in: shuffled, original: original) { $0 }, 2)
    }

    func testQueuingATrackAlreadyToComeMovesIt() {
        let queue = ["a", "b", "c", "d", "b"]
        // "b" played (0 is before the current one), current "c": only the copies to come go.
        let kept = QueueEdit.removingUpcoming(["b", "a", "c", "d", "b"], current: 2) { $0 == "b" }
        XCTAssertEqual(kept, ["b", "a", "c", "d"])
        // The current track stays.
        XCTAssertEqual(QueueEdit.removingUpcoming(queue, current: 1) { $0 == "b" }, ["a", "b", "c", "d"])
        // Play next on "d": it moves to the next slot.
        var moved = QueueEdit.removingUpcoming(queue, current: 1) { $0 == "d" }
        moved.insert("d", at: QueueEdit.nextSlot(current: 1))
        XCTAssertEqual(moved, ["a", "b", "d", "c", "b"])
    }

    func testMoveOnlyAmongTheTracksToCome() {
        let queue = ["a", "b", "c", "d", "e"]
        // As List's onMove: "e" to before "c".
        XCTAssertEqual(QueueEdit.move(queue, from: [4], to: 2, current: 1), ["a", "b", "e", "c", "d"])
        // "c" to the end.
        XCTAssertEqual(QueueEdit.move(queue, from: [2], to: 5, current: 1), ["a", "b", "d", "e", "c"])
        // Several at once.
        XCTAssertEqual(QueueEdit.move(queue, from: [2, 4], to: 4, current: 1), ["a", "b", "d", "c", "e"])
        // Never the current track or before it.
        XCTAssertNil(QueueEdit.move(queue, from: [1], to: 4, current: 1))
        XCTAssertNil(QueueEdit.move(queue, from: [3], to: 1, current: 1))
    }

    func testRemoveKeepsTheCurrentTrackAndThoseBefore() {
        let queue = ["a", "b", "c", "d"]
        XCTAssertEqual(QueueEdit.remove(queue, at: [0, 1, 3], current: 1), ["a", "b", "c"])
    }

    func testTrimmedOriginalLosesWhatTheQueueLost() {
        let original = ["a", "b", "a", "c"]
        XCTAssertEqual(QueueEdit.trimmed(original, toMatch: ["c", "a", "b"]) { $0 }, ["b", "a", "c"])
        XCTAssertEqual(QueueEdit.trimmed(original, toMatch: ["a", "a", "b", "c"]) { $0 }, original)
    }
}
