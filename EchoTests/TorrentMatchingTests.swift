import XCTest
@testable import EchoKit

final class ReleaseNameParserTests: XCTestCase {
    func testFormats() {
        XCTAssertEqual(ReleaseNameParser.parse("Daft Punk - Discovery (2001) [FLAC] 88").format, .flac)
        XCTAssertEqual(ReleaseNameParser.parse("Daft Punk - Discovery (2001) Mp3 320kbps [PMEDIA]").format, .mp3)
        XCTAssertEqual(ReleaseNameParser.parse("Daft Punk - Discovery (2001) Mp3 320kbps [PMEDIA]").bitrate, 320)
        XCTAssertEqual(ReleaseNameParser.parse("Daft Punk - Discovery [iTunes Plus AAC M4A]").format, .aac)
        XCTAssertEqual(ReleaseNameParser.parse("Artist - Album (2019) [ALAC]").format, .alac)
        XCTAssertEqual(ReleaseNameParser.parse("Artist - Album [DSD64] SACD").format, .dsd)
        XCTAssertEqual(ReleaseNameParser.parse("Artist - Album (2020) [Opus 160]").format, .opus)
    }

    func testHiResAndYear() {
        let p = ReleaseNameParser.parse("Artist - Album (2013) [FLAC 24-96]")
        XCTAssertEqual(p.bitDepth, 24)
        XCTAssertEqual(p.sampleRate, 96)
        XCTAssertEqual(p.year, 2013)
        XCTAssertEqual(ReleaseNameParser.parse("Artist - Album [24bit Hi-Res] FLAC").bitDepth, 24)
        XCTAssertEqual(ReleaseNameParser.parse("[2001] Discovery - Daft Punk 144mb @ 320kbs").year, 2001)
    }

    func testFlags() {
        XCTAssertTrue(ReleaseNameParser.parse("Daft Punk - Discovery - 5.1 Surround Sound").isMultichannel)
        XCTAssertTrue(ReleaseNameParser.parse("Daft Punk - Discography (1997-2013) FLAC").isCollection)
        XCTAssertTrue(ReleaseNameParser.parse("Daft Punk - Discovery [Full Album] [320 kbps - one .mp3]").isSingleImage)
        XCTAssertTrue(ReleaseNameParser.parse("Artist - Album (Vinyl Rip 24-96)").isVinyl)
    }
}

final class ReleaseMatchingTests: XCTestCase {
    private func discovery() throws -> Release {
        try JSONDecoder().decode(Release.self, from: Fixture.data("release-discovery.json"))
    }

    func testRanksTheSeededFlacReleaseFirst() throws {
        let candidates = try ApibayProvider.parse(Fixture.data("apibay-discovery.json"))
        XCTAssertFalse(candidates.isEmpty)
        let ranked = ReleaseMatching.rank(candidates, for: try discovery())
        let best = try XCTUnwrap(ranked.first)
        XCTAssertEqual(best.candidate.parsed.format, .flac)
        XCTAssertTrue(best.candidate.name.contains("Discovery"))
        // No surround, no single-file image, no dead torrent among the ranked ones.
        XCTAssertFalse(ranked.contains { $0.candidate.parsed.isMultichannel })
        XCTAssertFalse(ranked.contains { $0.candidate.seeders == 0 })
        XCTAssertEqual(ranked.map(\.score), ranked.map(\.score).sorted(by: >))
    }

    func testQualityTargetOrdersFormats() throws {
        let r = try discovery()
        func c(_ name: String, _ hash: Character) -> TorrentCandidate {
            TorrentCandidate(name: "Daft Punk - Discovery (2001) " + name, infoHash: String(repeating: hash, count: 40),
                             size: 400_000_000, seeders: 50, leechers: 1, provider: "t")
        }
        let cd = c("[FLAC]", "A"), hiRes = c("[FLAC 24bit-96kHz]", "B"), mp3 = c("[MP3 320kbps]", "C")
        func order(_ p: ReleaseMatching.Preferences) -> [String] {
            ReleaseMatching.rank([mp3, hiRes, cd], for: r, preferences: p).map(\.candidate.infoHash.first!).map(String.init)
        }
        XCTAssertEqual(order(.init(target: .lossless)), ["A", "B", "C"])
        XCTAssertEqual(order(.init(target: .hiRes)), ["B", "A", "C"])
        XCTAssertEqual(order(.init(target: .high)), ["C", "A", "B"])
        XCTAssertEqual(order(.init(target: .high, losslessOnly: true)), ["A", "B"])
    }

