import MonochromeKit
import XCTest

final class UploadPolicyTests: XCTestCase {
    func testNothingSentUnlessSharingIsOn() {
        XCTAssertFalse(UploadPolicy.sharesByDefault)
        let wifi = UploadPolicy.Network(isExpensive: false, isConstrained: false)
        XCTAssertFalse(UploadPolicy.decide(network: wifi, shares: false, allowOnExpensive: true, rateLimitKiB: 0).uploadsAllowed)
    }

    func testWiFiUploadsUnderTheLimit() {
        let d = UploadPolicy.decide(network: .init(isExpensive: false, isConstrained: false), shares: true, allowOnExpensive: false, rateLimitKiB: 128)
        XCTAssertTrue(d.uploadsAllowed)
        XCTAssertEqual(d.rateLimit, 128 * 1024)
    }

    func testCellularUploadsNothingUnlessAllowed() {
        let cellular = UploadPolicy.Network(isExpensive: true, isConstrained: false)
        XCTAssertFalse(UploadPolicy.decide(network: cellular, shares: true, allowOnExpensive: false, rateLimitKiB: 0).uploadsAllowed)
        XCTAssertTrue(UploadPolicy.decide(network: cellular, shares: true, allowOnExpensive: true, rateLimitKiB: 0).uploadsAllowed)
    }

    func testLowDataModeUploadsNothingEvenIfAllowed() {
        let lowData = UploadPolicy.Network(isExpensive: false, isConstrained: true)
        XCTAssertFalse(UploadPolicy.decide(network: lowData, shares: true, allowOnExpensive: true, rateLimitKiB: 64).uploadsAllowed)
    }

    func testNoLimitAndChoices() {
        XCTAssertEqual(UploadPolicy.decide(network: .init(isExpensive: false, isConstrained: false), shares: true, allowOnExpensive: false, rateLimitKiB: 0).rateLimit, 0)
        XCTAssertTrue(UploadPolicy.rateLimitChoices.contains(UploadPolicy.defaultRateLimitKiB))
        XCTAssertEqual(UploadPolicy.defaultRateLimitKiB, UploadPolicy.rateLimitChoices.filter { $0 > 0 }.min())
        XCTAssertTrue(UploadPolicy.rateLimitChoices.allSatisfy { $0 == 0 || $0 >= 16 })
    }
}
