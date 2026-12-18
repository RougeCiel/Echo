import Foundation

/// Output effects after the equalizer: loudness normalization (ReplayGain),
/// mono, and crossfeed for headphones.
public struct AudioEffects: Codable, Equatable, Sendable {
    public enum ReplayGainMode: String, Codable, CaseIterable, Sendable {
        case off, track, album
    }

    /// How much of each channel reaches the other ear, low-passed (Bauer-style).
    public enum Crossfeed: String, Codable, CaseIterable, Sendable {
        case off, light, medium, strong

        /// Level of the opposite channel and its low-pass cutoff.
        var mix: (level: Float, cutoff: Double) {
            switch self {
            case .off: return (0, 700)
            case .light: return (0.18, 700)
            case .medium: return (0.28, 700)
            case .strong: return (0.4, 650)
            }
        }
    }

    public static let preampRange: ClosedRange<Double> = -15...15

    public var replayGain: ReplayGainMode
    /// Added to the ReplayGain value (+6 dB brings it near commercial loudness).
    public var replayGainPreamp: Double
    public var mono: Bool
    public var crossfeed: Crossfeed
    /// AutoEQ correction for the user's headphones; nil when off.
    public var headphone: HeadphoneProfile?

    public init(replayGain: ReplayGainMode = .off, replayGainPreamp: Double = 0, mono: Bool = false, crossfeed: Crossfeed = .off,
                headphone: HeadphoneProfile? = nil) {
        self.replayGain = replayGain
        self.replayGainPreamp = replayGainPreamp
        self.mono = mono
        self.crossfeed = crossfeed
        self.headphone = headphone
    }

    /// Nothing for `EffectsChain` to do (the headphone correction has its own chain).
    public var isNeutral: Bool { replayGain == .off && !mono && crossfeed == .off }

    /// Linear gain for a file's tags; 1 when off or untagged. Never more than
    /// the peak allows, so normalization does not clip.
    public func gain(for tags: ReplayGainTags?) -> Float {
        guard replayGain != .off, let tags else { return 1 }
        let pick = replayGain == .album ? (tags.albumGain ?? tags.trackGain, tags.albumPeak ?? tags.trackPeak)
                                        : (tags.trackGain ?? tags.albumGain, tags.trackPeak ?? tags.albumPeak)
        guard let db = pick.0 else { return 1 }
        var linear = pow(10, (db + replayGainPreamp) / 20)
        if let peak = pick.1, peak > 0 { linear = min(linear, 1 / peak) }
        return Float(linear)
    }
}

/// Mono and crossfeed on non-interleaved stereo; other layouts pass through.
public final class EffectsChain {
    private var effects = AudioEffects()
    private let sampleRate: Double
    /// One-pole low-pass states of the crossfed signals (into L, into R).
    private var lpL: Float = 0, lpR: Float = 0
    private var alpha: Float = 0

    public init(sampleRate: Double) { self.sampleRate = sampleRate }

    public func configure(_ effects: AudioEffects) {
        self.effects = effects
        alpha = Float(1 - exp(-2 * Double.pi * effects.crossfeed.mix.cutoff / sampleRate))
    }

    /// `gain`: ReplayGain's, applied to every channel first.
    public func process(_ buffers: [UnsafeMutablePointer<Float>], frames: Int, gain: Float) {
        if gain != 1 {
            for samples in buffers { for i in 0..<frames { samples[i] *= gain } }
        }
        guard buffers.count == 2 else { return }
        let l = buffers[0], r = buffers[1]
        if effects.mono {
            for i in 0..<frames {
                let m = (l[i] + r[i]) * 0.5
                l[i] = m
                r[i] = m
            }
        } else if effects.crossfeed != .off {
            let level = effects.crossfeed.mix.level
            let norm = 1 / (1 + level)
            var a = lpL, b = lpR
            for i in 0..<frames {
                let left = l[i], right = r[i]
                a += alpha * (right - a)  // right channel, low-passed, heard by the left ear
                b += alpha * (left - b)
                l[i] = (left + level * a) * norm
                r[i] = (right + level * b) * norm
            }
            lpL = abs(a) < 1e-15 ? 0 : a
            lpR = abs(b) < 1e-15 ? 0 : b
        }
    }
}

/// ReplayGain values as tagged in a file.
public struct ReplayGainTags: Equatable, Sendable {
    public var trackGain: Double?
    public var trackPeak: Double?
    public var albumGain: Double?
    public var albumPeak: Double?

    public init(trackGain: Double? = nil, trackPeak: Double? = nil, albumGain: Double? = nil, albumPeak: Double? = nil) {
        self.trackGain = trackGain
        self.trackPeak = trackPeak
        self.albumGain = albumGain
        self.albumPeak = albumPeak
    }

    var isEmpty: Bool { trackGain == nil && albumGain == nil }