    func testQualityPreferencesRoundTrip() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "quality-test"))
        defaults.removePersistentDomain(forName: "quality-test")
        XCTAssertEqual(ReleaseMatching.Preferences.stored(in: defaults), .init())
        let p = ReleaseMatching.Preferences(target: .hiRes, losslessOnly: true)
        p.save(to: defaults)
        XCTAssertEqual(ReleaseMatching.Preferences.stored(in: defaults), p)
    }

    func testRejectsOtherArtistsAndOtherAlbums() throws {
        let r = try discovery()
        let other = TorrentCandidate(name: "Justice - Cross (2007) [FLAC]", infoHash: String(repeating: "A", count: 40),
                                     size: 400_000_000, seeders: 200, leechers: 1, provider: "t")
        let otherAlbum = TorrentCandidate(name: "Daft Punk - Homework (1997) [FLAC]", infoHash: String(repeating: "B", count: 40),
                                          size: 400_000_000, seeders: 200, leechers: 1, provider: "t")
        XCTAssertTrue(ReleaseMatching.rank([other, otherAlbum], for: r).isEmpty)
    }

    func testRejectsAnArtistWhoseNameContainsTheArtist() {
        let justice = Release(id: "1", title: "Justice", artists: [ArtistRef(id: "j", name: "Justice")],
                              releaseDate: Date(timeIntervalSince1970: 1_180_000_000))
        func candidate(_ name: String, _ hash: String) -> TorrentCandidate {
            TorrentCandidate(name: name, infoHash: String(repeating: hash, count: 40), size: 300_000_000, seeders: 5, leechers: 0, provider: "t")
        }
        let ranked = ReleaseMatching.rank([
            candidate("(2024) Lone Justice - Viva Lone Justice [FLAC]", "A"),
            candidate("Justice - Justice (2007) [FLAC]", "B"),
            candidate("The Justice - Justice [FLAC]", "C"),
        ], for: justice)
        XCTAssertEqual(ranked.map(\.candidate.infoHash.first), ["B", "C"])
        XCTAssertFalse(TextNormalizer.artistPartHasOtherName("justice", rawName: "Justice & Simian - We Are Your Friends [FLAC]"))
    }

    func testSoundtrackAttributionIsEditionNoise() {
        let single = "Flower In A Hurricane (feat. Tame Impala, SZA, King Gizzard & the Lizard Wizard) [From GTAVI: Original Score]"
        XCTAssertEqual(TextNormalizer.songKey(title: single, artist: "Justice"),
                       TextNormalizer.songKey(title: "Flower In A Hurricane", artist: "Justice"))
        XCTAssertEqual(TextNormalizer.strippingEditionNoise("Theme (From \"Jaws\")"), "Theme")
        // A title that only starts with "From" is kept.
        XCTAssertEqual(TextNormalizer.strippingEditionNoise("(From) Here"), "(From) Here")
    }

    func testSoundtrackCreditedToTheGameFindsTheVariousArtistsTorrent() {
        let album = Release(id: "1", title: "Grand Theft Auto VI: The Album",
                            artists: [ArtistRef(id: "g", name: "Grand Theft Auto VI")],
                            releaseDate: Date(timeIntervalSince1970: 1_780_000_000))
        let ranked = ReleaseMatching.rank([
            TorrentCandidate(name: "Various Artists - Grand Theft Auto VI_ The Album (2026) [FLAC 24-44]",
                             infoHash: String(repeating: "A", count: 40), size: 900_000_000, seeders: 50, leechers: 0, provider: "t"),
        ], for: album)
        XCTAssertEqual(ranked.count, 1)
    }

    func testAPackOlderThanANewSingleCannotHoldIt() {
        let artist = [ArtistRef(id: "g", name: "David Guetta")]
        let single = Release(id: "1", title: "Gimme That Shit Hard", artists: artist, kind: .single,
                             releaseDate: Date(timeIntervalSince1970: 1_797_000_000)) // December 2026
        func candidate(_ name: String, _ hash: String) -> TorrentCandidate {
            TorrentCandidate(name: name, infoHash: String(repeating: hash, count: 40), size: 3_000_000_000, seeders: 20, leechers: 0, provider: "t")
        }
        let packs = [
            candidate("David Guetta Discography (2002-2011) [FLAC]", "A"),
            candidate("David Guetta - 2023 - EP's Collection [FLAC]", "B"),
            candidate("DAVID GUETTA TRACKS COLLECTION.2026.FLAC.[16bit.44.1khz]-EICHBAUM", "C"),
            candidate("David Guetta - Discography [FLAC]", "D"),
        ]
        // The 2002-2011 pack is ruled out; the one dated 2023 is only tried last (the catalog may
        // date an older single by a re-release).
        XCTAssertEqual(ReleaseMatching.rank(packs, for: single).map(\.candidate.infoHash.first), ["C", "D", "B"])
        // An album's catalog year may be a reissue's: older packs may hold it.
        let album = Release(id: "2", title: "Nothing But The Beat", artists: artist, kind: .album,
                            releaseDate: Date(timeIntervalSince1970: 1_355_000_000)) // 2012 edition
        XCTAssertEqual(ReleaseMatching.rank(packs, for: album).count, 4)
    }

    func testOnlyAPackSpanEndingWellBeforeTheSingleRulesItOut() {
        let artist = [ArtistRef(id: "g", name: "David Guetta")]
        func single(_ year: Int) -> Release {
            var date = DateComponents()
            date.year = year; date.month = 6; date.day = 1
            return Release(id: "1", title: "Titanium", artists: artist, kind: .single,
                           releaseDate: Calendar(identifier: .gregorian).date(from: date))
        }
        let pack = TorrentCandidate(name: "David Guetta Discography (2002-2011) [FLAC]", infoHash: String(repeating: "A", count: 40),
                                    size: 3_000_000_000, seeders: 20, leechers: 0, provider: "t")
        XCTAssertEqual(ReleaseMatching.rank([pack], for: single(2012)).count, 1, "a year's slack for the catalog's date")
        XCTAssertTrue(ReleaseMatching.rank([pack], for: single(2014)).isEmpty)
        // Decades and "best of" a year are not the pack's date.
        for name in ["David Guetta - Best Of 2000s Collection [FLAC]", "David Guetta - Best of 2000 Collection [FLAC]",
                     "David Guetta - 1990's Collection [FLAC]"] {
            let decade = TorrentCandidate(name: name, infoHash: String(repeating: "B", count: 40),
                                          size: 3_000_000_000, seeders: 20, leechers: 0, provider: "t")
            let score = ReleaseMatching.score(decade, for: single(2014))
            XCTAssertGreaterThanOrEqual(score, ReleaseMatching.threshold, name)
            XCTAssertEqual(score, ReleaseMatching.score(decade, for: single(2001)), name)
        }
    }

    func testPackYears() {
        XCTAssertEqual(ReleaseMatching.yearRangeEnd(in: "David Guetta Discography (2002-2011) [FLAC]"), 2011)
        XCTAssertEqual(ReleaseMatching.yearRangeEnd(in: "Daft Punk - Discography 1997 – 2013"), 2013)
        XCTAssertNil(ReleaseMatching.yearRangeEnd(in: "David Guetta - 2023 - EP's Collection [FLAC]"))
        XCTAssertEqual(ReleaseMatching.latestYear(in: "David Guetta - 2023 - EP's Collection [FLAC]"), 2023)
        XCTAssertEqual(ReleaseMatching.latestYear(in: "TRACKS COLLECTION.2026.FLAC.[16bit.44.1khz]"), 2026)
        XCTAssertNil(ReleaseMatching.latestYear(in: "Hits of the 2000s"))
        XCTAssertNil(ReleaseMatching.latestYear(in: "Best Of 2000"))
        XCTAssertNil(ReleaseMatching.latestYear(in: "1990's Collection"))
        XCTAssertNil(ReleaseMatching.latestYear(in: "Album 320 kbps 44100"))
    }

    func testMagnetCarriesHashNameAndTrackers() {
        let m = MagnetLink.make(infoHash: "805f621e868a4faf9856ccf7860a176aa0ec17b3", name: "Daft Punk - Discovery [FLAC]")
        XCTAssertTrue(m.hasPrefix("magnet:?xt=urn:btih:805F621E868A4FAF9856CCF7860A176AA0EC17B3&dn=Daft%20Punk"))
        XCTAssertTrue(m.contains("&tr=udp"))
    }
}

