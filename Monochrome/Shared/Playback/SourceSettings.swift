import Foundation
import MonochromeKit
import Observation

/// The user's keys for the direct sources (SoundCloud, Audiomack), in the Keychain.
@MainActor @Observable
final class SourceSettings {
    static let shared = SourceSettings()

    enum TestResult: Equatable {
        case running
        case ok(Int)
        case failed(String)
    }

    /// The user's SoundCloud app (soundcloud.com/you/apps), both in the Keychain.
    var soundCloudClientId: String = SecretStore.get("sources.soundCloudClientId") ?? ""
    var soundCloudSecret: String = SecretStore.get("sources.soundCloudSecret") ?? ""
    private(set) var soundCloudTest: TestResult?
    /// The user's Audiomack API key (requested from Audiomack), both in the Keychain.
    var audiomackKey: String = SecretStore.get("sources.audiomackKey") ?? ""
    var audiomackSecret: String = SecretStore.get("sources.audiomackSecret") ?? ""
    private(set) var audiomackTest: TestResult?

    /// Saves the keys and hands them to the sources.
    func apply() {
        // What the removed Torznab source left behind.
        SecretStore.set(nil, for: "sources.torznabKey")
        for key in ["sources.torznabURL", "sources.torznabEnabled"] { UserDefaults.standard.removeObject(forKey: key) }
        SecretStore.set(soundCloudClientId, for: "sources.soundCloudClientId")
        SecretStore.set(soundCloudSecret, for: "sources.soundCloudSecret")
        let credentials = SoundCloudSource.Credentials(clientId: soundCloudClientId, clientSecret: soundCloudSecret)
        Task { await SoundCloudSource.shared.configure(credentials) }
        SecretStore.set(audiomackKey, for: "sources.audiomackKey")
        SecretStore.set(audiomackSecret, for: "sources.audiomackSecret")
        let consumer = OAuth1.Consumer(key: audiomackKey, secret: audiomackSecret)
        Task { await AudiomackSource.shared.configure(consumer) }
    }

    /// A token and one search, to check the SoundCloud credentials.
    func runSoundCloudTest() {
        apply()
        soundCloudTest = .running
        Task {
            switch await SoundCloudSource.shared.test() {
            case .success(let n): soundCloudTest = .ok(n)
            case .failure(let error): soundCloudTest = .failed(error.localizedDescription)
            }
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
