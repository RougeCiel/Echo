import XCTest
@testable import EchoKit

final class DownloadsExchangeTests: XCTestCase {
    private var folder: URL!
    private var mac: URL { folder.appendingPathComponent("mac") }
    private var phone: URL { folder.appendingPathComponent("phone") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func track(_ id: String) -> Track {
        Track(id: id, title: "T\(id)", artists: [], releaseId: "r", artworkURL: nil, duration: 200)
    }
    private func release(_ files: [(String, String)], id: String = "r") -> OfflineRelease {
        OfflineRelease(release: Release(id: id, title: "R", artists: [], artworkURL: nil), infoHash: "h", torrentName: "n",
                       tracks: files.map { OfflineTrack(track: track($0.0), path: $0.1) }, bytes: 0)
    }
    @discardableResult
    private func write(_ path: String, _ count: Int, in directory: URL? = nil) throws -> Data {
        let data = Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
        let url = (directory ?? mac).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return data
    }
    private func part(_ path: String, _ offset: Int64 = 0) throws -> Data {
        try JSONEncoder().encode(DownloadsExchange.Request(downloads: .part(path: path, offset: offset)))
    }

    func testAListingHoldsOnlyTheFilesThatAreThere() throws {
        try write("h/1.m4a", 10)
        let library = OfflineLibrary(releases: [release([("1", "h/1.m4a"), ("2", "h/2.m4a")]), release([("3", "x/3.m4a")], id: "gone")])
        let reply = try XCTUnwrap(DownloadsExchange.reply(to: XCTUnwrap(DownloadsExchange.listRequest), library: library, directory: mac))
        let listing = try XCTUnwrap(DownloadsExchange.listing(from: reply))
        XCTAssertEqual(listing.releases.map(\.id), ["r"])
        XCTAssertEqual(listing.releases[0].tracks.map(\.track.id), ["1"])
        XCTAssertEqual(listing.sizes, ["h/1.m4a": 10])
    }

    func testAFileOfSeveralPartsArrivesWhole() async throws {
        let size = DownloadsExchange.partSize * 2 + 123
        let data = try write("h/1.flac", size), library = OfflineLibrary(releases: [release([("1", "h/1.flac")])])
        let file = phone.appendingPathComponent("new")
        var asked = 0, last: Int64 = 0
        try await DownloadsExchange.fetch("h/1.flac", to: file, pause: .zero, progress: { last = $0 }) { request in
            asked += 1
            // Lost once on the way: asked again.
            return asked == 2 ? nil : DownloadsExchange.reply(to: request, library: library, directory: self.mac)
        }
        XCTAssertEqual(try Data(contentsOf: file), data)
        XCTAssertEqual(asked, 4)
        XCTAssertEqual(last, Int64(size))
    }

    func testAFileReplacedOnTheWayIsNotKept() async throws {
        let size = DownloadsExchange.partSize + 5
        try write("h/1.flac", size)
        let library = OfflineLibrary(releases: [release([("1", "h/1.flac")])]), file = phone.appendingPathComponent("new")
        do {
            try await DownloadsExchange.fetch("h/1.flac", to: file, pause: .zero) { request in
                let reply = DownloadsExchange.reply(to: request, library: library, directory: self.mac)
                try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: self.mac.appendingPathComponent("h/1.flac").path)
                return reply
            }
            XCTFail("kept")
        } catch DownloadsExchange.Failure.changed {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testADeviceThatLeavesIsAnError() async throws {
        let file = phone.appendingPathComponent("new")
        do {
            try await DownloadsExchange.fetch("h/1.flac", to: file, pause: .zero) { _ in nil }
            XCTFail("kept")
        } catch DownloadsExchange.Failure.lost {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    /// Nothing but the downloads leaves the device, and nothing lands outside their folder.
    func testPathsThatLeadElsewhereAreRefused() throws {
        try write("h/1.m4a", 10)
        try write("library.json", 10)
        try write("h/secret.txt", 10)
        let bad = ["../library.json", "h/../library.json", "/etc/passwd", "library.json", "h//1.m4a", "h/./1.m4a", ".incoming/x", "", "h/"]
        let library = OfflineLibrary(releases: [release([("1", "h/1.m4a")] + bad.map { ("bad", $0) })])
        XCTAssertNotNil(DownloadsExchange.reply(to: try part("h/1.m4a"), library: library, directory: mac))
        XCTAssertNil(DownloadsExchange.reply(to: try part("h/secret.txt"), library: library, directory: mac))
        XCTAssertNil(DownloadsExchange.reply(to: try part("h/1.m4a", -1), library: library, directory: mac))
        for path in bad { XCTAssertNil(DownloadsExchange.reply(to: try part(path), library: library, directory: mac), path) }
        let sent = DownloadsExchange.Listing(releases: library.releases, sizes: Dictionary(uniqueKeysWithValues: (bad + ["h/1.m4a"]).map { ($0, 10) }))
        let listing = try XCTUnwrap(DownloadsExchange.listing(from: JSONEncoder().encode(sent)))
        XCTAssertEqual(listing.releases[0].tracks.map(\.path), ["h/1.m4a"])
        XCTAssertTrue(DownloadsExchange.isSafe("h/...And Justice for All (1988)/01 Blackened.flac"))
    }

    /// The three kinds of requests go through the same door.
    func testTheRequestsAreNotTakenForOneAnother() throws {
        let analyses = DJAnalyses(directory: folder.appendingPathComponent("analyses"))
        let list = try XCTUnwrap(DownloadsExchange.listRequest), dj = try XCTUnwrap(DJAnalysesExchange.request(for: analyses, limit: 0))
        XCTAssertNil(DJAnalysesExchange.reply(to: list, from: analyses))
        XCTAssertNil(DownloadsExchange.reply(to: dj, library: OfflineLibrary(), directory: mac))
        let snapshot = try SyncSnapshot(deviceId: "a", deviceName: "b", platform: "Mac", library: UserLibrary(), stats: ListeningStats(),
                                        taste: nil, tasteUpdatedAt: nil).encoded()
        XCTAssertNil(DownloadsExchange.reply(to: snapshot, library: OfflineLibrary(), directory: mac))
        XCTAssertNil(DownloadsExchange.listing(from: snapshot))
    }

    func testOnlyWhatIsNeitherKeptNorDeletedHereIsWanted() {
        let wanted = DownloadsExchange.wanted(of: [release([("1", "h/1"), ("2", "h/2"), ("3", "h/3")]), release([("2", "i/2")], id: "s")],
                                              kept: ["1"], declined: ["2"])
        XCTAssertEqual(wanted.map(\.release.id), ["r"])
        XCTAssertEqual(wanted.first?.tracks, ["3"])
        XCTAssertTrue(DownloadsExchange.wanted(of: [release([("1", "h/1")])], kept: [], declined: [DownloadsExchange.declining(release: "r")]).isEmpty)
    }

    func testAnotherTracksFileIsNotOverwritten() throws {
        try write("h/01 Intro.m4a", 10, in: phone)
        let library = OfflineLibrary(releases: [release([("1", "h/01 Intro.m4a")])])
        func place(_ path: String, _ size: Int64) -> (path: String, isHere: Bool) {
            DownloadsExchange.place(for: path, size: size, track: "9", library: library, directory: phone)
        }
        XCTAssertTrue(place("h/01 Intro.m4a", 10) == ("h/01 Intro.m4a", true))
        XCTAssertTrue(place("h/01 Intro.m4a", 11) == ("h/01 Intro (9).m4a", false))
        XCTAssertTrue(place("h/02 Next.m4a", 10) == ("h/02 Next.m4a", false))
    }
}