final class TrackFileMatcherTests: XCTestCase {
    func testOnlyAudioAndCueSheetsAreFetched() {
        let names = ["Album/01 Intro.flac", "Album/01 Intro.flac.exe", "Album/setup.exe", "Album/cover.jpg",
                     "Album/Album.cue", "Album/02 Song.MP3", "Album/readme.lnk", "Album/archive.zip"]
        let fetchable = names.indices.filter { TrackFileMatcher.isFetchable($0, in: names) }
        XCTAssertEqual(fetchable, [0, 4, 5])
        XCTAssertFalse(TrackFileMatcher.isFetchable(names.count, in: names))
        XCTAssertFalse(TrackFileMatcher.isFetchable(-1, in: names))
    }

    func testADisguisedExecutableIsNeverMatched() {
        let matcher = TrackFileMatcher(wanted: .init(title: "Intro", trackNumber: 1, discNumber: 1, duration: 60))
        let names = ["Album/01 Intro.flac.exe", "Album/01 Intro.mp3.scr"]
        XCTAssertNil(matcher.fileIndex(fileNames: names, fileSizes: [1, 1]))
    }

    private let album = [
        "Daft Punk - Discovery (2001) [FLAC]/01 - One More Time.flac",
        "Daft Punk - Discovery (2001) [FLAC]/02 - Aerodynamic.flac",
        "Daft Punk - Discovery (2001) [FLAC]/03 - Digital Love.flac",
        "Daft Punk - Discovery (2001) [FLAC]/04 - Harder, Better, Faster, Stronger.flac",
        "Daft Punk - Discovery (2001) [FLAC]/Cover.jpg",
        "Daft Punk - Discovery (2001) [FLAC]/Daft Punk - Discovery.log",
    ]