    /// From the first bytes of a file: FLAC Vorbis comments, ID3v2 TXXX
    /// frames (MP3), or iTunes freeform atoms (MP4/M4A, when its `moov` is in
    /// `data`; else see `readMP4(length:read:)`). Nil when the file has none.
    public static func read(_ data: Data) -> ReplayGainTags? {
        let bytes = [UInt8](data)
        var tags = ReplayGainTags()
        if isMP4(data) {
            readMP4(bytes, in: 0..<bytes.count) { tags.set($0, $1) }
        } else if bytes.starts(with: Array("fLaC".utf8)) {
            readFLAC(bytes) { tags.set($0, $1) }
        } else if bytes.starts(with: Array("ID3".utf8)) {
            readID3(bytes) { tags.set($0, $1) }
            // A FLAC with an ID3 header in front.
            if tags.isEmpty, let start = id3Size(bytes), start + 4 <= bytes.count, Array(bytes[start..<start + 4]) == Array("fLaC".utf8) {
                readFLAC(Array(bytes[start...])) { tags.set($0, $1) }
            }
        }
        return tags.isEmpty ? nil : tags
    }

    mutating func set(_ key: String, _ value: String) {
        let number = Double(value.lowercased().replacingOccurrences(of: "db", with: "")
            .trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
        switch key.uppercased() {
        case "REPLAYGAIN_TRACK_GAIN": trackGain = number
        case "REPLAYGAIN_TRACK_PEAK": trackPeak = number
        case "REPLAYGAIN_ALBUM_GAIN": albumGain = number
        case "REPLAYGAIN_ALBUM_PEAK": albumPeak = number
        default: break
        }
    }

    private static func readFLAC(_ b: [UInt8], _ found: (String, String) -> Void) {
        var p = 4
        while p + 4 <= b.count {
            let header = b[p]
            let length = Int(b[p + 1]) << 16 | Int(b[p + 2]) << 8 | Int(b[p + 3])
            p += 4
            if header & 0x7F == 4 { // VORBIS_COMMENT
                var q = p
                func le32() -> Int? {
                    guard q + 4 <= b.count else { return nil }
                    defer { q += 4 }
                    return Int(b[q]) | Int(b[q + 1]) << 8 | Int(b[q + 2]) << 16 | Int(b[q + 3]) << 24
                }
                guard let vendor = le32() else { return }
                q += vendor
                guard let count = le32() else { return }
                for _ in 0..<min(count, 1000) {
                    guard let n = le32(), q + n <= b.count else { return }
                    if let s = String(bytes: b[q..<q + n], encoding: .utf8), let eq = s.firstIndex(of: "=") {
                        found(String(s[..<eq]), String(s[s.index(after: eq)...]))
                    }
                    q += n
                }
                return
            }
            if header & 0x80 != 0 { return } // last block
            p += length
        }
    }

    static func id3Size(_ b: [UInt8]) -> Int? {
        guard b.count >= 10 else { return nil }
        let size = Int(b[6] & 0x7F) << 21 | Int(b[7] & 0x7F) << 14 | Int(b[8] & 0x7F) << 7 | Int(b[9] & 0x7F)
        return 10 + size
    }

    private static func readID3(_ b: [UInt8], _ found: (String, String) -> Void) {
        guard let end = id3Size(b) else { return }
        let major = b[3]
        var p = 10
        if b[5] & 0x40 != 0, p + 4 <= b.count { // extended header
            let n = Int(b[p]) << 24 | Int(b[p + 1]) << 16 | Int(b[p + 2]) << 8 | Int(b[p + 3])
            p += major == 4 ? n : n + 4
        }
        while p + 10 <= min(end, b.count) {
            let id = String(bytes: b[p..<p + 4], encoding: .ascii) ?? ""
            guard id.first?.isLetter == true || id.first?.isNumber == true else { return } // padding
            let size = major == 4
                ? Int(b[p + 4] & 0x7F) << 21 | Int(b[p + 5] & 0x7F) << 14 | Int(b[p + 6] & 0x7F) << 7 | Int(b[p + 7] & 0x7F)
                : Int(b[p + 4]) << 24 | Int(b[p + 5]) << 16 | Int(b[p + 6]) << 8 | Int(b[p + 7])
            let body = p + 10
            guard size > 0, body + size <= b.count else { return }
            if id == "TXXX" {
                let fields = decode(Array(b[body + 1..<body + size]), encoding: b[body])
                if fields.count >= 2 { found(fields[0], fields[1]) }
            }
            p = body + size
        }
    }

    /// TXXX text: description and value, split on the encoding's NUL.
    private static func decode(_ bytes: [UInt8], encoding: UInt8) -> [String] {
        let text: String?
        switch encoding {
        case 1: text = String(bytes: bytes, encoding: .utf16)
        case 2: text = String(bytes: bytes, encoding: .utf16BigEndian)
        case 3: text = String(bytes: bytes, encoding: .utf8)
        default: text = String(bytes: bytes, encoding: .isoLatin1)
        }
        guard let text else { return [] }
        return text.split(separator: "\0", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}").union(.whitespaces)) }
    }
}
