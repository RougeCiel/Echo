import AVFoundation
import XCTest
@testable import MonochromeKit

final class QueueOrderTests: XCTestCase {
    func testNextFollowsTheRepeatMode() {
        XCTAssertEqual(QueueOrder.next(after: 0, count: 3, repeat: .off), 1)
        XCTAssertNil(QueueOrder.next(after: 2, count: 3, repeat: .off))
        XCTAssertEqual(QueueOrder.next(after: 2, count: 3, repeat: .all), 0)
        XCTAssertEqual(QueueOrder.next(after: 1, count: 3, repeat: .one), 1)
        XCTAssertNil(QueueOrder.next(after: 0, count: 0, repeat: .all))
    }

    func testSkipIgnoresRepeatOne() {
        XCTAssertEqual(QueueOrder.skip(after: 1, count: 3, repeat: .one), 2)
        XCTAssertEqual(QueueOrder.skip(after: 2, count: 3, repeat: .one), 0)
        XCTAssertNil(QueueOrder.skip(after: 2, count: 3, repeat: .off))
    }

    func testRepeatModeCycles() {
        XCTAssertEqual(RepeatMode.off.next, .all)
        XCTAssertEqual(RepeatMode.all.next, .one)
        XCTAssertEqual(RepeatMode.one.next, .off)
    }

    func testShuffleKeepsTheCurrentItemFirst() {
        var generator = SeededGenerator(seed: 7)
        let items = Array(0..<20)
        let result = QueueOrder.shuffled(items, keeping: 5, using: &generator)
        XCTAssertEqual(result.items.first, 5)
        XCTAssertEqual(result.current, 0)
        XCTAssertEqual(result.items.sorted(), items)
        XCTAssertNotEqual(result.items, [5] + items.filter { $0 != 5 })
    }

    func testUnshuffleRestoresTheOrderAndFollowsTheCurrentItem() {
        let original = ["a", "b", "c", "d"]
        let shuffled = ["c", "a", "d", "b", "e"] // "e" queued after shuffling
        let result = QueueOrder.unshuffled(shuffled, original: original, current: 0) { $0 }
        XCTAssertEqual(result.items, ["a", "b", "c", "d", "e"])
        XCTAssertEqual(result.current, 2)
    }

    func testUnshuffleDropsItemsNoLongerQueued() {
        let result = QueueOrder.unshuffled(["b", "a"], original: ["a", "b", "c"], current: 1) { $0 }
        XCTAssertEqual(result.items, ["a", "b"])
        XCTAssertEqual(result.current, 0)
    }

    func testUpcomingFollowsRepeatMode() {
        XCTAssertEqual(QueueOrder.upcoming(after: 0, count: 5, repeat: .off, limit: 3), [1, 2, 3])
        XCTAssertEqual(QueueOrder.upcoming(after: 3, count: 5, repeat: .off, limit: 3), [4])
        XCTAssertEqual(QueueOrder.upcoming(after: 3, count: 5, repeat: .all, limit: 3), [4, 0, 1])
        XCTAssertEqual(QueueOrder.upcoming(after: 1, count: 3, repeat: .all, limit: 5), [2, 0])
        XCTAssertEqual(QueueOrder.upcoming(after: 0, count: 5, repeat: .one, limit: 3), [])
        XCTAssertEqual(QueueOrder.upcoming(after: 0, count: 1, repeat: .all, limit: 3), [])
    }
}

/// A deterministic generator for shuffle tests (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

}

final class PlayedSourcesTests: XCTestCase {
    private func release(_ id: String) -> Release {
        Release(id: id, title: "R\(id)", artists: [ArtistRef(id: "a", name: "A")], kind: .album, releaseDate: nil)
    }
    private func candidate(_ hash: String) -> TorrentCandidate {
        TorrentCandidate(name: "T", infoHash: hash, size: 1, seeders: 1, leechers: 0, provider: "p")
    }