    private func index(_ title: String, _ n: Int?, disc: Int? = nil, discs: Int = 1, in files: [String]) -> Int? {
        TrackFileMatcher(wanted: .init(title: title, trackNumber: n, discNumber: disc, duration: 0), discCount: discs)
            .fileIndex(fileNames: files, fileSizes: files.map { _ in 30_000_000 })
    }

    func testMatchesByNumberAndTitle() {
        XCTAssertEqual(index("Digital Love", 3, in: album), 2)
        XCTAssertEqual(index("Harder, Better, Faster, Stronger", 4, in: album), 3)
    }

    func testAcronymsAndShortWordsAreWholeWords() {
        let files = ["Justice/01 - Genesis.flac", "Justice/03 - Rattlesnake Mama.flac", "Justice/03 - D.A.N.C.E..flac"]
        XCTAssertEqual(index("D.A.N.C.E.", 3, in: files), 2)
        XCTAssertNil(index("D.A.N.C.E.", 3, in: Array(files.prefix(2))), "letters of other words are not the title")
    }

    func testMatchesByTitleWhenNumbersDiffer() {
        // A compilation / discography: the track number of the release does not apply.
        XCTAssertEqual(index("Aerodynamic", 9, in: album), 1)
    }

    func testNoFileWhenTrackMissingOrNotAudio() {
        XCTAssertNil(index("Veridis Quo", 11, in: album))
        XCTAssertNil(index("Cover", nil, in: album))
    }

