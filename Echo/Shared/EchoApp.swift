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
        #if os(macOS)
        // Cmd-Q does not reliably go through an inactive phase first. Here and
        // not on the window's views: music plays on once the window is closed.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                Self.flushStores(synchronously: true)
                SyncCenter.shared.wentInactive()
            }
        }
        #endif
        _player = State(initialValue: PlayerController.shared)
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView()
                .environment(player)
                #if os(macOS)
                // Room for an album's header beside a widened sidebar.
                .frame(minWidth: 860, minHeight: 560)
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
        }
        #if os(macOS)
        // The first launch's; the window then keeps the size it is given.
        .defaultSize(width: 1180, height: 760)
        .handlesExternalEvents(matching: ["*"])
        .commands { MacCommands(player: player) }
        #endif
    }

    /// Writes what is still waiting to be saved; `synchronously` at quit.
    private static func flushStores(synchronously: Bool = false) {
        LibraryStore.shared.flush()
        TasteStore.shared.flush()
        StatsStore.shared.flush(synchronously: synchronously)
        MixStore.shared.flush()
        TempoStore.shared.flush()
        PlayerController.shared.persistNow(synchronously: synchronously)
    }
}

#if os(macOS)
/// One window, as Music: no New Window (its sheets, bound to shared state,
/// would show in every window). Réglages… and Rechercher go to the sidebar's
/// sections, not while a sheet is up over the window. Space and the Cmd-arrows (volume included) are handled outside text fields by
/// `MacNavigation.installKeyMonitor`, so the menu shows no shortcut for them.
private struct MacCommands: Commands {
    let player: PlayerController
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}
        // In Édition, as Music, in place of the Find items (only search fields
        // use them here), so Cmd-F is not shown twice.
        CommandGroup(replacing: .textEditing) {
            Button("Rechercher") {
                guard showWindow() else { return }
                MacNavigation.shared.focusSearch()
            }
            .keyboardShortcut("f")
        }
        CommandGroup(replacing: .appSettings) {
            Button("Réglages…") {
                guard showWindow() else { return }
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
            Divider()
            Button("Augmenter le volume") { player.stepVolume(by: 0.1) }
                .disabled(player.outputGain >= 1)
            Button("Diminuer le volume") { player.stepVolume(by: -0.1) }
                .disabled(player.outputGain <= 0)
        }
    }

    /// The main window brought forward, or opened again once closed. False
    /// with a sheet up over it: the section behind the sheet stays as it is.
    private func showWindow() -> Bool {
        if let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.sheetParent == nil && ($0.isVisible || $0.isMiniaturized) }) {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
            return window.attachedSheet == nil
        } else {
            openWindow(id: "main")
            return true
        }
    }
}
#endif
