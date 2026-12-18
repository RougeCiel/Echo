import AVFoundation
import XCTest
@testable import EchoKit

// The pieces of YouTube audio as local files: the HLS media playlist, packed
// audio, YouTube's loudness, and ReplayGain in MP4 files.

final class HLSMediaPlaylistTests: XCTestCase {
    private let base = URL(string: "https://example.com/hls/audio/index.m3u8")!

    func testRecordedAudioPlaylist() throws {
        let url = URL(string: "https://manifest.googlevideo.com/api/manifest/hls_playlist/index.m3u8")!
        let playlist = try HLSMediaPlaylist.parse(try YouTubeFixture.text("hls-audio.m3u8"), url: url)
        XCTAssertEqual(playlist.segments.count, 41)
        XCTAssertNil(playlist.initMap)
        XCTAssertFalse(playlist.isFragmentedMP4)
        XCTAssertEqual(playlist.duration, 40 * 7 + 7.68, accuracy: 1e-9)
        XCTAssertEqual(playlist.segments.first?.duration, 7)
        XCTAssertEqual(playlist.parts, playlist.segments)
        for segment in playlist.segments {
            XCTAssertTrue(segment.url.host?.hasSuffix(".googlevideo.com") == true, segment.url.absoluteString)
            XCTAssertTrue(segment.url.path.contains("/itag/234/"))
            XCTAssertNil(segment.byteRange)
            XCTAssertNil(segment.rangeHeader)
        }
        XCTAssertTrue(playlist.segments[1].url.path.contains("/begin/7000/"))
    }