    func testIgnoresUnplayableFormats() {
        let ogg = ["Album/01 - One More Time.ape"]
        XCTAssertNil(index("One More Time", 1, in: ogg))
    }

    func testMultiDiscFoldersAndPrefixes() {
        let files = [
            "Album/CD1/01 - Intro.flac", "Album/CD1/02 - Song.flac",
            "Album/CD2/01 - Outro.flac", "Album/CD2/02 - Song (Live).flac",
        ]
        XCTAssertEqual(index("Song (Live)", 2, disc: 2, discs: 2, in: files), 3)
        let prefixed = ["Album/1-01 Intro.flac", "Album/2-01 Reprise.flac"]
        XCTAssertEqual(index("Reprise", 1, disc: 2, discs: 2, in: prefixed), 1)
    }

    func testPacksOfTheArtistWithoutTheSongChooseNoFile() {
        // Names from the packs tried for a 2026 single (the Apple TV QA run): it is in none of them.
        let tracks = ["005 David Guetta .Titanium (feat. Sia).flac", "018 David Guetta .Play Hard (feat. Ne-Yo & Akon).flac",
                      "058 David Guetta .Play Hard (feat. Ne-Yo & Akon) [New Edit].flac", "130 David Guetta & Avicii .Sunshine.flac"]
        let eps = ["2023 - Party Till Sunrise (EP)/01. David Guetta, Becky Hill, Ella Henderson - Crazy What Love Can Do.flac",
                   "2023 - Party Till Sunrise (EP)/04. David Guetta, Akon, Ne-Yo - Play Hard.flac",
                   "2023 - Sunset (EP)/01. David Guetta, Kelly Rowland - When Love Takes Over.flac", "David Guetta - EP's Collection.m3u8"]
        XCTAssertNil(index("Gimme That Shit Hard", 1, in: tracks))
        XCTAssertNil(index("Gimme That Shit Hard", 1, in: eps))
        XCTAssertEqual(index("Play Hard", 5, in: eps), 1)
        XCTAssertEqual(index("Titanium (feat. Sia)", 1, in: tracks), 0)
    }

    func testTheDefaultVersionNeedNotBeNamed() {
        // A single's catalog title names its version; the file of a one-song torrent often does not.
        XCTAssertEqual(index("On The Floor (Radio Edit)", 1, in: ["Jennifer Lopez - On The Floor (Feat. Pitbull).mp3"]), 0)
        XCTAssertEqual(index("Levels (Original Mix)", nil, in: ["Avicii - Levels.flac"]), 0)
        XCTAssertEqual(index("Wonderwall (Remastered 2014)", nil, in: ["Oasis/03 - Wonderwall.flac"]), 0)
        // Named, it still picks that version over another of the same song.
        let versions = ["Single/01 - Song (Extended Mix).flac", "Single/02 - Song (Radio Edit).flac"]
        XCTAssertEqual(index("Song (Radio Edit)", nil, in: versions), 1)
        XCTAssertEqual(index("Song (Extended Mix)", nil, in: versions), 0)
        // Another version is still not the song.
        XCTAssertNil(index("Song (Radio Edit)", nil, in: ["Single/01 - Song (Live).flac"]))
    }

