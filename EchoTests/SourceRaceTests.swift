import EchoKit
import XCTest

final class SourceRaceTests: XCTestCase {
    // MARK: SourceStartMode

    func testModeStorageAndDefault() {
        XCTAssertEqual(SourceStartMode.firstReadyKeepTorrent.rawValue, "firstReadyKeepTorrent")
        XCTAssertEqual(SourceStartMode.firstReadyThenSwitch.rawValue, "firstReadyThenSwitch")
        XCTAssertEqual(SourceStartMode.firstReadyOnly.rawValue, "firstReadyOnly")
        XCTAssertEqual(SourceStartMode.default, .firstReadyKeepTorrent)
        XCTAssertEqual(SourceStartMode(stored: nil), .firstReadyKeepTorrent)
        XCTAssertEqual(SourceStartMode(stored: "unknown"), .firstReadyKeepTorrent)
        XCTAssertEqual(SourceStartMode(stored: "firstReadyOnly"), .firstReadyOnly)
        XCTAssertTrue(SourceStartMode.firstReadyKeepTorrent.keepsTorrent)
        XCTAssertTrue(SourceStartMode.firstReadyThenSwitch.keepsTorrent)
        XCTAssertFalse(SourceStartMode.firstReadyOnly.keepsTorrent)
    }

    // MARK: SourceRace

    func testTorrentFirstPlaysAndYouTubeIsDropped() {
        for mode in SourceStartMode.allCases {
            var race = SourceRace(mode: mode)
            XCTAssertEqual(race.ready(.torrent, now: 1), .play)
            XCTAssertEqual(race.winner, .torrent)
            XCTAssertFalse(race.torrentPending)
            XCTAssertEqual(race.ready(.youtube, now: 2), .drop)
        }
    }

    func testYouTubeFirstThenTorrentKeepsItInBackground() {
        var race = SourceRace(mode: .firstReadyKeepTorrent)
        XCTAssertEqual(race.ready(.youtube, now: 3), .play)
        XCTAssertTrue(race.torrentPending)
        XCTAssertEqual(race.ready(.torrent, now: 9), .keepInBackground)
        XCTAssertEqual(race.winner, .youtube)
    }

    func testYouTubeFirstThenTorrentSwitchesWhenComplete() {
        var race = SourceRace(mode: .firstReadyThenSwitch)
        XCTAssertEqual(race.ready(.youtube, now: 3), .play)
        XCTAssertEqual(race.ready(.torrent, now: 9), .switchWhenComplete)
    }

    func testYouTubeFirstThenTorrentIsDroppedInOnlyMode() {
        var race = SourceRace(mode: .firstReadyOnly)
        XCTAssertEqual(race.ready(.youtube, now: 3), .play)
        XCTAssertEqual(race.ready(.torrent, now: 9), .drop)
    }

    func testKnownTorrentHoldsYouTube() {
        var race = SourceRace()
        race.holdForKnownTorrent(now: 0)
        XCTAssertEqual(race.ready(.youtube, now: 1), .wait(3))
        XCTAssertNil(race.winner)
        XCTAssertEqual(race.ready(.youtube, now: SourceRace.knownTorrentHold), .play)
    }

    func testTorrentDuringTheHoldPlays() {
        var race = SourceRace()
        race.holdForKnownTorrent(now: 0)
        XCTAssertEqual(race.ready(.youtube, now: 0.5), .wait(3.5))
        XCTAssertEqual(race.ready(.torrent, now: 1), .play)
        XCTAssertEqual(race.ready(.youtube, now: 1.5), .drop)
    }

    func testReleaseHoldLetsYouTubePlayAtOnce() {
        var race = SourceRace()
        race.holdForKnownTorrent(now: 0)
        race.releaseHold()
        XCTAssertEqual(race.ready(.youtube, now: 1), .play)
    }

    func testDirectSourceRacesYouTube() {
        var direct = SourceRace()
        XCTAssertEqual(direct.ready(.direct, now: 1), .play)
        XCTAssertEqual(direct.ready(.youtube, now: 2), .drop)
        var youtube = SourceRace()
        XCTAssertEqual(youtube.ready(.youtube, now: 1), .play)
        XCTAssertEqual(youtube.ready(.direct, now: 2), .drop)
    }

    func testSoundCloudFoundHoldsYouTube() {
        var race = SourceRace()
        race.holdForDirect(now: 0)
        XCTAssertEqual(race.ready(.youtube, now: 1), .wait(SourceRace.directHold - 1))
        XCTAssertEqual(race.ready(.direct, now: 2), .play)
        XCTAssertEqual(race.ready(.youtube, now: 2.5), .drop)
    }

