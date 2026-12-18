import Foundation
import EchoKit
import Observation

/// The user's Audiomack key, in the Keychain, SoundCloud on or off, and YouTube: on or off, and how it races the torrents.
@MainActor @Observable
final class SourceSettings {
    static let shared = SourceSettings()

    enum TestResult: Equatable {
        case running
        case ok(Int)
        case failed(String)
    }

    /// YouTube races a track's torrents (the first ready plays) and plays the
    /// tracks no torrent nor direct source has. On by default.
    var youtubeFallback: Bool = UserDefaults.standard.object(forKey: "sources.youtubeFallback") as? Bool ?? true {
        didSet { UserDefaults.standard.set(youtubeFallback, forKey: "sources.youtubeFallback") }
    }

    /// How a track starts with YouTube on (`SourceStartMode`): the first source
    /// ready plays, and a torrent ready behind YouTube is kept, switched to or dropped.
    var startMode: SourceStartMode = SourceStartMode(stored: UserDefaults.standard.string(forKey: "sources.startMode")) {
        didSet { UserDefaults.standard.set(startMode.rawValue, forKey: "sources.startMode") }
    }

    /// SoundCloud in the search and as a direct source (no account). On by default.
    var soundCloud: Bool = UserDefaults.standard.object(forKey: "sources.soundCloud") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(soundCloud, forKey: "sources.soundCloud")
            let on = soundCloud
            Task { await SoundCloudSource.shared.setEnabled(on) }
        }
    }

    /// The user's Audiomack API key (requested from Audiomack), both in the Keychain.
    var audiomackKey: String = SecretStore.get("sources.audiomackKey") ?? ""
    var audiomackSecret: String = SecretStore.get("sources.audiomackSecret") ?? ""
    private(set) var audiomackTest: TestResult?

    /// Saves the keys and hands them to the sources.
    func apply() {
        // What the removed Torznab and SoundCloud sources left behind.
        for key in ["sources.torznabKey", "sources.soundCloudClientId", "sources.soundCloudSecret"] { SecretStore.set(nil, for: key) }
        for key in ["sources.torznabURL", "sources.torznabEnabled"] { UserDefaults.standard.removeObject(forKey: key) }
        SecretStore.set(audiomackKey, for: "sources.audiomackKey")
        SecretStore.set(audiomackSecret, for: "sources.audiomackSecret")
        let consumer = OAuth1.Consumer(key: audiomackKey, secret: audiomackSecret)
        let soundCloud = soundCloud
        Task {
            await AudiomackSource.shared.configure(consumer)
            await SoundCloudSource.shared.setEnabled(soundCloud)
        }
    }

    /// One signed search, to check the Audiomack key.
    func runAudiomackTest() {
        apply()
        audiomackTest = .running
        Task {
            switch await AudiomackSource.shared.test() {
            case .success(let n): audiomackTest = .ok(n)
            case .failure(let error):
                if case CatalogError.http(let code) = error, code == 401 || code == 403 {
                    audiomackTest = .failed("Clé refusée par Audiomack (\(code)).")
                } else {
                    audiomackTest = .failed(error.localizedDescription)
                }
            }
        }
    }
}
