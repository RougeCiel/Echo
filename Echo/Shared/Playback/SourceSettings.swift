import Foundation
import EchoKit
import Observation

/// SoundCloud on or off, and YouTube: on or off, and how it races the torrents.
@MainActor @Observable
final class SourceSettings {
    static let shared = SourceSettings()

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

    /// Hands the settings to the sources, at launch.
    func apply() {
        // What the removed Torznab, SoundCloud (with a key) and Audiomack sources left behind.
        for key in ["sources.torznabKey", "sources.soundCloudClientId", "sources.soundCloudSecret",
                    "sources.audiomackKey", "sources.audiomackSecret"] { SecretStore.set(nil, for: key) }
        for key in ["sources.torznabURL", "sources.torznabEnabled", "audiomack.session"] { UserDefaults.standard.removeObject(forKey: key) }
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: caches.appendingPathComponent("Monochrome/Audiomack", isDirectory: true))
        }
        let soundCloud = soundCloud
        Task {
            await SoundCloudSource.shared.setEnabled(soundCloud)
        }
    }
}
