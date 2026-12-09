#if os(iOS) || os(macOS)
import AppIntents

// Compiled into the app and the widget extension: a widget's buttons run
// these in the app's process (they are audio playback intents).

struct TogglePlaybackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Lecture / Pause"
    static let description = IntentDescription("Met en pause ou reprend la lecture.")

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        PlayerController.shared.togglePlayPause()
        #endif
        return .result()
    }
}

struct NextTrackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Titre suivant"

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        PlayerController.shared.next()
        #endif
        return .result()
    }
}

struct PreviousTrackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Titre précédent"

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        PlayerController.shared.previous()
        #endif
        return .result()
    }
}
#endif
