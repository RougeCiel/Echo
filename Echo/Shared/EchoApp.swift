import EchoKit
import SwiftUI
#if os(macOS)
import AppKit
#endif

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
        WindowGroup(id: "main") {
            RootView()
                .environment(player)
                #if os(macOS)
                .frame(minWidth: 820, minHeight: 560)
                // Links open in the window already there, not in a new one.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                #endif
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active {
                        Self.flushStores()
                        SyncCenter.shared.wentInactive()
                    } else {
                        SyncCenter.shared.becameActive()
                    }
                }
                #if os(macOS)
                // Cmd-Q does not reliably go through an inactive phase first.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    Self.flushStores()
                    SyncCenter.shared.wentInactive()
                }
                #endif
        }
        #if os(macOS)
        .handlesExternalEvents(matching: ["*"])
        .commands { MacCommands(player: player) }
        #endif
    }

    /// Writes what is still waiting to be saved.
    private static func flushStores() {
        LibraryStore.shared.flush()
        TasteStore.shared.flush()
        StatsStore.shared.flush()
        MixStore.shared.flush()
    }
}

#if os(macOS)
/// One window, as Music: no New Window (its sheets, bound to shared state,
/// would show in every window). Réglages… and Rechercher go to the sidebar's
/// sections. Space and Cmd-arrows are handled outside text fields by
/// `MacNavigation.installKeyMonitor`, so the menu shows no shortcut for them.
private struct MacCommands: Commands {
    let player: PlayerController
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            // In Fichier, before Édition's own Find items take Cmd-F.
            Button("Rechercher") {
                showWindow()
                MacNavigation.shared.focusSearch()
            }
            .keyboardShortcut("f")
        }
        CommandGroup(replacing: .appSettings) {
            Button("Réglages…") {
                showWindow()
                MacNavigation.shared.section = .settings
            }
            .keyboardShortcut(",")
        }
        CommandMenu("Lecture") { PlaybackItems(player: player) }
    }

    /// A view, so the items follow the player (disabled with nothing to play).
    private struct PlaybackItems: View {
        let player: PlayerController

        var body: some View {
            Button(player.isPlaying ? "Pause" : "Lecture") { player.togglePlayPause() }
                .disabled(player.current == nil)
            Button("Titre suivant") { player.next() }
                .disabled(!player.hasNext)
            Button("Titre précédent") { player.previous() }
                .disabled(player.current == nil)
        }
    }

    /// The main window brought forward, or opened again once closed.
    private func showWindow() {
        if let window = NSApp.windows.first(where: { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }) {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
    }
}
#endif
