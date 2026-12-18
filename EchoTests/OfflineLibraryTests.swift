import XCTest
@testable import EchoKit

final class OfflineLibraryTests: XCTestCase {
    private let artist = ArtistRef(id: "27", name: "Daft Punk")

    private func track(_ n: Int, _ title: String, disc: Int? = nil, duration: TimeInterval = 200) -> Track {
        Track(id: "t\(n)", title: title, artists: [artist], releaseId: "r1", duration: duration, trackNumber: n, discNumber: disc)
    }

    private var release: Release {
        Release(id: "r1", title: "Discovery", artists: [artist], releaseDate: Date(timeIntervalSince1970: 978_307_200),
                discCount: 1, tracks: [track(1, "One More Time"), track(2, "Aerodynamic"), track(3, "Digital Love")])
    }

    func testPlanFetchesEachTracksFile() {
        let names = ["Discovery/01 - One More Time.flac", "Discovery/02 - Aerodynamic.flac",
                     "Discovery/03 - Digital Love.flac", "Discovery/cover.jpg", "Discovery/log.txt"]
        let plan = DownloadPlan(release: release, fileNames: names, fileSizes: [30, 20, 25, 1, 1])
        XCTAssertEqual(plan.entries.map(\.trackId), ["t1", "t2", "t3"])
        XCTAssertEqual(Set(plan.fileIndices), [0, 1, 2])
        XCTAssertEqual(plan.totalBytes, 75)
        XCTAssertEqual(plan.firstFile, 0)
        XCTAssertTrue(plan.missing.isEmpty)
    }

    /// A playlist's track: only its file.
    func testPartialPlanFetchesOnlyTheWantedTracks() {
        let names = ["Discovery/01 - One More Time.flac", "Discovery/02 - Aerodynamic.flac", "Discovery/03 - Digital Love.flac"]
        let plan = DownloadPlan(release: release, fileNames: names, fileSizes: [30, 20, 25], only: ["t3"])
        XCTAssertEqual(plan.entries.map(\.trackId), ["t3"])
        XCTAssertEqual(plan.fileIndices, [2])
        XCTAssertEqual(plan.totalBytes, 25)
        XCTAssertEqual(plan.firstFile, 2)
        XCTAssertTrue(plan.missing.isEmpty)
    }

    func testMergingAddsTracksAndTracksWholeness() {
        let a = String(repeating: "A", count: 40), b = String(repeating: "B", count: 40)
        let first = OfflineRelease(release: release, infoHash: a, torrentName: "x", addedAt: Date(timeIntervalSince1970: 1),
                                   tracks: [OfflineTrack(track: track(3, "Digital Love"), path: "\(a)/03.flac")], bytes: 25, isPartial: true)
        let second = OfflineRelease(release: release, infoHash: b, torrentName: "y",
                                    tracks: [OfflineTrack(track: track(1, "One More Time"), path: "\(b)/01.flac")], bytes: 30, isPartial: true)
        let merged = first.merging(second)
        XCTAssertEqual(Set(merged.tracks.map(\.track.id)), ["t1", "t3"])
        XCTAssertEqual(merged.playableTracks.map(\.id), ["t1", "t3"]) // album order
        XCTAssertTrue(merged.isPartial)
        XCTAssertEqual(merged.bytes, 55)
        XCTAssertEqual(merged.folders, [a, b])
        XCTAssertEqual(merged.addedAt, Date(timeIntervalSince1970: 1))

        // Then the whole album from the first torrent: complete, its size.
        let whole = OfflineRelease(release: release, infoHash: a, torrentName: "x",
                                   tracks: (1...3).map { OfflineTrack(track: track($0, "T\($0)"), path: "\(a)/0\($0).flac") }, bytes: 75)
        let full = merged.merging(whole)
        XCTAssertEqual(merged.orphans(mergingIn: whole), ["\(b)/01.flac"])
        XCTAssertFalse(full.isPartial)
        XCTAssertEqual(full.tracks.count, 3)
        XCTAssertEqual(full.bytes, 75)
    }

    /// Libraries saved before playlist downloads still load, as whole albums.
    func testOldLibraryDecodesAsComplete() throws {
        let offline = OfflineRelease(release: release, infoHash: "h", torrentName: "x", addedAt: Date(timeIntervalSince1970: 5),
                                     tracks: [], bytes: 1)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(offline)) as! [String: Any]
        json.removeValue(forKey: "isPartial")
        let decoded = try JSONDecoder().decode(OfflineRelease.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(decoded.isPartial)
        XCTAssertEqual(decoded.bytes, 1)
    }

