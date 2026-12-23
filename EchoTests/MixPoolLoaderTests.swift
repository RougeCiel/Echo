import XCTest
@testable import EchoKit

/// A catalog that records its calls, how many run at once, and fails or
/// lingers on demand.
private actor FakeCatalog: MusicCatalog {
    enum Call: Hashable { case moodRadio(String), chart(String), artistRadio(String), release(String), genre(String), facts(String) }

    private(set) var calls: [Call] = []
    private(set) var maxInFlight = 0
    private var inFlight = 0
    private let delay: Duration
    private let failing: Set<Call>

    init(delay: Duration = .zero, failing: Set<Call> = []) {
        self.delay = delay
        self.failing = failing
    }

    private func record(_ call: Call) async throws {
        calls.append(call)
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        defer { inFlight -= 1 }
        if delay > .zero { try await Task.sleep(for: delay) }
        if failing.contains(call) { throw URLError(.notConnectedToInternet) }
    }

    private func tracks(_ prefix: String, _ n: Int = 3) -> [Track] {
        (0..<n).map { Track(id: "\(prefix)-\($0)", title: "\(prefix) \($0)", artists: [ArtistRef(id: "a\($0)", name: "A\($0)")]) }
    }

    func search(_ query: String) async throws -> SearchResults { .empty }
    func artist(id: String) async throws -> Artist { throw URLError(.badURL) }

    func radioTracks(id: String) async throws -> [Track] {
        try await record(.moodRadio(id))
        return tracks("mood\(id)")
    }

    func chartTracks(genreId: String) async throws -> [Track] {
        try await record(.chart(genreId))
        return tracks("chart\(genreId)")
    }

    func radio(artistId: String) async throws -> [Track] {
        try await record(.artistRadio(artistId))
        return tracks("radio\(artistId)")
    }

    func release(id: String) async throws -> Release {
        try await record(.release(id))
        let listed = Track(id: "\(id)-1", title: "One", artists: [ArtistRef(id: "x", name: "X")], releaseId: id, trackNumber: 1)
        let bare = Track(id: "\(id)-2", title: "Two", artists: [ArtistRef(id: "x", name: "X")], trackNumber: 2)
        return Release(id: id, title: "Album \(id)", artists: [ArtistRef(id: "x", name: "X")], kind: .ep,
                       releaseDate: Date(timeIntervalSince1970: 1_800_000_000), tracks: [listed, bare], genreId: "106")
    }

    func genreId(ofRelease id: String) async throws -> String? {
        try await record(.genre(id))
        return id == "none" ? nil : "g\(id)"
    }

    func audioFacts(trackId: String) async throws -> TrackAudioFacts {
        try await record(.facts(trackId))
        return TrackAudioFacts(bpm: Double(trackId), gain: -5)
    }
}

final class MixPoolLoaderTests: XCTestCase {
    private let dp = ArtistRef(id: "27", name: "Daft Punk")

    private var plan: MixFetchPlan {
        MixFetchPlan(sources: [.moodRadio(id: "37121", energy: 0.25), .genreChart("129"), .artistRadio(dp), .release("302127")])
    }

    func testExactlyPlannedCalls() async throws {
        let catalog = FakeCatalog()
        let loaded = await MixPoolLoader(catalog: catalog, interval: .zero).load(plan)
        let pool = try XCTUnwrap(loaded)
        let calls = await catalog.calls
        XCTAssertEqual(calls.count, 4)
        XCTAssertEqual(Set(calls), [.moodRadio("37121"), .chart("129"), .artistRadio("27"), .release("302127")])
        XCTAssertEqual(pool.sources, 4)
        XCTAssertEqual(pool.failed, 0)
        XCTAssertEqual(plan.requestCount, 5)
        XCTAssertEqual(plan.inputKey, "302127")
        // In the plan's order, whatever order the calls came back in.
        XCTAssertEqual(pool.candidates.map(\.track.id).first, "mood37121-0")
        XCTAssertEqual(pool.candidates.map(\.track.id).last, "302127-2")
    }

    func testWidthLimit() async throws {
        let sources = (0..<6).map { MixFetchPlan.Source.genreChart("\($0)") }
        let catalog = FakeCatalog(delay: .milliseconds(30))
        let start = ContinuousClock.now
        _ = await MixPoolLoader(catalog: catalog, width: 2, interval: .milliseconds(60)).load(MixFetchPlan(sources: sources))
        let elapsed = ContinuousClock.now - start
        let peak = await catalog.maxInFlight
        XCTAssertEqual(peak, 2)
        // 3 batches, the first two taking 60 ms at least each.
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(150))

