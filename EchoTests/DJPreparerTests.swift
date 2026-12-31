import XCTest
@testable import EchoKit

/// « Préparer pour le DJ », and where the analyses are kept.
final class DJPreparerTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("dj-prepare-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private static func track(refusal: String? = nil) -> DJTrack {
        DJTrack(sampleRate: 44_100, duration: 200, musicStart: 0, musicEnd: 200, bpm: 150, firstBeat: 0.1, refusal: refusal)
    }

    /// Song files, never read: the analyses are made up.
    private func songs(_ count: Int) throws -> [DJPreparer.Item] {
        try (0..<count).map { n in
            let url = folder.appendingPathComponent("song \(n).flac")
            try Data(count: n + 1).write(to: url)
            return .init(id: "\(n)", url: url)
        }
    }

    /// What the analysis was asked, from any thread.
    private actor Log {
        private(set) var asked: [String] = []
        func note(_ url: URL) { asked.append(url.lastPathComponent) }
    }

    // MARK: The files

    func testMovesTheOldOnesWithoutLoss() throws {
        let old = folder.appendingPathComponent("Caches/analysis"), new = folder.appendingPathComponent("Support/DJAnalyses")
        let before = DJAnalyses(directory: old)
        let items = try songs(3)
        for item in items { try before.keep(Self.track(), for: item.url) }
        let date = Date(timeIntervalSince1970: 1_000_000)
        let first = old.appendingPathComponent(DJAnalyzer.name(of: items[0].url))
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: first.path)

        let after = DJAnalyses(directory: new, movingFrom: old)
        XCTAssertEqual(after.usage().count, 3)
        XCTAssertGreaterThan(after.usage().bytes, 0)
        let moved = new.appendingPathComponent(first.lastPathComponent)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: moved.path)[.modificationDate] as? Date, date, "still the oldest")
        for item in items { XCTAssertNotNil(after.track(for: item.url, hears: { true })) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertEqual(try new.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        // The next launches: nothing to move, nothing lost.
        XCTAssertEqual(DJAnalyses(directory: new, movingFrom: old).usage().count, 3)
    }

    func testOnlyOtherVersionsAreOutdated() throws {
        let analyses = DJAnalyses(directory: folder.appendingPathComponent("analyses"))
        let items = try songs(2)
        for item in items { try analyses.keep(Self.track(), for: item.url) }
        var older = Self.track()
        older.version = DJTrack.version - 1
        try JSONEncoder().encode(older).write(to: analyses.directory.appendingPathComponent("track-older.json"))
        analyses.removeOutdated()
        XCTAssertEqual(analyses.usage().count, 2)
        for item in items { XCTAssertNotNil(analyses.track(for: item.url, hears: { true })) }
        analyses.removeAll()
        XCTAssertEqual(analyses.usage().count, 0)
    }

    func testLimitAppliesToNewAnalyses() async throws {
        for (limit, left) in [(3, 3), (0, 6)] {
            let analyses = DJAnalyses(directory: folder.appendingPathComponent("limit \(limit)"))
            for item in try songs(6) {
                _ = try await DJAnalyzer.cached(item.url, in: analyses, limit: limit, hears: { true }) { _ in Self.track() }
            }
            XCTAssertEqual(analyses.usage().count, left)
        }
        XCTAssertTrue(DJAnalyses.choices.contains(DJAnalyses.defaultLimit))
        XCTAssertTrue(DJAnalyses.choices.contains(0))
    }

    /// Real resume data of libtorrent 1.2.20: three files, a piece of the first one missing.
    func testStreamCacheFileIsFoundAtPlayback() async throws {
        let resume = try XCTUnwrap(TorrentResume(Fixture.data("album.fastresume")))
        let album = "Björk - Été [FLAC]/CD1/"
        XCTAssertEqual(resume.fileNames, ["02 - Second Song.flac", "01 - Première.flac", "03 - Third Song.flac"].map { album + $0 })
        XCTAssertEqual((0...3).map(resume.isComplete), [false, true, true, false])

        // All there in size, as the engine leaves them.
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(album), withIntermediateDirectories: true)
        for (name, size) in zip(resume.fileNames, resume.fileSizes) { try Data(count: Int(size)).write(to: folder.appendingPathComponent(name)) }
        func matcher(_ title: String, _ number: Int) -> TrackFileMatcher {
            TrackFileMatcher(wanted: .init(title: title, trackNumber: number, discNumber: 1, duration: 200))
        }
        XCTAssertNil(resume.file(for: matcher("Second Song", 2), in: folder).url, "a piece is missing")
        let prepared = try XCTUnwrap(resume.file(for: matcher("Première", 1), in: folder).url)

        // Prepared, then asked for under the URL the engine gives the player.
        let analyses = DJAnalyses(directory: folder.appendingPathComponent("analyses"))
        _ = try await DJAnalyzer.cached(prepared, in: analyses, limit: 0, hears: { true }) { _ in Self.track() }
        let played = NSURL.fileURL(withPath: folder.path + "/" + resume.fileNames[1])
        XCTAssertNotNil(analyses.track(for: played, hears: { true }))

        try FileManager.default.removeItem(at: prepared)
        XCTAssertNil(resume.file(for: matcher("Première", 1), in: folder).url, "deleted since")
    }

    func testDamagedResumeDataIsRefused() throws {
        let whole = try Fixture.data("album.fastresume")
        for count in [0, 1, 40, whole.count / 2, whole.count - 1] { XCTAssertNil(TorrentResume(whole.prefix(count)), "\(count)") }
        for text in ["i5e", "d4:infoi1ee", "99999999999999999999:a", "-1:a", String(repeating: "l", count: 5000)] {
            XCTAssertNil(TorrentResume(Data(text.utf8)), text)
        }
        let outside = "d4:infod5:filesld6:lengthi5e4:pathl2:..1:aeee4:name1:x12:piece lengthi16ee6:pieces1:\u{1}e"
        XCTAssertNil(TorrentResume(Data(outside.utf8)))
        XCTAssertNotNil(TorrentResume(Data(outside.replacingOccurrences(of: "2:..", with: "2:ok").utf8)))
    }

    /// A download's and a YouTube file's: the same path, however the URL was made.
    func testNameIsThePathsAndTheSizes() throws {
        let file = folder.appendingPathComponent("youtube-1/Été.m4a")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 5).write(to: file)
        let name = DJAnalyzer.name(of: file)
        XCTAssertEqual(name, DJAnalyzer.name(of: folder.appendingPathComponent("youtube-1", isDirectory: true).appendingPathComponent("Été").appendingPathExtension("m4a")))
        XCTAssertEqual(name, DJAnalyzer.name(of: URL(fileURLWithPath: folder.path + "/youtube-1/../youtube-1/Été.m4a")))
        try Data(count: 6).write(to: file)
        XCTAssertNotEqual(name, DJAnalyzer.name(of: file))
    }

    // MARK: The list

    @MainActor
    private func preparer(_ analyses: DJAnalyses, _ log: Log, wait: @escaping @MainActor () -> DJPreparer.Wait? = { nil },
                          analyse: @escaping @Sendable (URL) async throws -> DJTrack = { _ in DJPreparerTests.track() }) -> DJPreparer {
        DJPreparer(kept: { analyses.track(for: $0, hears: { true }) }, analyse: { url in
            await log.note(url)
            let track = try await analyse(url)
            try analyses.keep(track, for: url)
            return track
        }, wait: wait, poll: .milliseconds(5))
    }

    @MainActor
    private func until(_ done: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<1000 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done(), line: line)
    }

    @MainActor
    func testSkipsThoseAlreadyDoneAndCountsTheRest() async throws {
        let analyses = DJAnalyses(directory: folder.appendingPathComponent("analyses")), log = Log()
        let items = try songs(5)
        try analyses.keep(Self.track(), for: items[1].url)
        try analyses.keep(Self.track(refusal: "no kick"), for: items[2].url)
        let preparer = preparer(analyses, log, analyse: { url in
            if url.lastPathComponent == "song 3.flac" { throw DJRefusal("no steady beat") }
            return Self.track()
        })
        var found: [String] = [], overs = 0
        preparer.start(items, left: 1, missing: 12, found: { id, _ in found.append(id) }, over: { _ in overs += 1 })
        XCTAssertTrue(preparer.isRunning)
        try await until { preparer.progress?.isOver == true }
        let asked = await log.asked
        XCTAssertEqual(asked, ["song 0.flac", "song 3.flac", "song 4.flac"])
        XCTAssertEqual(Set(found), ["0", "1", "2", "4"])
        let progress = try XCTUnwrap(preparer.progress)
        XCTAssertEqual([progress.total, progress.ready, progress.left, progress.missing, progress.done], [6, 3, 3, 12, 6])
        XCTAssertEqual(overs, 1)
    }

    @MainActor
    func testStopKeepsWhatIsDone() async throws {
        let analyses = DJAnalyses(directory: folder.appendingPathComponent("analyses")), log = Log()
        let items = try songs(4)
        let preparer = preparer(analyses, log, analyse: { url in
            if url.lastPathComponent != "song 0.flac" { try await Task.sleep(for: .seconds(60)) }
            return Self.track()
        })
        preparer.start(items) { _, _ in } over: { _ in XCTFail("stopped, not over") }
        try await until { preparer.progress?.done == 1 }
        preparer.stop()
        XCTAssertNil(preparer.progress)
        XCTAssertFalse(preparer.isRunning)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertNil(preparer.progress)
        XCTAssertEqual(analyses.usage().count, 1)
        let asked = await log.asked
        XCTAssertLessThanOrEqual(asked.count, 2)
    }

    @MainActor
    func testPlaybackGoesFirst() async throws {
        let analyses = DJAnalyses(directory: folder.appendingPathComponent("analyses")), log = Log()
        let preparer = preparer(analyses, log, analyse: { _ in
            try await Task.sleep(for: .milliseconds(100))
            return Self.track()
        })
        preparer.start(try songs(1))
        for _ in 0..<1000 where await log.asked.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        preparer.playbackWorks = true
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(preparer.progress?.done, 0)
        var asked = await log.asked
        XCTAssertEqual(asked.count, 1, "nothing meanwhile")
        preparer.playbackWorks = false
        try await until { preparer.progress?.isOver == true }
        asked = await log.asked
        XCTAssertEqual(asked.count, 2, "the same one again")
        XCTAssertEqual(preparer.progress?.ready, 1)
    }

    @MainActor
    func testHeatPauses() async throws {
        let analyses = DJAnalyses(directory: folder.appendingPathComponent("analyses")), log = Log()
        var hot = true
        let preparer = preparer(analyses, log, wait: { hot ? .hot : nil })
        preparer.start(try songs(2))
        try await until { preparer.progress?.isHot == true }
        var asked = await log.asked
        XCTAssertTrue(asked.isEmpty)
        hot = false
        try await until { preparer.progress?.isOver == true }
        XCTAssertEqual(preparer.progress?.isHot, false)
        asked = await log.asked
        XCTAssertEqual(asked.count, 2)
    }

    /// A disk that takes nothing more, made up with a folder closed to writing.
    @MainActor
    func testStopsWhenNothingCanBeKept() async throws {
        let analyses = DJAnalyses(directory: folder.appendingPathComponent("analyses")), log = Log()
        let items = try songs(4), directory = analyses.directory.path
        func close(_ closed: Bool) throws { try FileManager.default.setAttributes([.posixPermissions: closed ? 0o500 : 0o700], ofItemAtPath: directory) }
        defer { try? close(false) }
        let preparer = DJPreparer(kept: { analyses.track(for: $0, hears: { true }) }, analyse: { url in
            await log.note(url)
            if url.lastPathComponent == "song 1.flac" { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory) }
            return try await DJAnalyzer.cached(url, in: analyses, limit: 0, mustKeep: true, hears: { true }) { _ in Self.track() }
        }, wait: { nil }, poll: .milliseconds(5))
        var found: [String] = [], overs = 0
        preparer.start(items, found: { id, _ in found.append(id) }, over: { _ in overs += 1 })
        try await until { preparer.progress?.isOver == true }
        var progress = try XCTUnwrap(preparer.progress)
        XCTAssertTrue(progress.isNotKept)
        XCTAssertEqual([progress.total, progress.ready, progress.left, analyses.usage().count, overs], [4, 1, 0, 1, 1])
        XCTAssertEqual(found, ["0"])
        let asked = await log.asked
        XCTAssertEqual(asked, ["song 0.flac", "song 1.flac"], "no work for nothing")

        // Playing, the transition does without the file.
        _ = try await DJAnalyzer.cached(items[2].url, in: analyses, limit: 0, hears: { true }) { _ in Self.track() }
        XCTAssertEqual(analyses.usage().count, 1)

        // Room again: the rest is done.
        try close(false)
        let again = self.preparer(analyses, log)
        again.start(items)
        try await until { again.progress?.isOver == true }
        progress = try XCTUnwrap(again.progress)
        XCTAssertFalse(progress.isNotKept)
        XCTAssertEqual(progress.ready, 4)
    }

    @MainActor
    func testNoMoreThanAreKept() async throws {
        let analyses = DJAnalyses(directory: folder.appendingPathComponent("analyses")), log = Log()
        let preparer = preparer(analyses, log)
        preparer.start(try songs(5), limit: 3)
        try await until { preparer.progress?.isOver == true }
        XCTAssertEqual(preparer.progress?.ready, 3)
        XCTAssertEqual(preparer.progress?.beyond, 2)
        preparer.start(try songs(5), limit: 0)
        try await until { preparer.progress?.isOver == true }
        XCTAssertEqual(preparer.progress?.ready, 5)
    }
}
