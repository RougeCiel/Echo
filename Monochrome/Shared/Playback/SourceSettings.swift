import Foundation
import MonochromeKit
import Observation

/// The user's own torrent source: a Torznab endpoint (Jackett, Prowlarr).
/// The address is a setting, the API key lives in the Keychain.
@MainActor @Observable
final class SourceSettings {
    static let shared = SourceSettings()

    enum TestResult: Equatable {
        case running
        case ok(Int)
        case failed(String)
    }

    var torznabURL: String = UserDefaults.standard.string(forKey: "sources.torznabURL") ?? ""
    var torznabKey: String = SecretStore.get("sources.torznabKey") ?? ""
    var torznabEnabled: Bool = UserDefaults.standard.bool(forKey: "sources.torznabEnabled")
    private(set) var test: TestResult?
    /// The user's SoundCloud app (soundcloud.com/you/apps), both in the Keychain.
    var soundCloudClientId: String = SecretStore.get("sources.soundCloudClientId") ?? ""
    var soundCloudSecret: String = SecretStore.get("sources.soundCloudSecret") ?? ""
    private(set) var soundCloudTest: TestResult?
    /// The user's Audiomack API key (requested from Audiomack), both in the Keychain.
    var audiomackKey: String = SecretStore.get("sources.audiomackKey") ?? ""
    var audiomackSecret: String = SecretStore.get("sources.audiomackSecret") ?? ""
    private(set) var audiomackTest: TestResult?

    /// The provider as configured; nil when off or incomplete.
    var provider: TorznabProvider? {
        let raw = torznabURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard torznabEnabled, !raw.isEmpty, let url = URL(string: raw.contains("://") ? raw : "http://" + raw),
              url.host != nil else { return nil }
        return TorznabProvider(endpoint: url, apiKey: torznabKey.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Saves the settings and hands the provider to the resolver.
    func apply() {
        UserDefaults.standard.set(torznabURL, forKey: "sources.torznabURL")
        UserDefaults.standard.set(torznabEnabled, forKey: "sources.torznabEnabled")
        SecretStore.set(torznabKey, for: "sources.torznabKey")
        SecretStore.set(soundCloudClientId, for: "sources.soundCloudClientId")
        SecretStore.set(soundCloudSecret, for: "sources.soundCloudSecret")
        let credentials = SoundCloudSource.Credentials(clientId: soundCloudClientId, clientSecret: soundCloudSecret)
        Task { await SoundCloudSource.shared.configure(credentials) }
        SecretStore.set(audiomackKey, for: "sources.audiomackKey")
        SecretStore.set(audiomackSecret, for: "sources.audiomackSecret")
        let consumer = OAuth1.Consumer(key: audiomackKey, secret: audiomackSecret)
        Task { await AudiomackSource.shared.configure(consumer) }
        let list: [MusicTorrentProvider] = provider.map { [$0] } ?? []
        Task { await SourceResolver.shared.setExtraProviders(list) }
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

    /// One search through the endpoint, to check the address and the key.
    func runTest() {
        guard let provider else { test = .failed("Adresse invalide."); return }
        test = .running
        Task {
            do {
                let found = try await provider.search("daft punk")
                test = .ok(found.count)
            } catch let error as CatalogError {
                if case .http(let code) = error { test = .failed(code == 401 || code == 403 ? "Clé d'API refusée (\(code))." : "Erreur HTTP \(code).") }
                else { test = .failed(error.localizedDescription) }
            } catch {
                test = .failed(error.localizedDescription)
            }
        }
    }
}