    func testRelativeURIsInitMapAndByteRanges() throws {
        let text = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-TARGETDURATION:10
        #EXT-X-KEY:METHOD=NONE
        #EXT-X-MAP:URI="init.mp4",BYTERANGE="720@0"
        #EXTINF:9.5,
        #EXT-X-BYTERANGE:1000@720
        media.mp4
        #EXTINF:10.0,first part
        #EXT-X-BYTERANGE:500
        media.mp4
        #EXTINF:2.25,
        /other/seg3.m4s
        #EXT-X-ENDLIST
        """
        let playlist = try HLSMediaPlaylist.parse(text, url: base)
        XCTAssertTrue(playlist.isFragmentedMP4)
        XCTAssertEqual(playlist.initMap, .init(url: URL(string: "https://example.com/hls/audio/init.mp4")!, duration: 0, byteRange: 0..<720))
        XCTAssertEqual(playlist.initMap?.rangeHeader, "bytes=0-719")
        XCTAssertEqual(playlist.segments.map(\.url.absoluteString), ["https://example.com/hls/audio/media.mp4",
                                                                    "https://example.com/hls/audio/media.mp4",
                                                                    "https://example.com/other/seg3.m4s"])
        XCTAssertEqual(playlist.segments.map(\.byteRange), [720..<1720, 1720..<2220, nil], "an offset continues from the previous range")
        XCTAssertEqual(playlist.segments.map(\.rangeHeader), ["bytes=720-1719", "bytes=1720-2219", nil])
        XCTAssertEqual(playlist.duration, 21.75, accuracy: 1e-9)
        XCTAssertEqual(playlist.parts.first, playlist.initMap)
        XCTAssertEqual(playlist.parts.count, 4)
    }

    func testRejects() {
        func failure(_ text: String) -> HLSMediaPlaylist.Failure? {
            do { _ = try HLSMediaPlaylist.parse(text, url: base); return nil } catch { return error as? HLSMediaPlaylist.Failure }
        }
        let vod = "#EXTM3U\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:7.0,\na.aac\n"
        XCTAssertNil(failure(vod))
        XCTAssertNil(failure("\u{FEFF}#EXTM3U\n#EXTINF:7.0,\na.aac\n#EXT-X-ENDLIST\n"), "BOM, and ENDLIST without a type")
        XCTAssertNil(failure("#EXTM3U\n#EXT-X-PLAYLIST-TYPE:EVENT\n#EXTINF:7,\na.aac\n#EXT-X-ENDLIST"), "an ended event")
        XCTAssertEqual(failure("<html></html>"), .notAPlaylist)
        XCTAssertEqual(failure(""), .notAPlaylist)
        XCTAssertEqual(failure(try! YouTubeFixture.text("hls-master.m3u8")), .masterPlaylist)
        XCTAssertEqual(failure(vod.replacingOccurrences(of: "#EXTINF", with: "#EXT-X-KEY:METHOD=AES-128,URI=\"k\"\n#EXTINF")),
                       .encrypted(method: "AES-128"))
        XCTAssertEqual(failure(vod.replacingOccurrences(of: "#EXTINF", with: "#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"k\"\n#EXTINF")),
                       .encrypted(method: "SAMPLE-AES"))
        XCTAssertEqual(failure("#EXTM3U\n#EXTINF:7.0,\na.aac\n"), .live)
        XCTAssertEqual(failure("#EXTM3U\n#EXT-X-PLAYLIST-TYPE:EVENT\n#EXTINF:7.0,\na.aac\n"), .live)
        XCTAssertEqual(failure("#EXTM3U\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-ENDLIST\n"), .noSegments)
        XCTAssertEqual(failure("#EXTM3U\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MAP:URI=\"a.mp4\"\n#EXTINF:1,\n1.m4s\n#EXT-X-MAP:URI=\"b.mp4\"\n#EXTINF:1,\n2.m4s\n"),
                       .unsupported("several EXT-X-MAP"))
    }
}

final class PackedAudioTests: XCTestCase {
    /// The ADTS header of YouTube's AAC-LC 44.1 kHz stereo frames.
    private let adts: [UInt8] = [0xFF, 0xF1, 0x50, 0x80, 0x2E, 0x7F, 0xFC, 0x21, 0x1A]

    /// An HLS packed-audio segment's tag, as YouTube's: ID3v2.4, 63 bytes, one PRIV
    /// frame com.apple.streaming.transportStreamTimestamp (an 8-byte 33-bit PTS).
    private func timestampTag(footer: Bool = false) -> [UInt8] {
        let owner = Array("com.apple.streaming.transportStreamTimestamp".utf8) + [0]
        let body = owner + [0, 0, 0, 0, 0, 0x0A, 0x8C, 0x00]
        let frame = Array("PRIV".utf8) + [0, 0, 0, UInt8(body.count), 0, 0] + body
        XCTAssertEqual(frame.count, 63)
        return Array("ID3".utf8) + [4, 0, footer ? 0x10 : 0, 0, 0, 0, UInt8(frame.count)] + frame
            + (footer ? Array("3DI".utf8) + [4, 0, 0x10, 0, 0, 0, UInt8(frame.count)] : [])
    }

    func testStripsTheHLSTimestampTag() {
        let segment = Data(timestampTag() + adts + [1, 2, 3])
        XCTAssertEqual(PackedAudio.id3TagLength(segment), 73)
        let payload = PackedAudio.strippingID3(segment)
        XCTAssertEqual([UInt8](payload), adts + [1, 2, 3])
        XCTAssertTrue(PackedAudio.isADTS(payload))
        XCTAssertFalse(PackedAudio.isADTS(segment))
    }

    func testFooterAndSlices() {
        let segment = Data([9, 9] + timestampTag(footer: true) + adts).dropFirst(2)
        XCTAssertEqual(PackedAudio.id3TagLength(segment), 83)
        XCTAssertEqual([UInt8](PackedAudio.strippingID3(segment)), adts)
    }

    func testLeavesOtherDataAlone() {
        let raw = Data(adts + [7])
        XCTAssertEqual(PackedAudio.strippingID3(raw), raw)
        let notSyncsafe = Data(Array("ID3".utf8) + [4, 0, 0, 0, 0, 0x80, 0x10] + adts)
        XCTAssertEqual(PackedAudio.strippingID3(notSyncsafe), notSyncsafe)
        XCTAssertEqual(PackedAudio.strippingID3(Data("ID3".utf8)), Data("ID3".utf8))
        XCTAssertEqual(PackedAudio.strippingID3(Data()), Data())
        XCTAssertTrue(PackedAudio.strippingID3(Data(timestampTag().dropLast(5))).isEmpty, "a truncated tag leaves nothing")
        XCTAssertFalse(PackedAudio.isADTS(Data([0x47, 0x40, 0x11, 0x10, 0, 0, 0])), "MPEG-TS")
        XCTAssertFalse(PackedAudio.isADTS(Data([0xFF, 0xF1])))
    }
}

final class YouTubeLoudnessTests: XCTestCase {
    private let master = URL(string: "https://example.com/hls/master.m3u8")!

    func testRecordedMasterLoudness() throws {
        let rendition = try XCTUnwrap(YouTubeHLS.audioRendition(in: try YouTubeFixture.text("hls-master.m3u8"), masterURL: master))
        XCTAssertEqual(rendition.loudness, -11.010)
    }

    func testLoudnessOfTheRenditionThenOfItsVariants() {
        let manifest = """
        #EXTM3U
        #EXT-X-MEDIA:URI="234.m3u8",TYPE=AUDIO,GROUP-ID="234",DEFAULT=YES
        #EXT-X-MEDIA:URI="233.m3u8",TYPE=AUDIO,GROUP-ID="233",YT-EXT-ABSOLUTE-LOUDNESS=-20,DEFAULT=YES
        #EXT-X-STREAM-INF:BANDWIDTH=1,CODECS="mp4a.40.5",YT-EXT-ABSOLUTE-LOUDNESS=-21.5,AUDIO="233"
        a.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2,CODECS="mp4a.40.2",YT-EXT-ABSOLUTE-LOUDNESS=-9.25,AUDIO="234"
        b.m3u8
        """
        XCTAssertEqual(YouTubeHLS.audioRendition(in: manifest, masterURL: master)?.loudness, -9.25)
        let without = manifest.replacingOccurrences(of: ",YT-EXT-ABSOLUTE-LOUDNESS=-9.25", with: "")
        XCTAssertNil(YouTubeHLS.audioRendition(in: without, masterURL: master)?.loudness)
        XCTAssertNil(YouTubeHLS.loudness(of: "#EXT-X-MEDIA:YT-EXT-ABSOLUTE-LOUDNESS=nan"))
    }

    func testLoudnessAsReplayGain() {
        let tags = ReplayGainTags.fromLoudness(-11.010, peak: 1.042132)
        XCTAssertEqual(tags.trackGain ?? .nan, -6.99, accuracy: 1e-9)
        XCTAssertEqual(tags.trackPeak, 1.042132)
        XCTAssertNil(tags.albumGain)
        XCTAssertEqual(tags.fields.map(\.name), ["replaygain_track_gain", "replaygain_track_peak"])
        XCTAssertEqual(tags.fields.map(\.value), ["-6.99 dB", "1.042132"])
        XCTAssertEqual(ReplayGainTags.fromLoudness(-20, peak: nil).fields.map(\.value), ["2.00 dB"])
        XCTAssertEqual(ReplayGainTags.fromLoudness(nil, peak: 0.5).fields.map(\.name), ["replaygain_track_peak"])
        XCTAssertEqual(ReplayGainTags.gainText(-0.004), "-0.00 dB")
        XCTAssertEqual(ReplayGainTags.peakText(1), "1.000000")
        let all = ReplayGainTags(trackGain: 1, trackPeak: 0.9, albumGain: -2.345, albumPeak: 0.95)
        XCTAssertEqual(all.fields.map(\.name), ["replaygain_track_gain", "replaygain_track_peak", "replaygain_album_gain", "replaygain_album_peak"])
        XCTAssertEqual(all.fields[2].value, "-2.35 dB")

        // Applied: -6.99 dB; +2 dB is capped by the peak so it does not clip.
        XCTAssertEqual(AudioEffects(replayGain: .track).gain(for: tags), Float(pow(10, -6.99 / 20)), accuracy: 1e-5)
        XCTAssertEqual(AudioEffects(replayGain: .track).gain(for: .fromLoudness(-20, peak: 1.1)), Float(1 / 1.1), accuracy: 1e-6)
    }
}

final class MP4ReplayGainTests: XCTestCase {
    private func be32(_ n: Int) -> [UInt8] { [UInt8(n >> 24 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] }
    private func box(_ type: [UInt8], _ body: [UInt8]) -> [UInt8] { be32(8 + body.count) + type + body }
    private func box(_ type: String, _ body: [UInt8]) -> [UInt8] { box(Array(type.utf8), body) }
    private func fullBox(_ type: String, _ body: [UInt8]) -> [UInt8] { box(type, [0, 0, 0, 0] + body) }

    private func freeform(_ name: String, _ value: String, mean: String = "com.apple.iTunes") -> [UInt8] {
        box("----", fullBox("mean", Array(mean.utf8)) + fullBox("name", Array(name.utf8))
            + box("data", [0, 0, 0, 1, 0, 0, 0, 0] + Array(value.utf8)))
    }

    /// ftyp, moov (mvhd, udta/meta/hdlr+ilst) and mdat, in either order.
    private func mp4(_ items: [[UInt8]], moovFirst: Bool = true, fullMeta: Bool = true, audioBytes: Int = 64) -> [UInt8] {
        let ftyp = box("ftyp", Array("M4A ".utf8) + [0, 0, 2, 0] + Array("M4A isommp42".utf8))
        let hdlr = fullBox("hdlr", [0, 0, 0, 0] + Array("mdirappl".utf8) + [UInt8](repeating: 0, count: 9))
        let ilst = box("ilst", items.flatMap { $0 })
        let meta = fullMeta ? fullBox("meta", hdlr + ilst) : box("meta", hdlr + ilst)
        let moov = box("moov", box("mvhd", [UInt8](repeating: 0, count: 100)) + box("udta", meta))
        let mdat = box("mdat", [UInt8](repeating: 0xAB, count: audioBytes))
        return ftyp + (moovFirst ? moov + mdat : mdat + moov)
    }

    private func items() -> [[UInt8]] {
        let title: [UInt8] = box([0xA9] + Array("nam".utf8), box("data", [0, 0, 0, 1, 0, 0, 0, 0] + Array("Jealous".utf8)))
        return [title, freeform("replaygain_track_gain", "-6.99 dB"), freeform("REPLAYGAIN_TRACK_PEAK", "1.042132"),
                freeform("replaygain_album_gain", "-7.50 dB", mean: "org.hydrogenaudio.replaygain"), freeform("iTunSMPB", " 00000000")]
    }

    func testReadsFreeformAtoms() throws {
        let tags = try XCTUnwrap(ReplayGainTags.read(Data(mp4(items()))))
        XCTAssertEqual(tags, ReplayGainTags(trackGain: -6.99, trackPeak: 1.042132, albumGain: -7.5))
        XCTAssertEqual(try XCTUnwrap(ReplayGainTags.read(Data(mp4(items(), fullMeta: false)))).trackGain, -6.99,
                       "QuickTime's meta without version and flags")
        XCTAssertNil(ReplayGainTags.read(Data(mp4([items()[0]]))), "no ReplayGain")
        XCTAssertTrue(ReplayGainTags.isMP4(Data(mp4([]))))
        XCTAssertFalse(ReplayGainTags.isMP4(Data("fLaC0000".utf8)))
    }

    func testMoovAfterTheAudio() throws {
        let file = Data(mp4(items(), moovFirst: false, audioBytes: 2 << 20))
        let head = file.prefix(1 << 20)
        XCTAssertNil(ReplayGainTags.read(head), "the moov is not in the head")
        var bytesRead = 0
        let tags = ReplayGainTags.readMP4(length: Int64(file.count)) { offset, count in
            let start = Int(offset)
            guard start < file.count else { return nil }
            bytesRead += min(count, file.count - start)
            return file.subdata(in: start..<min(file.count, start + count))
        }
        XCTAssertEqual(tags?.trackGain, -6.99)
        XCTAssertEqual(tags?.trackPeak, 1.042132)
        XCTAssertLessThan(bytesRead, 2_000, "box headers and the moov only")
    }

    func testLargeSizeBoxesAndDamage() throws {
        // A 64-bit mdat size, then the moov.
        let audio = [UInt8](repeating: 0, count: 32)
        let mdat64 = be32(1) + Array("mdat".utf8) + [0, 0, 0, 0] + be32(16 + audio.count) + audio
        let whole = mp4(items())
        let ftypLength = 8 + 4 + 4 + 12
        let moov = Array(whole[ftypLength..<(whole.count - 8 - 64)])
        let file = Array(whole[0..<ftypLength]) + mdat64 + moov
        XCTAssertEqual(ReplayGainTags.read(Data(file))?.trackGain, -6.99)
        XCTAssertEqual(ReplayGainTags.readMP4(length: Int64(file.count)) { o, c in
            Data(file[Int(o)..<min(file.count, Int(o) + c)])
        }?.trackGain, -6.99)
        // Cut short: nothing, no crash.
        for cut in stride(from: 0, to: whole.count, by: 7) { _ = ReplayGainTags.read(Data(whole.prefix(cut))) }
        XCTAssertNil(ReplayGainTags.readMP4(length: 10_000) { _, _ in nil })
        var bad = whole
        bad[ftypLength] = 0xFF // moov size beyond the file
        XCTAssertNil(ReplayGainTags.read(Data(bad)))
    }

    /// A real M4A from AVFoundation, tagged the way YouTubeAudioFiles tags its files.
    func testAVFoundationFilesReadBack() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("echo-mp4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("tone.m4a")
        do {
            let file = try AVAudioFile(forWriting: source, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
                                                                      AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000])
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100))
            buffer.frameLength = 44100
            for channel in 0..<2 {
                for i in 0..<44100 { buffer.floatChannelData![channel][i] = 0.5 * sin(2 * .pi * 440 * Float(i) / 44100) }
            }
            try file.write(from: buffer)
        }
        let tags = ReplayGainTags.fromLoudness(-11.010, peak: 0.5)
        for fastStart in [true, false] {
            let out = dir.appendingPathComponent("tagged-\(fastStart).m4a")
            let session = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetPassthrough))
            let title = AVMutableMetadataItem()
            title.identifier = .iTunesMetadataSongName
            title.value = "Jealous" as NSString
            session.metadata = [title] + tags.fields.map { field in
                let item = AVMutableMetadataItem()
                item.keySpace = AVMetadataKeySpace(rawValue: "itlk")
                item.key = "com.apple.iTunes.\(field.name)" as NSString
                item.value = field.value as NSString
                return item
            }
            session.shouldOptimizeForNetworkUse = fastStart
            session.outputURL = out
            session.outputFileType = .m4a
            await session.export()
            XCTAssertEqual(session.status, .completed, session.error?.localizedDescription ?? "")

            let data = try Data(contentsOf: out)
            let boxes = MP4Box.children([UInt8](data), in: 0..<data.count).map(\.type)
            let moov = try XCTUnwrap(boxes.firstIndex(of: "moov")), mdat = try XCTUnwrap(boxes.firstIndex(of: "mdat"))
            if fastStart { XCTAssertLessThan(moov, mdat, "fast start: moov first") }
            let read = try XCTUnwrap(ReplayGainTags.read(data), "fast start \(fastStart), boxes \(boxes)")
            XCTAssertEqual(read.trackGain, -6.99)
            XCTAssertEqual(read.trackPeak, 0.5)
            let handle = try FileHandle(forReadingFrom: out)
            defer { try? handle.close() }
            let sought = ReplayGainTags.readMP4(length: Int64(data.count)) { offset, count in
                try? handle.seek(toOffset: UInt64(offset))
                return try? handle.read(upToCount: count)
            }
            XCTAssertEqual(sought, read)
        }
    }
}