    func testRecordReplacesAndOrdersByRecency() {
        var s = PlayedSources()
        let t = Track(id: "t1", title: "One", artists: [], duration: 10)
        s.record(trackId: "t1", release: release("r1"), listed: t, candidate: candidate(String(repeating: "a", count: 40)))
        s.record(trackId: "t2", release: release("r1"), listed: t, candidate: candidate(String(repeating: "b", count: 40)))
        s.record(trackId: "t1", release: release("r2"), listed: t, candidate: candidate(String(repeating: "c", count: 40)))
        XCTAssertEqual(s.entries.map(\.trackId), ["t1", "t2"])
        XCTAssertEqual(s.entry(for: "t1")?.release.id, "r2")
        XCTAssertEqual(s.candidate(forRelease: "r1")?.infoHash, String(repeating: "B", count: 40))
    }

    func testForgetAndRoundTrip() throws {
        var s = PlayedSources()
        let t = Track(id: "t1", title: "One", artists: [], duration: 10)
        s.record(trackId: "t1", release: release("r1"), listed: t, candidate: candidate(String(repeating: "a", count: 40)))
        s.record(trackId: "t2", release: release("r2"), listed: t, candidate: candidate(String(repeating: "a", count: 40)))
        let decoded = try JSONDecoder().decode(PlayedSources.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(decoded.entries.count, 2)
        XCTAssertEqual(decoded.entry(for: "t2")?.listed.title, "One")
        s.forget(infoHash: String(repeating: "a", count: 40), releaseId: "r1")
        XCTAssertEqual(s.entries.map(\.trackId), ["t2"])
    }
}

final class InternetArchiveProviderTests: XCTestCase {
    func testParsesItemsWithTorrent() throws {
        let json = """
        {"response":{"docs":[
          {"identifier":"discovery_202507","title":"Discovery (CD Rip)","creator":"Daft Punk","btih":"b23129ae7db496c944f70d20e3e35381bce91efc","item_size":118444400},
          {"identifier":"no-torrent","title":"Random Access Memories","creator":"Daft Punk","item_size":5},
          {"identifier":"gd1977","title":"Grateful Dead Live at Barton Hall on 1977-05-08","creator":["Grateful Dead","Taper"],"btih":"52c3099c2b6ffa703d72c6f89e113e7c659c94c7"}
        ]}}
        """
        let found = try InternetArchiveProvider.parse(Data(json.utf8))
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[0].name, "Daft Punk - Discovery (CD Rip)")
        XCTAssertEqual(found[0].infoHash, "B23129AE7DB496C944F70D20E3E35381BCE91EFC")
        XCTAssertEqual(found[0].torrentURL?.absoluteString, "https://archive.org/download/discovery_202507/discovery_202507_archive.torrent")
        XCTAssertTrue(found[0].magnet.contains("&ws=https://archive.org/download/"))
        XCTAssertTrue(found[0].magnet.contains("bt1.archive.org"))
        XCTAssertEqual(found[1].name, "Grateful Dead Live at Barton Hall on 1977-05-08")
    }

    func testQueryMatchesEveryWordInTitleOrCreator() {
        XCTAssertEqual(InternetArchiveProvider.query("Daft Punk"),
                       "(title:Daft OR creator:Daft) AND (title:Punk OR creator:Punk) AND mediatype:audio")
    }
}

final class BandcampSourceTests: XCTestCase {
    func testParsesPageTracks() {
        let html = #"<div id="pagedata"></div><script data-tralbum="{&quot;current&quot;:{&quot;title&quot;:&quot;Hyperdrama&quot;},&quot;artist&quot;:&quot;Justice&quot;,&quot;trackinfo&quot;:[{&quot;track_num&quot;:1,&quot;title&quot;:&quot;Neverender (with Tame Impala)&quot;,&quot;duration&quot;:266.4,&quot;file&quot;:{&quot;mp3-128&quot;:&quot;https://t4.bcbits.com/stream/a/mp3-128/1?p=0&amp;ts=1&quot;}},{&quot;track_num&quot;:2,&quot;title&quot;:&quot;Generator&quot;,&quot;duration&quot;:282.7,&quot;file&quot;:null}]}" data-x="1"></script>"#
        let page = BandcampSource.parsePage(html)
        XCTAssertEqual(page?.title, "Hyperdrama")
        XCTAssertEqual(page?.tracks.count, 2)
        XCTAssertEqual(page?.tracks[0].stream?.absoluteString, "https://t4.bcbits.com/stream/a/mp3-128/1?p=0&ts=1")
        XCTAssertNil(page?.tracks[1].stream)
    }

