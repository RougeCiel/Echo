import EchoKit
import SwiftUI

@main
struct EchoApp: App {
    @State private var player: PlayerController
    @Environment(\.scenePhase) private var scenePhase

    init() {
        StreamCache.shared.launchCleanup()
        UploadControl.shared.start()
        SourceSettings.shared.apply()
        #if os(iOS)
        BackgroundDownloads.register()
        #endif
        DownloadManager.shared.resume()
        ScrobbleCenter.shared.flush()
        StatsStore.shared.seedIfNeeded()
        SyncCenter.shared.start()
        #if os(iOS)
        WidgetBridge.refreshControls()
        #endif
        _player = State(initialValue: PlayerController.shared)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(player)
                #if os(macOS)
                .frame(minWidth: 820, minHeight: 560)
                #endif
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active {
                        LibraryStore.shared.flush()
                        TasteStore.shared.flush()
                        StatsStore.shared.flush()
                        MixStore.shared.flush()
                        SyncCenter.shared.wentInactive()
                    } else {
                        SyncCenter.shared.becameActive()
                    }
                }
        }
        #if os(macOS)
        .commands {
            CommandMenu("Lecture") {
                Button("Lecture / Pause") { player.togglePlayPause() }
                    .keyboardShortcut(.space, modifiers: [])
                Button("Titre suivant") { player.next() }
                    .keyboardShortcut(.rightArrow, modifiers: .command)
                Button("Titre précédent") { player.previous() }
                    .keyboardShortcut(.leftArrow, modifiers: .command)
            }
        }
        #endif
    }
}
