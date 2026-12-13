import XCTest
@testable import EchoKit

final class TasteTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 3600

    private func track(_ id: String, artist: String, release: String? = nil, title: String? = nil) -> Track {
        Track(id: id, title: title ?? "T\(id)", artists: [ArtistRef(id: artist, name: "A\(artist)")],
              releaseId: release, releaseTitle: release.map { "R\($0)" })
    }

    // MARK: Profile

    func testEmptyLibraryGivesAnEmptyProfile() {
        XCTAssertTrue(TasteEngine.profile(UserLibrary(), TasteSettings(), now: now).isEmpty)
    }

    func testRecentPlaysOutweighOldOnes() {
        var lib = UserLibrary()
        // 6 plays of "old" 120 days ago, 3 plays of "new" today.
        for i in 0..<6 { lib.recordPlay(track("o\(i)", artist: "old"), at: now.addingTimeInterval(-120 * day + Double(i))) }
        for i in 0..<3 { lib.recordPlay(track("n\(i)", artist: "new"), at: now.addingTimeInterval(-Double(i))) }
        let profile = TasteEngine.profile(lib, TasteSettings(), now: now)
        XCTAssertEqual(profile.topArtists(2).map(\.id), ["new", "old"])
    }

    func testLikesFollowsAndPicksCount() {
        var lib = UserLibrary()
        lib.recordPlay(track("p", artist: "played"), at: now)
        lib.toggleLike(track("l", artist: "liked"), at: now)
        lib.toggleFollow(FollowedArtist(id: "followed", name: "F"), at: now)
        var settings = TasteSettings()
        settings.toggle(artist: ArtistRef(id: "picked", name: "P"))
        let ids = TasteEngine.profile(lib, settings, now: now).topArtists(4).map(\.id)
        XCTAssertEqual(ids, ["picked", "followed", "liked", "played"])
    }

    func testSkipsLowerAnArtistAndHiddenArtistsDisappear() {
        var lib = UserLibrary()
        for i in 0..<3 { lib.recordPlay(track("a\(i)", artist: "a"), at: now.addingTimeInterval(-Double(i))) }
        for i in 0..<2 { lib.recordPlay(track("b\(i)", artist: "b"), at: now.addingTimeInterval(-Double(i))) }
        var settings = TasteSettings()
        settings.recordSkip(track("a9", artist: "a"), at: now)
        XCTAssertEqual(TasteEngine.profile(lib, settings, now: now).topArtists(2).map(\.id), ["b", "a"])
        settings.hide(ArtistRef(id: "b", name: "Ab"))
        XCTAssertEqual(TasteEngine.profile(lib, settings, now: now).topArtists(2).map(\.id), ["a"])
    }

    func testGenresComeFromReleasesAndArtists() {
        var lib = UserLibrary()
        for i in 0..<5 { lib.recordPlay(track("r\(i)", artist: "rapper", release: "r1"), at: now.addingTimeInterval(-Double(i))) }
        lib.recordPlay(track("x", artist: "rocker", release: "r2"), at: now)
        // Followed, never played: placed by its own genre.
        lib.toggleFollow(FollowedArtist(id: "jazzman", name: "J"), at: now)
        var settings = TasteSettings()
        settings.learn(release: "r1", genre: "116")
        settings.learn(release: "r2", genre: "152")
        settings.learn(artist: "jazzman", genre: "129")
        let genres = TasteEngine.profile(lib, settings, now: now).topGenres(3)
        XCTAssertEqual(genres, ["116", "129", "152"])
    }

    func testAPlayOfAnUnclassifiedReleaseTakesTheArtistsGenre() {
        var lib = UserLibrary()
        lib.recordPlay(track("a", artist: "x", release: "known"), at: now)
        lib.recordPlay(track("b", artist: "x", release: "unknown"), at: now.addingTimeInterval(-1))
        var settings = TasteSettings()
        settings.learn(release: "known", genre: "113")
        let profile = TasteEngine.profile(lib, settings, now: now)
        XCTAssertEqual(profile.genres.count, 1)
        XCTAssertEqual(profile.genres.first?.item, "113")
        XCTAssertEqual(profile.genres.first?.share ?? 0, 1, accuracy: 0.001)
    }

    func testAPickedGenreShowsEvenWithALongHistory() {
        var lib = UserLibrary()
        for i in 0..<100 { lib.recordPlay(track("r\(i)", artist: "a\(i % 5)", release: "r"), at: now.addingTimeInterval(-Double(i) * 3600)) }
        var settings = TasteSettings()
        settings.learn(release: "r", genre: "116")
        settings.toggle(genre: "129")
        let profile = TasteEngine.profile(lib, settings, now: now)
        XCTAssertEqual(profile.topGenres(2), ["116", "129"])
        XCTAssertGreaterThan(profile.share(ofGenre: "129"), 0.09)
    }

    // MARK: Playlists of others

    func testSourcedPlaylistWeighsAtMostTwentyTracks() throws {
        var lib = UserLibrary()
        let deezer = (0..<200).map { track("x\($0)", artist: "x") }
        lib.save(CatalogPlaylist(id: "1", title: "Top", curator: nil, trackCount: 200, pictureURL: nil), tracks: deezer, at: now)
        for i in 0..<30 { lib.recordPlay(track("y\(i)", artist: "y"), at: now.addingTimeInterval(-Double(i))) }
        let profile = TasteEngine.profile(lib, TasteSettings(), now: now)
        XCTAssertEqual(profile.topArtists(2).map(\.id), ["y", "x"])
        let x = try XCTUnwrap(profile.artists.first { $0.item.id == "x" })
        XCTAssertEqual(x.score, TasteEngine.Weight.inPlaylist * TasteEngine.Weight.sourcedPlaylistTracks, accuracy: 0.001)
        // A saved mix counts the same way.
        var mixes = UserLibrary()
        mixes.createPlaylist(named: "Énergie", tracks: deezer, source: PlaylistSource(mix: "energy"), at: now)
        let small = TasteEngine.profile(mixes, TasteSettings(), now: now).artists.first?.score ?? 0
        XCTAssertEqual(small, 16, accuracy: 0.001)
    }

    func testHandMadePlaylistWeightUnchanged() throws {
        var lib = UserLibrary()
        lib.createPlaylist(named: "Mine", tracks: (0..<200).map { track("x\($0)", artist: "x") }, at: now)
        for i in 0..<30 { lib.recordPlay(track("y\(i)", artist: "y"), at: now.addingTimeInterval(-Double(i))) }
        let profile = TasteEngine.profile(lib, TasteSettings(), now: now)
        XCTAssertEqual(profile.topArtists(2).map(\.id), ["x", "y"])
        XCTAssertEqual(try XCTUnwrap(profile.artists.first).score, 200 * TasteEngine.Weight.inPlaylist, accuracy: 0.001)
        // A small saved catalog playlist counts in full.
        var small = UserLibrary()
        small.save(CatalogPlaylist(id: "1", title: "Top", curator: nil, trackCount: 5, pictureURL: nil),
                   tracks: (0..<5).map { track("x\($0)", artist: "x") }, at: now)
        XCTAssertEqual(TasteEngine.profile(small, TasteSettings(), now: now).artists.first?.score ?? 0,
                       5 * TasteEngine.Weight.inPlaylist, accuracy: 0.001)
    }

    func testGenreIndexOrder() {
        var lib = UserLibrary()
        // Artist "a": mostly Rock releases, one Dance.
        for i in 0..<3 { lib.recordPlay(track("r\(i)", artist: "a", release: "rock"), at: now.addingTimeInterval(-Double(i))) }
        lib.recordPlay(track("d", artist: "a", release: "dance"), at: now)
        var settings = TasteSettings()
        settings.learn(release: "rock", genre: "152")
        settings.learn(release: "dance", genre: "113")
        settings.learn(release: "rap", genre: "116")
        settings.learn(release: "none", genre: nil)
        settings.learn(artist: "a", genre: "129")
        settings.learn(artist: "b", genre: "98")
        settings.learn(artist: "c", genre: nil)
        let index = GenreIndex(lib, settings, now: now)
        // The release's own genre first.
        XCTAssertEqual(index.genre(of: track("1", artist: "a", release: "rap")), "116")
        // "" is no genre: then the artist's releases, before the artist's own genre.
        XCTAssertEqual(index.genre(of: track("2", artist: "a", release: "none")), "152")
        XCTAssertEqual(index.genre(of: track("3", artist: "a", release: "unknown")), "152")
        XCTAssertEqual(index.genre(of: track("4", artist: "a")), "152")
        XCTAssertEqual(index.genre(ofArtist: "a"), "152")
        // Without releases: the artist's own genre.
        XCTAssertEqual(index.genre(of: track("5", artist: "b", release: "none")), "98")
        XCTAssertNil(index.genre(ofArtist: "c"))
        XCTAssertNil(index.genre(of: track("6", artist: "z")))
        XCTAssertNil(index.genre(of: Track(id: "7", title: "No artist", artists: [])))
    }

    // MARK: Shelves

    func testRediscoverKeepsLovedSongsNotHeardForAMonth() {
        var lib = UserLibrary()
        let old = now.addingTimeInterval(-60 * day)
        // Played 3 times two months ago (each play outside the merge window).
        for i in 0..<3 { lib.recordPlay(track("loop", artist: "a"), at: old.addingTimeInterval(Double(i) * 3600)) }
        // Liked two months ago, never played since.
        lib.toggleLike(track("liked", artist: "b"), at: old)
        // Liked, but played yesterday: not forgotten.
        lib.toggleLike(track("fresh", artist: "c"), at: old)
        lib.recordPlay(track("fresh", artist: "c"), at: now.addingTimeInterval(-day))
        // Played once long ago: not loved.
        lib.recordPlay(track("once", artist: "d"), at: old)
        let ids = TasteEngine.rediscover(lib, now: now).map(\.id)
        XCTAssertEqual(Set(ids), ["loop", "liked"])
    }

    func testHeavyRotationCountsReleasesOfTheMonth() {
        var lib = UserLibrary()
        for i in 0..<3 { lib.recordPlay(track("a\(i)", artist: "x", release: "A"), at: now.addingTimeInterval(-Double(i) * 60)) }
        for i in 0..<2 { lib.recordPlay(track("b\(i)", artist: "y", release: "B"), at: now.addingTimeInterval(-Double(i) * 60)) }
        lib.recordPlay(track("c", artist: "z", release: "C"), at: now)
        for i in 0..<4 { lib.recordPlay(track("d\(i)", artist: "w", release: "D"), at: now.addingTimeInterval(-90 * day - Double(i))) }
        let releases = TasteEngine.heavyRotation(lib, now: now)
        XCTAssertEqual(releases.map(\.id), ["A", "B"])
        XCTAssertEqual(releases.first?.title, "RA")
    }

    func testGenresAreOrderedByTaste() {
        let genres = ["1", "2", "3", "4"].map { Genre(id: $0, name: $0, pictureURL: nil) }
        let profile = TasteProfile(artists: [], genres: [
            .init(item: "3", score: 5, share: 0.6), .init(item: "9", score: 2, share: 0.3), .init(item: "2", score: 1, share: 0.1),
        ])
        XCTAssertEqual(TasteEngine.ordered(genres, by: profile).map(\.id), ["3", "2", "1", "4"])
    }

    func testReleasesAndArtistsToClassify() {
        var lib = UserLibrary()
        for i in 0..<3 { lib.recordPlay(track("a\(i)", artist: "x", release: "A"), at: now.addingTimeInterval(-Double(i))) }
        lib.recordPlay(track("b", artist: "y", release: "B"), at: now)
        lib.toggleFollow(FollowedArtist(id: "f", name: "F"), at: now)
        var settings = TasteSettings()
        XCTAssertEqual(TasteEngine.releasesToClassify(lib, settings, now: now, limit: 5), ["A", "B"])
        settings.learn(release: "A", genre: "116")
        settings.learn(release: "B", genre: nil)
        XCTAssertEqual(TasteEngine.releasesToClassify(lib, settings, now: now, limit: 5), [])
        // "y"'s only release has no genre: it and the followed artist need theirs.
        XCTAssertEqual(Set(TasteEngine.artistsToClassify(lib, settings, now: now, limit: 5)), ["f", "y"])
    }

    // MARK: Settings

    func testSettingsRoundTripAndReset() throws {
        var settings = TasteSettings()
        settings.toggle(genre: "116")
        settings.toggle(artist: ArtistRef(id: "a", name: "A"), genre: "116")
        settings.hide(ArtistRef(id: "b", name: "B"))
        settings.recordSkip(track("t", artist: "c"), at: now)
        settings.learn(release: "r", genre: "152")
        settings.setupDone = true
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("taste-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try settings.save(to: url)
        var loaded = TasteSettings.load(from: url)
        XCTAssertEqual(loaded, settings)
        loaded.reset()
        XCTAssertTrue(loaded.genres.isEmpty && loaded.artists.isEmpty && loaded.hiddenArtists.isEmpty && loaded.skips.isEmpty)
        XCTAssertFalse(loaded.setupDone)
        XCTAssertEqual(loaded.releaseGenres["r"], "152")
        XCTAssertEqual(loaded.artistGenres["a"], "116")
    }

    func testPickingAHiddenArtistShowsItAgain() {
        var settings = TasteSettings()
        settings.hide(ArtistRef(id: "a", name: "A"))
        settings.toggle(artist: ArtistRef(id: "a", name: "A"))
        XCTAssertFalse(settings.isHidden(artist: "a"))
        XCTAssertTrue(settings.isPicked(artist: "a"))
    }
}
