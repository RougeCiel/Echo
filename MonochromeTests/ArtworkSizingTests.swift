import XCTest
@testable import MonochromeKit

final class ArtworkSizingTests: XCTestCase {
    func testDeezerCoversAreRequestedAtTheSizeShown() {
        let xl = URL(string: "https://cdn-images.dzcdn.net/images/cover/5718f7c81c27e0b2417e2a4c45224f8a/1000x1000-000000-80-0-0.jpg")!
        XCTAssertEqual(ArtworkSizing.url(xl, size: 120).absoluteString,
                       "https://cdn-images.dzcdn.net/images/cover/5718f7c81c27e0b2417e2a4c45224f8a/120x120-000000-80-0-0.jpg")
        let other = URL(string: "https://example.com/a/1000x1000-000000-80-0-0.jpg")!
        XCTAssertEqual(ArtworkSizing.url(other, size: 120), other)
        let odd = URL(string: "https://cdn-images.dzcdn.net/images/cover/abc/cover.jpg")!
        XCTAssertEqual(ArtworkSizing.url(odd, size: 120), odd)
    }

    func testBuckets() {
        XCTAssertEqual(ArtworkSizing.bucket(for: 48 * 3), 250)
        XCTAssertEqual(ArtworkSizing.bucket(for: 100), 120)
        XCTAssertEqual(ArtworkSizing.bucket(for: 2400), 1000)
    }
}
