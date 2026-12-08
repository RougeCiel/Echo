import XCTest
@testable import MonochromeKit

final class StreamCachePolicyTests: XCTestCase {
    private let mib: Int64 = 1_048_576
    private func entry(_ hash: String, _ mb: Int64, daysAgo: Double) -> StreamCachePolicy.Entry {
        .init(infoHash: hash, bytes: mb * mib, lastUsed: Date(timeIntervalSinceNow: -daysAgo * 86400))
    }

    func testNothingEvictedUnderQuota() {
        let entries = [entry("a", 300, daysAgo: 3), entry("b", 300, daysAgo: 1)]
        XCTAssertEqual(StreamCachePolicy.evictions(entries: entries, quota: 1024 * mib, inUse: []), [])
    }

    func testEvictsLeastRecentlyUsedUntilUnderQuota() {
        let entries = [entry("new", 400, daysAgo: 0), entry("old", 400, daysAgo: 10),
                       entry("mid", 400, daysAgo: 5), entry("older", 100, daysAgo: 20)]
        // 1300 MiB for 1024: "older" (100) then "old" (400) go.
        XCTAssertEqual(StreamCachePolicy.evictions(entries: entries, quota: 1024 * mib, inUse: []), ["OLDER", "OLD"])
    }

    func testNeverEvictsWhatIsInUse() {
        let entries = [entry("playing", 900, daysAgo: 30), entry("other", 300, daysAgo: 1)]
        XCTAssertEqual(StreamCachePolicy.evictions(entries: entries, quota: 1024 * mib, inUse: ["PLAYING"]), ["OTHER"])
        // Over quota because of the torrent playing alone: nothing else to delete.
        XCTAssertEqual(StreamCachePolicy.evictions(entries: [entries[0]], quota: 512 * mib, inUse: ["playing"]), [])
    }

    func testDefaultQuotas() {
        XCTAssertLessThan(StreamCachePolicy.defaultQuota(isMac: false, isTV: true),
                          StreamCachePolicy.defaultQuota(isMac: false, isTV: false))
        XCTAssertLessThan(StreamCachePolicy.defaultQuota(isMac: false, isTV: false),
                          StreamCachePolicy.defaultQuota(isMac: true, isTV: false))
    }
}