    func testMatchesReleaseAndTrack() {
        let justice = ArtistRef(id: "1", name: "Justice")
        let release = Release(id: "r", title: "Hyperdrama", artists: [justice])
        let track = Track(id: "t", title: "Neverender (feat. Tame Impala)", artists: [justice], duration: 266)
        let hits = [
            BandcampSource.Hit(kind: "a", name: "Hyperdrama Remixes", band: "Justice", url: URL(string: "https://x.bandcamp.com/album/remixes")!),
            BandcampSource.Hit(kind: "a", name: "Hyperdrama", band: "Lone Wolf", url: URL(string: "https://y.bandcamp.com/album/h")!),
            BandcampSource.Hit(kind: "a", name: "Hyperdrama", band: "Justice", url: URL(string: "https://etjusticepourtous.bandcamp.com/album/hyperdrama")!),
        ]
        let urls = BandcampSource.plausible(hits, artists: ["Justice"], release: release, track: track)
        XCTAssertEqual(urls.first?.host, "etjusticepourtous.bandcamp.com")
        XCTAssertFalse(urls.contains { $0.host == "y.bandcamp.com" })
        let page = BandcampSource.Page(title: "Hyperdrama", artist: "Justice", tracks: [
            .init(number: 2, title: "Generator", duration: 282, stream: URL(string: "https://a/2")),
            .init(number: 1, title: "Neverender (with Tame Impala)", duration: 266.4, stream: URL(string: "https://a/1")),
        ])
        XCTAssertEqual(BandcampSource.trackIndex(of: track, in: page), 1)
    }
}

final class OfflineFileNamesTests: XCTestCase {
    func testBandcampFileName() {
        let t = Track(id: "9", title: "AC/DC: Live? \"Yes\"", artists: [], duration: 1, trackNumber: 3)
        XCTAssertEqual(OfflineFileNames.bandcampFile(t), "03 AC-DC- Live- -Yes-.mp3")
        XCTAssertEqual(OfflineFileNames.bandcampFile(Track(id: "9", title: "...", artists: [], duration: 1)), "9.mp3")
        XCTAssertEqual(OfflineFileNames.bandcampFolder(releaseId: "42"), "bandcamp-42")
    }
}

