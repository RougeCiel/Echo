import XCTest
@testable import EchoKit

final class MixCacheTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 3600

    private func url() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("personal-mixes.json")
    }

    private func mix(_ kind: PersonalMix.Kind?) -> GeneratedMix {
        GeneratedMix(id: kind?.rawValue ?? "wish", kind: kind, request: kind?.request ?? MixRequest(mood: .focus, genres: ["98"]),
                     title: kind?.title ?? "Concentration · Classique",
                     tracks: [mixTrack("1", artist: "a"), mixTrack("2", artist: "b", duration: 0)],
                     leadArtists: ["Artist a", "Artist b"], notes: kind == nil ? [.widenedStyles, .fewerNew] : [],
                     period: kind.map { PersonalMix.period($0, now: now, calendar: MixWorld.calendar) } ?? "",
                     reroll: 2, inputKey: kind == .fresh ? "r1,r2" : "", generatedAt: now)
    }

    func testRoundTrip() throws {
        let cache = MixCache(mixes: PersonalMix.Kind.allCases.map { mix($0) }, lastWish: mix(nil),
                             removed: ["energy": ["artist a|song 1": now]])
        let url = url()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try cache.save(to: url) // creates the folder
        let loaded = MixCache.load(from: url)
        XCTAssertEqual(loaded.mixes, cache.mixes)
        XCTAssertEqual(loaded.lastWish, cache.lastWish)
        XCTAssertEqual(loaded.removed, cache.removed)
        XCTAssertEqual(loaded.mix(.fresh)?.inputKey, "r1,r2")
        XCTAssertEqual(loaded.mix(.energy)?.request?.familiarity, .known)
        XCTAssertEqual(loaded.lastWish?.tracks.last?.duration, 0)
    }

    func testCorruptOrUnknownKindLoadsEmpty() throws {
        let url = url()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertTrue(MixCache.load(from: url).mixes.isEmpty, "no file")

        try MixCache(mixes: [mix(.onRepeat)]).save(to: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains(#""kind":"onRepeat""#))
        try Data(text.replacingOccurrences(of: #""kind":"onRepeat""#, with: #""kind":"later""#).utf8).write(to: url)
        let unknown = MixCache.load(from: url)
        XCTAssertTrue(unknown.mixes.isEmpty && unknown.lastWish == nil && unknown.removed.isEmpty)

        try Data("{\"mixes\": [".utf8).write(to: url)
        XCTAssertTrue(MixCache.load(from: url).mixes.isEmpty)
    }

    func testRemovalsExpireAfter30Days() {
        let cache = MixCache(removed: [
            "energy": ["old": now.addingTimeInterval(-31 * day), "recent": now.addingTimeInterval(-29 * day)],
            "chill": ["gone": now.addingTimeInterval(-40 * day)],
        ])
        let pruned = cache.pruned(now: now)
        XCTAssertEqual(pruned.removed, ["energy": ["recent": now.addingTimeInterval(-29 * day)]])
        XCTAssertEqual(cache.removedKeys("energy", now: now), ["recent"])
        XCTAssertEqual(cache.removedKeys("chill", now: now), [])
        XCTAssertEqual(cache.removedKeys("favorites", now: now), [])
    }
}
