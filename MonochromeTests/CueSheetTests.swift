@testable import MonochromeKit
import XCTest

final class CueSheetTests: XCTestCase {
    let sheet = """
    \u{FEFF}REM GENRE Electronic
    PERFORMER "Daft Punk"
    TITLE "Discovery"
    FILE "Daft Punk - Discovery.wav" WAVE
      TRACK 01 AUDIO
        TITLE "One More Time"
        PERFORMER "Daft Punk"
        INDEX 01 00:00:00
      TRACK 02 AUDIO
        TITLE "Aerodynamic"
        INDEX 00 05:19:50
        INDEX 01 05:20:37
      TRACK 03 AUDIO
        TITLE "Digital Love"
        INDEX 01 08:52:00
    """

    func testParsesTracksAndTimes() throws {
        let cue = try XCTUnwrap(CueSheet.parse(sheet))
        XCTAssertEqual(cue.performer, "Daft Punk")
        XCTAssertEqual(cue.title, "Discovery")
        XCTAssertEqual(cue.files.count, 1)
        XCTAssertEqual(cue.files[0].name, "Daft Punk - Discovery.wav")
        XCTAssertEqual(cue.files[0].tracks.map(\.number), [1, 2, 3])
        XCTAssertEqual(cue.files[0].tracks[1].title, "Aerodynamic")
        // INDEX 01, not the pregap's INDEX 00; 37 frames of 1/75 s.
        XCTAssertEqual(cue.files[0].tracks[1].start, 320 + 37.0 / 75, accuracy: 0.0001)
    }

    func testRangeEndsAtTheNextTrack() throws {
        let cue = try XCTUnwrap(CueSheet.parse(sheet))
        let second = try XCTUnwrap(cue.range(ofTrack: 2))
        XCTAssertEqual(second.end ?? 0, 532, accuracy: 0.0001)
        XCTAssertNil(try XCTUnwrap(cue.range(ofTrack: 3)).end, "the last track runs to the end of the file")
        XCTAssertNil(cue.range(ofTrack: 9))
        XCTAssertEqual(cue.trackNumber(matching: "Digital Love (Remastered)"), 3)
    }

    func testDecodesWindows1252() throws {
        let latin = "PERFORMER \"Céline\"\nFILE \"a.flac\" WAVE\n  TRACK 01 AUDIO\n    TITLE \"Été\"\n    INDEX 01 00:00:00\n"
        let data = try XCTUnwrap(latin.data(using: .windowsCP1252))
        let cue = try XCTUnwrap(CueSheet.decode(data))
        XCTAssertEqual(cue.files[0].tracks[0].title, "Été")
    }

    // MARK: Location in a torrent

    func wanted(_ title: String, _ number: Int, disc: Int? = nil, discs: Int = 1) -> TrackFileMatcher {
        TrackFileMatcher(wanted: .init(title: title, trackNumber: number, discNumber: disc, duration: 200), discCount: discs)
    }

    func testImageLayoutGivesTheImageAndItsSheet() {
        let names = ["Discovery/Daft Punk - Discovery.flac", "Discovery/Daft Punk - Discovery.cue", "Discovery/Daft Punk - Discovery.log", "Discovery/cover.jpg"]
        let sizes: [Int64] = [400_000_000, 2_000, 5_000, 90_000]
        XCTAssertEqual(wanted("Aerodynamic", 2).locate(fileNames: names, fileSizes: sizes), .image(audio: 0, cue: 1))
        XCTAssertEqual(wanted("Aerodynamic", 2).fileIndex(fileNames: names, fileSizes: sizes), 0)
    }

    func testTwoDiscImagesPickTheDisc() {
        let names = ["Album/CD1/Album CD1.flac", "Album/CD1/Album CD1.cue", "Album/CD2/Album CD2.flac", "Album/CD2/Album CD2.cue"]
        let sizes: [Int64] = [300_000_000, 1_000, 280_000_000, 1_000]
        XCTAssertEqual(wanted("x", 4, disc: 2, discs: 2).locate(fileNames: names, fileSizes: sizes), .image(audio: 2, cue: 3))
        XCTAssertEqual(wanted("x", 4, disc: 1, discs: 2).locate(fileNames: names, fileSizes: sizes), .image(audio: 0, cue: 1))
        XCTAssertEqual(wanted("x", 4, disc: 2, discs: 2).location(streaming: 2, fileNames: names), .image(audio: 2, cue: 3))
        XCTAssertEqual(wanted("x", 1).location(streaming: 0, fileNames: ["a/01 x.flac", "a/02 y.flac"]), .file(0))
    }

    func testPerTrackFilesWithASheetAreNotAnImage() {
        let names = ["Album/01 - One More Time.flac", "Album/02 - Aerodynamic.flac", "Album/03 - Digital Love.flac", "Album/Album.cue"]
        let sizes: [Int64] = [30_000_000, 20_000_000, 25_000_000, 1_000]
        XCTAssertEqual(wanted("Aerodynamic", 2).locate(fileNames: names, fileSizes: sizes), .file(1))
    }

    func testImageInAnUnplayableFormatIsNotFound() {
        let names = ["Album/Album.ape", "Album/Album.cue"]
        XCTAssertNil(wanted("x", 1).locate(fileNames: names, fileSizes: [300_000_000, 1_000]))
    }
}