    func testAnotherVersionIsNotTheDefaultOne() {
        for other in ["Extended Mix", "Club Mix", "Dub", "VIP Mix", "Tiësto Remix", "Original Mix", "Album Version", "Edit"] {
            XCTAssertNil(index("Song (Radio Edit)", nil, in: ["Single/01 - Song (\(other)).flac"]), other)
        }
        XCTAssertNil(index("Song", 1, in: ["Single/01 - Song (Extended Mix).flac"]), "a mix the title does not name")
        // Neither the radio edit nor the extended mix is the original mix.
        let versions = ["Single/01 - Song (Radio Edit).flac", "Single/02 - Song (Extended Mix).flac"]
        XCTAssertNil(index("Song (Original Mix)", nil, in: versions))
        XCTAssertEqual(index("Song (Original Mix)", nil, in: versions + ["Single/03 - Song.flac"]), 2)
        XCTAssertEqual(index("Song (Original Mix)", nil, in: versions + ["Single/03 - Song (Original Mix).flac"]), 2)
        // Short versions stand in for each other, and any default one for a title that names none.
        XCTAssertEqual(index("Song (Single Version)", nil, in: ["Single/01 - Song (Radio Edit).flac"]), 0)
        XCTAssertEqual(index("Song", nil, in: ["Single/01 - Song (Radio Edit).flac"]), 0)
        XCTAssertEqual(index("Song (Radio Edit)", nil, in: ["Single/01 - Song (Remastered 2011).flac"]), 0)
        // A version word before the title is the artist's name.
        XCTAssertEqual(index("What You Know", 2, in: ["Two Door Cinema Club - 02 - What You Know.flac"]), 0)
        XCTAssertEqual(index("Song (Extended Mix)", nil, in: ["Culture Club - Song (Extended Mix).flac"]), 0)
    }

    func testNormalizer() {
        XCTAssertEqual(TextNormalizer.normalize("Beyoncé & Jay-Z: Crazy in Love!"), "beyonce and jay z crazy in love")
        XCTAssertEqual(TextNormalizer.strippingEditionNoise("Discovery (Deluxe Edition)"), "Discovery")
        XCTAssertEqual(TextNormalizer.strippingEditionNoise("Get Lucky [feat. Pharrell Williams]"), "Get Lucky")
    }
}

final class PrefetchOrderTests: XCTestCase {
    private let release = Release(id: "r", title: "Discovery", artists: [ArtistRef(id: "a", name: "Daft Punk")],
                                  kind: .album, releaseDate: nil)

    private func ranked(_ tag: String, seeders: Int, hash: String) -> ReleaseMatching.Ranked {
        let c = TorrentCandidate(name: "Daft Punk - Discovery (2001) " + tag, infoHash: String(repeating: hash, count: 40),
                                 size: 500_000_000, seeders: seeders, leechers: 0, provider: "p")
        return .init(candidate: c, score: ReleaseMatching.score(c, for: release))
    }

    func testWellSeededFlacBeforeBusierMp3() {
        let mp3 = ranked("[MP3 320]", seeders: 500, hash: "A")
        let flac = ranked("[FLAC]", seeders: 8, hash: "B")
        let list = ReleaseMatching.rank([mp3.candidate, flac.candidate], for: release)
        // Started now: the busier MP3 first (it starts sooner).
        XCTAssertEqual(list.first?.candidate.infoHash, mp3.candidate.infoHash)
        // Prepared minutes ahead: the FLAC.
        XCTAssertEqual(ReleaseMatching.prefetchOrder(list).first?.candidate.infoHash, flac.candidate.infoHash)
    }

    func testBarelySeededFlacStaysBehind() {
        let mp3 = ranked("[MP3 320]", seeders: 500, hash: "A")
        let flac = ranked("[FLAC]", seeders: 1, hash: "B")
        let order = ReleaseMatching.prefetchOrder([mp3, flac])
        XCTAssertEqual(order.first?.candidate.infoHash, mp3.candidate.infoHash)
    }

    func testTiesKeepTheRanking() {
        let a = ranked("[FLAC]", seeders: 50, hash: "A")
        let b = ranked("[FLAC]", seeders: 20, hash: "B")
        XCTAssertEqual(ReleaseMatching.prefetchOrder([a, b]).map(\.candidate.infoHash),
                       [a.candidate.infoHash, b.candidate.infoHash])
    }
}