    func testSoundCloudFailedLetsYouTubePlay() {
        var race = SourceRace()
        race.holdForDirect(now: 0)
        race.releaseDirectHold()
        XCTAssertEqual(race.ready(.youtube, now: 1), .play)
        // The torrent hold is a separate one: lifting SoundCloud's keeps it.
        var both = SourceRace()
        both.holdForKnownTorrent(now: 0)
        both.holdForDirect(now: 0)
        both.releaseDirectHold()
        XCTAssertEqual(both.ready(.youtube, now: 1), .wait(SourceRace.knownTorrentHold - 1))
    }

    func testTorrentBehindSoundCloudFollowsTheMode() {
        var keep = SourceRace(mode: .firstReadyKeepTorrent)
        XCTAssertEqual(keep.ready(.direct, now: 1), .play)
        XCTAssertEqual(keep.ready(.torrent, now: 2), .keepInBackground)
        var switching = SourceRace(mode: .firstReadyThenSwitch)
        XCTAssertEqual(switching.ready(.direct, now: 1), .play)
        XCTAssertEqual(switching.ready(.torrent, now: 2), .switchWhenComplete)
        var only = SourceRace(mode: .firstReadyOnly)
        XCTAssertEqual(only.ready(.direct, now: 1), .play)
        XCTAssertEqual(only.ready(.torrent, now: 2), .drop)
    }

    func testTorrentsEndedClearsPendingAndHold() {
        var race = SourceRace()
        race.holdForKnownTorrent(now: 0)
        XCTAssertTrue(race.torrentPending)
        race.torrentsEnded()
        XCTAssertFalse(race.torrentPending)
        XCTAssertTrue(race.torrentsFailed)
        XCTAssertEqual(race.ready(.youtube, now: 1), .play)
    }

    func testASecondClaimOfTheWinnerIsDropped() {
        var race = SourceRace(mode: .firstReadyThenSwitch)
        XCTAssertEqual(race.ready(.youtube, now: 1), .play)
        XCTAssertEqual(race.ready(.youtube, now: 2), .drop)
        var torrent = SourceRace()
        XCTAssertEqual(torrent.ready(.torrent, now: 1), .play)
        XCTAssertEqual(torrent.ready(.torrent, now: 2), .drop)
    }

    // MARK: SourceSwitch

    func testAlignedWhenLengthsMatch() {
        XCTAssertTrue(SourceSwitch.aligned(youtube: 230.4, torrent: 230, track: 230))
    }

    func testDriftBeyondLimitIsNotAligned() {
        XCTAssertTrue(SourceSwitch.aligned(youtube: 231.4, torrent: 230, track: 230))
        XCTAssertFalse(SourceSwitch.aligned(youtube: 231.6, torrent: 230, track: 230))
    }

    func testOfficialVideoWithIntroIsNotAligned() {
        XCTAssertFalse(SourceSwitch.aligned(youtube: 252, torrent: 230, track: 230))
    }

    func testUnknownLengthIsNotAligned() {
        XCTAssertFalse(SourceSwitch.aligned(youtube: nil, torrent: 230, track: 230))
        XCTAssertFalse(SourceSwitch.aligned(youtube: 230, torrent: nil, track: 230))
        XCTAssertFalse(SourceSwitch.aligned(youtube: 0, torrent: 230, track: 230))
    }

    func testLiveTorrentIsNotAligned() {
        // Both files agree, but not with the catalog's track: another recording.
        XCTAssertFalse(SourceSwitch.aligned(youtube: 300, torrent: 300.5, track: 230))
    }

    func testUnknownCatalogLengthComparesBothFiles() {
        XCTAssertTrue(SourceSwitch.aligned(youtube: 300, torrent: 300.5, track: 0))
        XCTAssertFalse(SourceSwitch.aligned(youtube: 300, torrent: 305, track: 0))
    }

    func testNoSwitchNearTheEnd() {
        XCTAssertFalse(SourceSwitch.mayStart(elapsed: 211, duration: 230, crossfade: 0))
        XCTAssertTrue(SourceSwitch.mayStart(elapsed: 210, duration: 230, crossfade: 0))
        XCTAssertFalse(SourceSwitch.mayStart(elapsed: 0, duration: 0, crossfade: 0))
    }

    func testLongCrossfadeDelaysTheLastSwitch() {
        XCTAssertFalse(SourceSwitch.mayStart(elapsed: 209, duration: 230, crossfade: 12))
        XCTAssertTrue(SourceSwitch.mayStart(elapsed: 208, duration: 230, crossfade: 12))
    }

    func testSamePositionWhenLengthsMatch() {
        XCTAssertTrue(SourceSwitch.samePosition(youtube: 233, officialVideo: true, track: 230))
        XCTAssertTrue(SourceSwitch.samePosition(youtube: 236, officialVideo: false, track: 230))
    }

    func testIntroMovesThePosition() {
        // 25 s of intro: beyond max(4 s, 3 %).
        XCTAssertFalse(SourceSwitch.samePosition(youtube: 255, officialVideo: true, track: 230))
        XCTAssertFalse(SourceSwitch.samePosition(youtube: 255, officialVideo: false, track: 230))
    }