final class DeezerCoverTests: XCTestCase {
    func testCoverFromImageIdWhenCoverFieldsAreNull() throws {
        let json = #"{"id":1159903101,"title":"Grand Theft Auto VI: Original Score","cover_xl":null,"md5_image":"e79f46f73f256fb9f7dcacc0cc344d1b"}"#
        let album = try JSONDecoder().decode(DAlbum.self, from: Data(json.utf8))
        XCTAssertEqual(album.coverURL?.absoluteString,
                       "https://cdn-images.dzcdn.net/images/cover/e79f46f73f256fb9f7dcacc0cc344d1b/1000x1000-000000-80-0-0.jpg")
        let none = try JSONDecoder().decode(DAlbum.self, from: Data(#"{"id":1,"md5_image":""}"#.utf8))
        XCTAssertNil(none.coverURL)
    }

    func testFillArtworkInLibrary() {
        var lib = UserLibrary()
        let t = Track(id: "p", title: "Pusher", artists: [], duration: 1)
        _ = lib.toggleLike(t)
        lib.recordPlay(t)
        let url = URL(string: "https://cdn-images.dzcdn.net/images/cover/x/1000x1000-000000-80-0-0.jpg")!
        XCTAssertTrue(lib.fillArtwork(url, forTrack: "p"))
        XCTAssertEqual(lib.likedTracks.first?.item.artworkURL, url)
        XCTAssertEqual(lib.history.first?.track.artworkURL, url)
        XCTAssertFalse(lib.fillArtwork(url, forTrack: "p"))
    }
}

final class SameRecordingTests: XCTestCase {
    func testLengthsTellRecordingsApart() {
        func t(_ d: TimeInterval) -> Track { Track(id: "\(d)", title: "Song", artists: [], duration: d) }
        XCTAssertTrue(SourceResolver.sameRecording(t(240), t(242)))
        XCTAssertTrue(SourceResolver.sameRecording(t(600), t(615)), "3 % on a long track")
        XCTAssertFalse(SourceResolver.sameRecording(t(240), t(300)), "a live take")
        XCTAssertFalse(SourceResolver.sameRecording(t(200), t(210)))
        XCTAssertTrue(SourceResolver.sameRecording(t(0), t(300)), "unknown length")
    }
}

final class OtherRecordingTests: XCTestCase {
    func testFarLengthsAreAnotherRecording() {
        XCTAssertFalse(SourceResolver.otherRecording(expected: 240, actual: 250))
        XCTAssertFalse(SourceResolver.otherRecording(expected: 240, actual: 0))
        XCTAssertTrue(SourceResolver.otherRecording(expected: 240, actual: 420), "a live take")
        XCTAssertTrue(SourceResolver.otherRecording(expected: 360, actual: 200), "a radio edit")
        XCTAssertFalse(SourceResolver.otherRecording(expected: 60, actual: 75), "within 20 s")
    }
}

final class PackFileMatchTests: XCTestCase {
    private let pack = [
        "Artist - Discography/2015 - First Album/01 - Intro.flac",
        "Artist - Discography/2015 - First Album/02 - Night Drive.flac",
        "Artist - Discography/2018 - Second Album/01 - Intro.flac",
        "Artist - Discography/2018 - Second Album/05 - Night Drive (Live).flac",
        "Artist - Discography/Singles/2019 - Night Drive/01 - Night Drive.flac",
    ]
    private func index(_ title: String, number: Int?, release: String) -> Int? {
        TrackFileMatcher(wanted: .init(title: title, trackNumber: number, discNumber: 1, duration: 200, release: release))
            .fileIndex(fileNames: pack, fileSizes: pack.map { _ in 1 })
    }

    func testTheReleaseFolderWinsInAPack() {
        XCTAssertEqual(index("Intro", number: 1, release: "Second Album"), 2)
        XCTAssertEqual(index("Intro", number: 1, release: "First Album"), 0)
        XCTAssertEqual(index("Night Drive", number: 1, release: "Night Drive"), 4)
    }

    func testAnotherVersionIsNotTaken() {
        XCTAssertNotEqual(index("Night Drive", number: 5, release: "Second Album (Deluxe)"), 3, "not the live take")
        XCTAssertEqual(index("Night Drive (Live)", number: 5, release: "Second Album"), 3)
    }
}

final class QualityFallbackTests: XCTestCase {
    private let release = Release(id: "r", title: "Album", artists: [],
                                  tracks: (1...10).map { Track(id: "\($0)", title: "T\($0)", artists: [], duration: 300) })
    private func c(_ name: String, _ size: Int64, seeders: Int = 5, hash: String) -> TorrentCandidate {
        TorrentCandidate(name: name, infoHash: String(repeating: hash, count: 40), size: size, seeders: seeders, leechers: 0, provider: "t")
    }

    func testSwitchesAfterWaitingWhileTheSwarmIsSlower() {
        var f = QualityFallback()
        var actions: [QualityFallback.Action] = []
        for t in 0..<20 { actions.append(f.tick(now: TimeInterval(t), waiting: true, speed: 50_000, bitrate: 110_000)) }
        XCTAssertEqual(actions.filter { $0 == .lighter }.count, 1, "once")
        XCTAssertEqual(actions.firstIndex(of: .lighter), 14)
    }

    func testNoSwitchWhenTheSwarmKeepsUpOrWaitsAreOld() {
        var f = QualityFallback()
        for t in 0..<30 { XCTAssertEqual(f.tick(now: TimeInterval(t), waiting: true, speed: 200_000, bitrate: 110_000), .none) }
        var g = QualityFallback()
        for t in 0..<10 { _ = g.tick(now: TimeInterval(t), waiting: true, speed: 0, bitrate: nil) }
        for t in 100..<110 { XCTAssertEqual(g.tick(now: TimeInterval(t), waiting: true, speed: 0, bitrate: nil), .none) }
    }

    func testPicksALighterTorrentOfTheRelease() {
        let flac = c("Artist - Album [FLAC]", 330_000_000, hash: "A")
        let mp3 = c("Artist - Album [MP3 320]", 120_000_000, seeders: 3, hash: "B")
        let mp3b = c("Artist - Album (MP3 V0)", 90_000_000, seeders: 9, hash: "C")
        let flac2 = c("Artist - Album [FLAC 16]", 300_000_000, seeders: 30, hash: "D")
        XCTAssertEqual(QualityFallback.lighter(than: flac, among: [flac, mp3, mp3b, flac2], release: release)?.infoHash, mp3b.infoHash)
        XCTAssertNil(QualityFallback.lighter(than: mp3, among: [flac, mp3, flac2], release: release))
        XCTAssertEqual(QualityFallback.bitrate(of: flac, release: release) ?? 0, 110_000, accuracy: 1)
    }
}

final class OggPlaybackTests: XCTestCase {
    func testOggOpusFilesArePlayableWhereAVFoundationPlaysThem() throws {
        try XCTSkipUnless(TrackFileMatcher.oggPlayable, "this system's AVFoundation does not play Ogg")
        let files = ["Artist - Album [OPUS]/01 - First.opus", "Artist - Album [OPUS]/02 - Second.opus"]
        let m = TrackFileMatcher(wanted: .init(title: "Second", trackNumber: 2, discNumber: 1, duration: 200))
        XCTAssertEqual(m.fileIndex(fileNames: files, fileSizes: [1, 1]), 1)
        XCTAssertTrue(ReleaseNameParser.parse("Artist - Album (2020) [Opus 160]").format.isNativelyPlayable)
    }
}

final class SoundCloudMatchTests: XCTestCase {
    private let json = """
    {"collection":[
     {"id":1,"title":"PETRUNKO (SLOWED)","duration":248000,"user":{"username":"BADGRUB"},"access":"playable","streamable":true},
     {"id":2,"title":"Petrunko remix","duration":209000,"user":{"username":"phonk fan"},"access":"playable","streamable":true},
     {"id":3,"title":"PETRUNKO","duration":209500,"user":{"username":"BADGRUB"},"access":"preview","streamable":true},
     {"id":4,"title":"BADGRUB - PETRUNKO","duration":210000,"user":{"username":"Phonk Uploads"},"access":"playable","streamable":true},
     {"id":5,"title":"PETRUNKO","duration":209000,"user":{"username":"BADGRUB"},"access":"playable","streamable":true}
    ],"next_href":null}
    """

    func testPicksTheArtistsFullPlayableUploadOfTheSameLength() throws {
        let tracks = try SoundCloudSource.parseTracks(Data(json.utf8))
        XCTAssertEqual(tracks.count, 5)
        let listed = Track(id: "d", title: "PETRUNKO", artists: [ArtistRef(id: "a", name: "BADGRUB")], duration: 209)
        XCTAssertEqual(SoundCloudSource.best(tracks, for: listed, artists: ["BADGRUB"])?.id, 4, "first playable match, not the preview")
        XCTAssertEqual(SoundCloudSource.best(Array(tracks.suffix(1)), for: listed, artists: ["BADGRUB"])?.id, 5)
        let slowed = Track(id: "s", title: "PETRUNKO (SLOWED)", artists: [], duration: 248)
        XCTAssertEqual(SoundCloudSource.best(tracks, for: slowed, artists: ["BADGRUB"])?.id, 1)
        XCTAssertNil(SoundCloudSource.best(tracks, for: listed, artists: ["Someone Else"]))
    }

    func testParsesABareArray() throws {
        let data = Data(#"[{"id":7,"title":"T","duration":1000,"user":{"username":"U"}}]"#.utf8)
        XCTAssertEqual(try SoundCloudSource.parseTracks(data).map(\.id), [7])
    }
}

final class AudioTagWriterTests: XCTestCase {
    private let release = Release(id: "r", title: "Discovery", artists: [ArtistRef(id: "1", name: "Daft Punk")],
                                  releaseDate: Date(timeIntervalSince1970: 978_307_200), label: "Virgin", trackCount: 14, discCount: 1)
    private var tags: AudioTagWriter.Tags {
        AudioTagWriter.Tags(track: Track(id: "t", title: "Digital Love", artists: [ArtistRef(id: "1", name: "Daft Punk")],
                                         isrc: "GBDUW0000059", trackNumber: 3, discNumber: 1), release: release)
    }
    /// A 1×1 PNG.
    private let cover = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    private func metadata(of data: Data, ext: String) async throws -> (title: String?, artist: String?, album: String?, art: Data?, duration: Double) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let items = try await asset.load(.commonMetadata)
        func value(_ key: AVMetadataKey) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: items, withKey: key, keySpace: .common).first else { return nil }
            return try? await item.load(.stringValue)
        }
        let artItem = AVMetadataItem.metadataItems(from: items, withKey: AVMetadataKey.commonKeyArtwork, keySpace: .common).first
        let art = try? await artItem?.load(.dataValue)
        return (await value(.commonKeyTitle), await value(.commonKeyArtist), await value(.commonKeyAlbumName), art,
                try await asset.load(.duration).seconds)
    }

