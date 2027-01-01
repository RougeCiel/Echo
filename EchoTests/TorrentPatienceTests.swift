import XCTest
@testable import EchoKit

final class TorrentPatienceTests: XCTestCase {
    /// The second at which a torrent at `speed` bytes per second is left.
    private func left(speed: (Int) -> Int64, total: Int64) -> Int? {
        var patience = TorrentPatience(), bytes: Int64 = 0
        for second in 0..<1000 {
            if patience.isOver(at: Double(second), received: bytes, left: total - bytes) { return second }
            bytes = min(total, bytes + speed(second))
        }
        return nil
    }

    func testASlowTorrentIsLeftAndAQuickOneKept() {
        // 300 MB at 100 KB/s, then at 5 MB/s.
        XCTAssertEqual(left(speed: { _ in 100_000 }, total: 300_000_000), 15)
        XCTAssertNil(left(speed: { _ in 5_000_000 }, total: 300_000_000))
        XCTAssertEqual(left(speed: { _ in 0 }, total: 300_000_000), 15)
    }

    func testATorrentThatStopsOnTheWayIsLeft() {
        XCTAssertEqual(left(speed: { $0 < 32 ? 5_000_000 : 0 }, total: 300_000_000), 45)
    }
}