    func testUnknownLengthTrustsAllButOfficialVideos() {
        XCTAssertTrue(SourceSwitch.samePosition(youtube: nil, officialVideo: false, track: 230))
        XCTAssertFalse(SourceSwitch.samePosition(youtube: nil, officialVideo: true, track: 230))
        XCTAssertFalse(SourceSwitch.samePosition(youtube: 255, officialVideo: true, track: 0))
    }

    // MARK: NextSource

    private func pick(offline: Bool = false, planned: Bool = true, image: Bool = false, torrent: Bool = false, youtube: Bool = false,
                      remaining: TimeInterval? = 100, crossfade: TimeInterval = 0, mode: TransitionMode = .fade) -> NextSource.Pick {
        NextSource.pick(offline: offline, torrentPlanned: planned, torrentInImage: image, torrentReady: torrent, youtubeReady: youtube,
                        remaining: remaining, crossfade: crossfade, mode: mode)
    }

    func testDiscImageTorrentNeverTakesTheBackup() {
        // A CUE track loads from its torrent once this one ends, with its range.
        XCTAssertEqual(pick(image: true, youtube: true, remaining: 1), .wait)
        XCTAssertEqual(pick(image: true, youtube: true, remaining: 1, mode: .automix), .wait)
        XCTAssertEqual(pick(offline: true, image: true, youtube: true), .offline)
    }

    func testBackupDownloadsOnceTheStreamedFileIsComplete() {
        XCTAssertFalse(NextSource.backupMayDownload(streamingTorrent: true, currentFileComplete: false, remaining: 200,
                                                   crossfade: 0, mode: .fade))
        XCTAssertTrue(NextSource.backupMayDownload(streamingTorrent: true, currentFileComplete: true, remaining: 200,
                                                  crossfade: 0, mode: .fade))
    }

    func testBackupDownloadsAtOnceWithoutATorrentStream() {
        XCTAssertTrue(NextSource.backupMayDownload(streamingTorrent: false, currentFileComplete: false, remaining: nil,
                                                  crossfade: 0, mode: .fade))
    }

    func testBackupDownloadsNearTheEndAnyway() {
        // Taken 20 s before the end: its download starts 60 s before that.
        XCTAssertFalse(NextSource.backupMayDownload(streamingTorrent: true, currentFileComplete: false, remaining: 81,
                                                   crossfade: 0, mode: .fade))
        XCTAssertTrue(NextSource.backupMayDownload(streamingTorrent: true, currentFileComplete: false, remaining: 80,
                                                  crossfade: 0, mode: .fade))
        XCTAssertTrue(NextSource.backupMayDownload(streamingTorrent: true, currentFileComplete: false, remaining: 135,
                                                  crossfade: 0, mode: .automix))
        XCTAssertFalse(NextSource.backupMayDownload(streamingTorrent: true, currentFileComplete: false, remaining: nil,
                                                   crossfade: 0, mode: .fade))
    }

    func testOfflineFirst() {
        XCTAssertEqual(pick(offline: true, torrent: true, youtube: true), .offline)
    }

    func testCompleteTorrentWinsOverYouTube() {
        XCTAssertEqual(pick(torrent: true, youtube: true, remaining: 5), .torrent)
    }

    func testYouTubeOnlyTrackStartsFromItsFile() {
        XCTAssertEqual(pick(planned: false, youtube: true, remaining: 200), .youtube)
    }

    func testBackupWaitsForItsTorrentFarFromTheEnd() {
        XCTAssertEqual(pick(youtube: true, remaining: 21), .wait)
    }

    func testBackupTakenWithinTheLead() {
        XCTAssertEqual(pick(youtube: true, remaining: 20), .youtube)
    }

    func testLeadGrowsWithCrossfade() {
        XCTAssertEqual(pick(youtube: true, remaining: 26, crossfade: 5), .wait)
        XCTAssertEqual(pick(youtube: true, remaining: 25, crossfade: 5), .youtube)
    }

    func testAutoMixLead() {
        XCTAssertEqual(pick(youtube: true, remaining: 111, mode: .automix), .wait)
        XCTAssertEqual(pick(youtube: true, remaining: 110, mode: .automix), .youtube)
    }

    func testDJLead() {
        XCTAssertEqual(pick(youtube: true, remaining: 201, mode: .dj), .wait)
        XCTAssertEqual(pick(youtube: true, remaining: 200, mode: .dj), .youtube)
        XCTAssertTrue(NextSource.backupMayDownload(streamingTorrent: true, currentFileComplete: false, remaining: 260,
                                                  crossfade: 0, mode: .dj))
    }

    func testUnknownRemainingWaits() {
        XCTAssertEqual(pick(youtube: true, remaining: nil), .wait)
    }

    func testNothingReadyWaits() {
        XCTAssertEqual(pick(planned: false, remaining: 1), .wait)
        XCTAssertEqual(pick(remaining: 1), .wait)
    }
}