    func testPlanReportsTracksTheTorrentLacks() {
        let names = ["Discovery/01 - One More Time.flac", "Discovery/03 - Digital Love.flac"]
        let plan = DownloadPlan(release: release, fileNames: names, fileSizes: [30, 25])
        XCTAssertEqual(plan.missing, ["t2"])
        XCTAssertEqual(plan.entries.count, 2)
    }

    func testPlanFetchesImageAndSheetOnce() {
        let names = ["Discovery/Daft Punk - Discovery.flac", "Discovery/Daft Punk - Discovery.cue", "Discovery/cover.jpg"]
        let plan = DownloadPlan(release: release, fileNames: names, fileSizes: [400, 1, 1])
        XCTAssertEqual(plan.entries.count, 3)
        XCTAssertEqual(plan.entries.first?.location, .image(audio: 0, cue: 1))
        XCTAssertEqual(plan.fileIndices, [0, 1])
        XCTAssertEqual(plan.totalBytes, 401)
    }

    func testRangeInImageFromSheetOrDurations() throws {
        let sheet = try XCTUnwrap(CueSheet.parse("""
        FILE "Discovery.flac" WAVE
          TRACK 01 AUDIO
            TITLE "One More Time"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Aerodynamic"
            INDEX 01 05:20:00
          TRACK 03 AUDIO
            TITLE "Digital Love"
            INDEX 01 08:52:00
        """))
        let fromSheet = TrackRange.inImage(wanted: .init(release.tracks[1]), sheet: sheet, releaseTracks: release.tracks)
        XCTAssertEqual(fromSheet.start, 320)
        XCTAssertEqual(fromSheet.end, 532)
        let estimated = TrackRange.inImage(wanted: .init(release.tracks[2]), sheet: nil, releaseTracks: release.tracks)
        XCTAssertEqual(estimated.start, 400)
        XCTAssertEqual(estimated.end, 600)
    }

    func testRangeFromSheetIsExact() throws {
        let sheet = try XCTUnwrap(CueSheet.parse("""
        FILE "Discovery.flac" WAVE
          TRACK 01 AUDIO
            TITLE "One More Time"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Aerodynamic"
            INDEX 01 05:20:00
        """))
        let range = TrackRange.inImageWithSource(wanted: .init(release.tracks[1]), sheet: sheet, releaseTracks: release.tracks)
        XCTAssertEqual(range.start, 320)
        XCTAssertTrue(range.fromSheet)
    }

    func testEstimatedRangeIsNotFromSheet() {
        let range = TrackRange.inImageWithSource(wanted: .init(release.tracks[2]), sheet: nil, releaseTracks: release.tracks)
        XCTAssertEqual(range.start, 400)
        XCTAssertEqual(range.end, 600)
        XCTAssertFalse(range.fromSheet)
    }

