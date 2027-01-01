import AudioToolbox
import CryptoKit
import Foundation

/// A file named by its sound alone: the same track downloaded on two devices,
/// or moved, or tagged again, has the same name and so the same analysis.
enum DJSound {
    /// nil when the system cannot open it. Reads some packets, still
    /// compressed, at its start, in its middle and at its end.
    static func name(of url: URL) -> String? {
        var opened: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &opened) == noErr, let file = opened else { return nil }
        defer { AudioFileClose(file) }
        func read<T>(_ property: AudioFilePropertyID, into value: inout T) -> Bool {
            var size = UInt32(MemoryLayout<T>.size)
            return withUnsafeMutableBytes(of: &value) { AudioFileGetProperty(file, property, &size, $0.baseAddress!) } == noErr
        }
        var format = AudioStreamBasicDescription(), packets: Int64 = 0, longest: UInt32 = 0
        guard read(kAudioFilePropertyDataFormat, into: &format), read(kAudioFilePropertyAudioDataPacketCount, into: &packets), packets > 0,
              read(kAudioFilePropertyPacketSizeUpperBound, into: &longest), longest > 0, longest < 1 << 20 else { return nil }
        // Where the sound starts in the first packets: the times of an analysis depend on it.
        var table = AudioFilePacketTableInfo()
        if !read(kAudioFilePropertyPacketTableInfo, into: &table) { table = AudioFilePacketTableInfo() }
        var hash = SHA256()
        hash.update(data: Data("\(format.mFormatID)|\(format.mSampleRate)|\(format.mChannelsPerFrame)|\(packets)|\(table.mPrimingFrames)|\(table.mNumberValidFrames)|\(DJTrack.version)".utf8))
        let each = 64
        var bytes = [UInt8](repeating: 0, count: each * Int(longest))
        for start in [0, packets / 2, max(0, packets - Int64(each))] {
            var size = UInt32(bytes.count), count = UInt32(each)
            var packs = [AudioStreamPacketDescription](repeating: .init(), count: each)
            let status = AudioFileReadPacketData(file, false, &size, &packs, start, &count, &bytes)
            guard status == noErr || status == kAudioFileEndOfFileError, count > 0 else { return nil }
            hash.update(data: bytes[..<Int(size)])
        }
        return DJAnalyses.soundPrefix + hash.finalize().prefix(12).map { String(format: "%02x", $0) }.joined() + ".json"
    }
}
