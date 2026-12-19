import CryptoKit
import Foundation

/// What one device hands the others: its library, its own listening numbers
/// (the others add them to theirs) and its tastes. Written to a shared
/// folder, or sent sealed over the local network.
public struct SyncSnapshot: Codable, Equatable, Sendable {
    /// Raised when a change would mislead an older build: it then ignores the snapshot.
    public static let currentFormat = 1

    public var format: Int
    public var deviceId: String
    public var deviceName: String
    /// "iPhone", "iPad", "Mac", "Apple TV".
    public var platform: String
    public var writtenAt: Date
    public var library: UserLibrary
    /// What this device heard itself, not what others told it.
    public var stats: ListeningStats
    public var taste: TasteSettings?
    public var tasteUpdatedAt: Date?

    public init(deviceId: String, deviceName: String, platform: String, writtenAt: Date = Date(), library: UserLibrary,
                stats: ListeningStats, taste: TasteSettings?, tasteUpdatedAt: Date?) {
        format = Self.currentFormat
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.platform = platform
        self.writtenAt = writtenAt
        self.library = library
        self.stats = stats
        self.taste = taste
        self.tasteUpdatedAt = tasteUpdatedAt
    }

    public func encoded() throws -> Data { try Self.encoder.encode(self) }

    /// nil for something else, or a newer format.
    public static func decode(_ data: Data) -> SyncSnapshot? {
        guard let snapshot = try? decoder.decode(SyncSnapshot.self, from: data),
              snapshot.format <= currentFormat else { return nil }
        return snapshot
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }

    // MARK: Shared folder

    /// "echo-sync-<device id>.json": one file per device, so two devices
    /// never write the same file.
    public static func fileName(deviceId: String) -> String { "echo-sync-\(deviceId).json" }

    /// The device id of a file of the shared folder, nil for any other file.
    public static func deviceId(fromFileName name: String) -> String? {
        let prefix = "echo-sync-", suffix = ".json"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix), name.count > prefix.count + suffix.count else { return nil }
        return String(name.dropFirst(prefix.count).dropLast(suffix.count))
    }
}

/// The code that pairs devices on the local network: 12 characters, shown as
/// "ABCD-EFGH-JKLM". Devices sync only with those holding the same code; what
/// they send is sealed with a key drawn from it.
public enum SyncCode {
    /// No 0/O, 1/I: easy to read out and to type.
    static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    static let length = 12

    public static func generate() -> String {
        var generator = SystemRandomNumberGenerator()
        let raw = String((0..<length).map { _ in alphabet.randomElement(using: &generator)! })
        return formatted(raw)
    }

    /// The code typed in any case, with or without dashes or spaces; nil when it is not one.
    public static func normalized(_ text: String) -> String? {
        let raw = text.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard raw.count == length, raw.allSatisfy(alphabet.contains) else { return nil }
        return formatted(String(raw))
    }

    static func formatted(_ raw: String) -> String {
        stride(from: 0, to: raw.count, by: 4).map { i in
            let start = raw.index(raw.startIndex, offsetBy: i)
            return String(raw[start..<raw.index(start, offsetBy: min(4, raw.count - i))])
        }.joined(separator: "-")
    }

    /// The key that seals what devices of this code send each other.
    public static func key(for code: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(code.utf8)),
                               salt: Data("Echo sync".utf8), info: Data("seal".utf8), outputByteCount: 32)
    }

    /// What a device announces on the network, so devices of the same code
    /// find each other: says nothing of the code itself.
    public static func tag(for code: String) -> String {
        let digest = SHA256.hash(data: Data("Echo sync tag \(code)".utf8))
        return digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// Compressed, then sealed (encrypted and authenticated).
    public static func seal(_ data: Data, with key: SymmetricKey) throws -> Data {
        let packed = try (data as NSData).compressed(using: .lzfse) as Data
        return try ChaChaPoly.seal(packed, using: key).combined
    }

    /// nil for data sealed with another code, or damaged.
    public static func open(_ data: Data, with key: SymmetricKey) -> Data? {
        guard let box = try? ChaChaPoly.SealedBox(combined: data),
              let packed = try? ChaChaPoly.open(box, using: key) else { return nil }
        return try? (packed as NSData).decompressed(using: .lzfse) as Data
    }
}