    func testLibraryFindsSavesAndRemoves() throws {
        var library = OfflineLibrary()
        let offline = OfflineRelease(release: release, infoHash: String(repeating: "A", count: 40), torrentName: "Daft Punk - Discovery",
                                     tracks: [OfflineTrack(track: release.tracks[2], path: "AAAA/03.flac"),
                                              OfflineTrack(track: release.tracks[0], path: "AAAA/01.flac", start: 10, end: 20)],
                                     bytes: 55)
        library.upsert(offline)
        XCTAssertEqual(library.track(id: "t3")?.path, "AAAA/03.flac")
        XCTAssertNil(library.track(id: "t3")?.range)
        XCTAssertEqual(library.track(id: "t1")?.range?.start, 10)
        XCTAssertEqual(library.release(id: "r1")?.playableTracks.map(\.id), ["t1", "t3"], "in the album's order")
        XCTAssertEqual(library.totalBytes, 55)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("offline-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try library.save(to: url)
        let loaded = OfflineLibrary.load(from: url)
        // Decoding a release fills in its tracks' album title.
        XCTAssertEqual(loaded.releases.map(\.id), ["r1"])
        XCTAssertEqual(loaded.track(id: "t1")?.range?.end, 20)
        XCTAssertEqual(loaded.releases.first?.tracks.map(\.path), ["AAAA/03.flac", "AAAA/01.flac"])
        XCTAssertEqual(loaded.releases.first?.addedAt.timeIntervalSince1970 ?? 0, offline.addedAt.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(loaded.releases.first?.release.year, 2001)

        XCTAssertFalse(library.isFolderShared(String(repeating: "A", count: 40), except: "r1"))
        library.remove(id: "r1")
        XCTAssertNil(library.track(id: "t3"))
        XCTAssertEqual(OfflineLibrary.load(from: url.appendingPathExtension("missing")), OfflineLibrary())
    }

    func testYouTubeFileNames() {
        let t = Track(id: "t3", title: "AC/DC: Live?", artists: [artist], duration: 1, trackNumber: 3)
        XCTAssertEqual(OfflineFileNames.youtubeFolder(releaseId: "42"), "youtube-42")
        XCTAssertEqual(OfflineFileNames.youtubeFile(t), "03 AC-DC- Live-.m4a")
        XCTAssertEqual(OfflineFileNames.youtubeFile(t, distinct: true), "03 AC-DC- Live- (t3).m4a")
        XCTAssertEqual(OfflineFileNames.youtubeFile(Track(id: "a/b", title: "", artists: [], duration: 1), distinct: true), "a-b (a-b).m4a")
        // Unchanged by the shared helper.
        XCTAssertEqual(OfflineFileNames.bandcampFile(t), "03 AC-DC- Live-.mp3")
    }

    /// A torrent lacking a track, the track from YouTube: one release, two folders; the
    /// album whole once every track is kept; a later whole torrent replaces YouTube's file.
    func testTorrentAndYouTubeTracksMakeOneRelease() {
        let hash = String(repeating: "A", count: 40), yt = OfflineFileNames.youtubeFolder(releaseId: "r1")
        var library = OfflineLibrary()
        library.upsert(OfflineRelease(release: release, infoHash: hash, torrentName: "x",
                                      tracks: [OfflineTrack(track: track(1, "One More Time"), path: "\(hash)/01.flac")], bytes: 30, isPartial: true))
        XCTAssertFalse(library.markWholeIfComplete(id: "r1"), "two tracks missing")
        for n in [2, 3] {
            let extra = OfflineRelease(release: release, infoHash: yt, torrentName: "YouTube · AAC 128 kbit/s",
                                       tracks: [OfflineTrack(track: track(n, "T\(n)"), path: "\(yt)/0\(n) T\(n).m4a")], bytes: 5, isPartial: true)
            library.upsert(library.release(id: "r1").map { $0.merging(extra) } ?? extra)
        }
        let mixed = library.release(id: "r1")
        XCTAssertEqual(mixed?.folders, [hash, yt])
        XCTAssertEqual(mixed?.bytes, 40)
        XCTAssertEqual(mixed?.playableTracks.map(\.id), ["t1", "t2", "t3"])
        XCTAssertEqual(mixed?.isPartial, true)
        XCTAssertEqual(library.track(id: "t2")?.path, "\(yt)/02 T2.m4a")

        XCTAssertTrue(library.markWholeIfComplete(id: "r1"))
        XCTAssertEqual(library.release(id: "r1")?.isPartial, false)
        XCTAssertFalse(library.markWholeIfComplete(id: "r1"), "already whole")
        XCTAssertFalse(library.markWholeIfComplete(id: "nope"))

        let whole = OfflineRelease(release: release, infoHash: hash, torrentName: "x",
                                   tracks: (1...3).map { OfflineTrack(track: track($0, "T\($0)"), path: "\(hash)/0\($0).flac") }, bytes: 75)
        XCTAssertEqual(library.release(id: "r1")?.orphans(mergingIn: whole), ["\(yt)/02 T2.m4a", "\(yt)/03 T3.m4a"])
    }

    /// A release whose catalog lists no tracks is never whole by default.
    func testReleaseWithoutTrackListIsNotMarkedWhole() {
        var library = OfflineLibrary()
        let bare = Release(id: "r2", title: "?", artists: [artist])
        library.upsert(OfflineRelease(release: bare, infoHash: "youtube-r2", torrentName: "YouTube",
                                      tracks: [OfflineTrack(track: track(1, "One"), path: "youtube-r2/01 One.m4a")], bytes: 1, isPartial: true))
        XCTAssertFalse(library.markWholeIfComplete(id: "r2"))
    }
}
