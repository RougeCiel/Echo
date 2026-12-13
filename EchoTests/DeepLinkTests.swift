import XCTest
@testable import EchoKit

final class DeepLinkTests: XCTestCase {
    private func link(_ s: String) -> DeepLink? { DeepLink(url: URL(string: s)!) }

    func testAppLinks() {
        XCTAssertEqual(link("echo://album/302127"), .album("302127"))
        XCTAssertEqual(link("monochrome://artist/27"), .artist("27"))
        XCTAssertEqual(link("ECHO://track/3135556"), .track("3135556"))
        XCTAssertEqual(link("echo://search?q=daft%20punk"), .search("daft punk"))
        XCTAssertNil(link("echo://album/abc"))
        XCTAssertNil(link("echo://album"))
        XCTAssertEqual(link("echo://playlist/1109890291"), .playlist("1109890291"))
        XCTAssertNil(link("echo://playlist/abc"))
        XCTAssertNil(link("echo://search?q="))
    }

    func testDeezerLinks() {
        XCTAssertEqual(link("https://www.deezer.com/album/302127"), .album("302127"))
        XCTAssertEqual(link("https://www.deezer.com/fr/artist/27?utm_source=x"), .artist("27"))
        XCTAssertEqual(link("https://deezer.com/en/track/3135556"), .track("3135556"))
        XCTAssertEqual(link("https://www.deezer.com/fr/playlist/1109890291"), .playlist("1109890291"))
        XCTAssertNil(link("https://www.deezer.com/fr/show/1"))
        XCTAssertNil(link("https://www.notdeezer.com/album/1"))
        XCTAssertNil(link("https://example.com/album/1"))
    }

    func testPastedText() {
        XCTAssertEqual(DeepLink(text: "  https://www.deezer.com/fr/album/302127\n"), .album("302127"))
        XCTAssertEqual(DeepLink(text: "www.deezer.com/artist/27"), .artist("27"))
        XCTAssertNil(DeepLink(text: "daft punk"))
        XCTAssertNil(DeepLink(text: "justice"))
    }

    func testRoundTripAndSharing() {
        for l in [DeepLink.album("1"), .artist("2"), .track("3"), .playlist("4"), .search("a b")] {
            XCTAssertEqual(DeepLink(url: l.url), l)
        }
        XCTAssertEqual(DeepLink.album("302127").webURL?.absoluteString, "https://www.deezer.com/album/302127")
        XCTAssertEqual(DeepLink.album("302127").webURL.flatMap(DeepLink.init(url:)), .album("302127"))
        XCTAssertEqual(DeepLink.playlist("4").webURL?.absoluteString, "https://www.deezer.com/playlist/4")
        XCTAssertNil(DeepLink.search("x").webURL)
    }
}
