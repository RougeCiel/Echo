import AppIntents
import EchoKit
import SwiftUI
import WidgetKit

/// Control Center: starts a mix chosen when the control is added.
@available(iOS 18.0, *)
struct PlayMixControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: ControlKinds.mix, provider: MixControlProvider()) { mix in
            ControlWidgetButton(action: PlayMixIntent(mix: mix)) {
                Label(mix.title, systemImage: mix.symbol)
            }
        }
        .displayName("Lancer un mix")
        .description("Lance un mix Echo d'après vos goûts : en boucle, favoris, énergie, détente, nouveautés, découvertes ou genre favori.")
        .promptsForUserConfiguration()
    }
}

@available(iOS 18.0, *)
struct MixControlProvider: AppIntentControlValueProvider {
    func previewValue(configuration: MixControlConfiguration) -> MixKind { configuration.mix }
    func currentValue(configuration: MixControlConfiguration) async throws -> MixKind { configuration.mix }
}

/// Control Center: play / pause, showing whether Echo plays.
@available(iOS 18.0, *)
struct PlayPauseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: ControlKinds.playPause, provider: PlaybackStateProvider()) { playing in
            ControlWidgetToggle("Echo", isOn: playing, action: SetPlaybackIntent()) { on in
                Label(on ? "En lecture" : "En pause", systemImage: on ? "pause.fill" : "play.fill")
            }
        }
        .displayName("Lecture / Pause")
        .description("Met Echo en pause ou reprend la lecture.")
    }
}

@available(iOS 18.0, *)
struct PlaybackStateProvider: ControlValueProvider {
    var previewValue: Bool { false }
    func currentValue() async throws -> Bool { NowPlayingSnapshot.load()?.isPlaying ?? false }
}