        let wide = FakeCatalog(delay: .milliseconds(30))
        _ = await MixPoolLoader(catalog: wide, width: 3, interval: .zero).load(MixFetchPlan(sources: sources))
        let widePeak = await wide.maxInFlight
        XCTAssertEqual(widePeak, 3)
    }

    func testFailedSourceSkipped() async throws {
        let catalog = FakeCatalog(failing: [.chart("129")])
        let loaded = await MixPoolLoader(catalog: catalog, interval: .zero).load(plan)
        let pool = try XCTUnwrap(loaded)
        XCTAssertEqual(pool.failed, 1)
        XCTAssertFalse(pool.isDegraded)
        XCTAssertFalse(pool.candidates.contains { $0.genre == "129" })
        XCTAssertTrue(pool.candidates.contains { $0.radioOf == "27" })
    }

    func testAllFailedIsDegraded() async throws {
        let catalog = FakeCatalog(failing: [.moodRadio("37121"), .chart("129"), .artistRadio("27"), .release("302127")])
        let loaded = await MixPoolLoader(catalog: catalog, interval: .zero).load(plan)
        let pool = try XCTUnwrap(loaded)
        XCTAssertTrue(pool.isDegraded)
        XCTAssertTrue(pool.candidates.isEmpty)
        // Nothing planned is not a failure.
        let empty = await MixPoolLoader(catalog: catalog).load(MixFetchPlan())
        let none = try XCTUnwrap(empty)
        XCTAssertFalse(none.isDegraded)
    }

    func testCancellationReturnsNil() async throws {
        // Cancelled while calls are running.
        let slow = FakeCatalog(delay: .milliseconds(300))
        let loading = Task { await MixPoolLoader(catalog: slow, interval: .zero).load(plan) }
        try await Task.sleep(for: .milliseconds(40))
        loading.cancel()
        let pool = await loading.value
        XCTAssertNil(pool)

        // Cancelled while waiting between batches: nothing more is asked.
        let fast = FakeCatalog()
        let pacing = Task { await MixPoolLoader(catalog: fast, width: 1, interval: .seconds(2)).load(plan) }
        try await Task.sleep(for: .milliseconds(100))
        pacing.cancel()
        let paced = await pacing.value
        XCTAssertNil(paced)
        let asked = await fast.calls.count
        XCTAssertEqual(asked, 1)

        let lookups = Task { await MixPoolLoader(catalog: slow, interval: .zero).genres(ofReleases: ["1", "2", "3"]) }
        try await Task.sleep(for: .milliseconds(40))
        lookups.cancel()
        let genres = await lookups.value
        XCTAssertNil(genres)
    }

    func testCandidatesTagged() async throws {
        let loaded = await MixPoolLoader(catalog: FakeCatalog(), interval: .zero).load(plan)
        let pool = try XCTUnwrap(loaded)
        let mood = pool.candidates.filter { $0.track.id.hasPrefix("mood") }
        XCTAssertEqual(mood.count, 3)
        XCTAssertTrue(mood.allSatisfy { $0.mood == MoodHint(energy: 0.25, confidence: 0.5) && $0.genre == nil && $0.radioOf == nil })
        let chart = pool.candidates.filter { $0.track.id.hasPrefix("chart") }
        XCTAssertTrue(chart.allSatisfy { $0.genre == "129" && $0.mood == nil })
        let radio = pool.candidates.filter { $0.track.id.hasPrefix("radio") }
        XCTAssertTrue(radio.allSatisfy { $0.radioOf == "27" && $0.genre == nil })
        let release = pool.candidates.filter { $0.track.id.hasPrefix("302127") }
        XCTAssertEqual(release.count, 2)
        XCTAssertTrue(release.allSatisfy {
            $0.releaseDate == Date(timeIntervalSince1970: 1_800_000_000) && $0.releaseKind == .ep && $0.genre == "106"
                && $0.track.releaseId == "302127"
        })
        XCTAssertEqual(release.last?.track.releaseTitle, "Album 302127")
    }

    func testGenresOfReleases() async throws {
        let catalog = FakeCatalog(failing: [.genre("bad")])
        let looked = await MixPoolLoader(catalog: catalog, interval: .zero).genres(ofReleases: ["1", "none", "bad", "1", ""])
        let genres = try XCTUnwrap(looked)
        XCTAssertEqual(genres.count, 2)
        XCTAssertEqual(genres["1"], .some("g1"))
        XCTAssertEqual(genres["none"], .some(nil), "no genre is an answer")
        XCTAssertNil(genres["bad"], "a failed lookup is not")
        let asked = await catalog.calls.count
        XCTAssertEqual(asked, 3)
    }

    func testAudioFactsOfDeezerTracksOnly() async throws {
        let catalog = FakeCatalog(failing: [.facts("130")])
        let looked = await MixPoolLoader(catalog: catalog, interval: .zero)
            .audioFacts(ofTracks: ["120", "yt:abc", "120", "130", "", "0"])
        let facts = try XCTUnwrap(looked)
        XCTAssertEqual(facts["120"], TrackAudioFacts(bpm: 120, gain: -5))
        XCTAssertEqual(facts["0"], TrackAudioFacts(bpm: nil, gain: -5), "Deezer's 0 is no tempo")
        XCTAssertNil(facts["130"], "a failed lookup is asked again later")
        let asked = await catalog.calls
        XCTAssertEqual(Set(asked), [.facts("120"), .facts("130"), .facts("0")], "other sources' ids and doubles are not asked")
        XCTAssertEqual(asked.count, 3)

        let slow = FakeCatalog(delay: .milliseconds(300))
        let lookups = Task { await MixPoolLoader(catalog: slow, interval: .zero).audioFacts(ofTracks: ["1", "2", "3"]) }
        try await Task.sleep(for: .milliseconds(40))
        lookups.cancel()
        let cancelled = await lookups.value
        XCTAssertNil(cancelled)
    }
}