    func testFlacGetsTagsAndCoverAndStillPlays() async throws {
        let source = try Fixture.data("tone.flac")
        let out = AudioTagWriter.tagged(source, tags: tags, cover: cover)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".flac")
        try out.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        var fields: [String: String] = [:]
        for item in try await asset.load(.metadata) {
            guard let id = item.identifier?.rawValue, let key = id.split(separator: "/").last else { continue }
            fields[String(key)] = try? await item.load(.stringValue)
        }
        XCTAssertEqual(fields["TITLE"], "Digital Love")
        XCTAssertEqual(fields["ARTIST"], "Daft Punk")
        XCTAssertEqual(fields["ALBUM"], "Discovery")
        XCTAssertEqual(fields["TRACKNUMBER"], "3")
        XCTAssertEqual(fields["DATE"], "2001")
        XCTAssertEqual(fields["DESCRIPTION"], "keep me", "unknown comments kept")
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, 1, accuracy: 0.1)
        XCTAssertNotNil(out.range(of: Data("image/png".utf8)), "a PICTURE block")
        XCTAssertNotNil(out.range(of: cover))
        XCTAssertNil(out.range(of: Data("Old Title".utf8)))
    }

    func testMp3GetsAnID3TagInPlaceOfTheOld() async throws {
        let source = try Fixture.data("tone.mp3")
        let out = AudioTagWriter.tagged(source, tags: tags, cover: cover)
        let m = try await metadata(of: out, ext: "mp3")
        XCTAssertEqual(m.title, "Digital Love")
        XCTAssertEqual(m.album, "Discovery")
        XCTAssertEqual(m.art, cover)
        XCTAssertEqual(m.duration, 1, accuracy: 0.2)
        XCTAssertFalse(String(decoding: out.prefix(4096), as: UTF8.self).contains("Old Title"))
    }

    func testOtherFormatsAreLeftAlone() {
        let data = Data("RIFF....WAVE".utf8)
        XCTAssertEqual(AudioTagWriter.tagged(data, tags: tags, cover: cover), data)
    }
}
