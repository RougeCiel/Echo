import MonochromeKit
import SwiftUI

struct RootView: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        TabView {
            NavigationStack { SearchView() }
                .tabItem { Label("Rechercher", systemImage: "magnifyingglass") }
            NowPlayingView()
                .tabItem { Label("À l'écoute", systemImage: "play.circle") }
            SettingsView()
                .tabItem { Label("Réglages", systemImage: "gearshape") }
        }
        #if !os(tvOS)
        .safeAreaInset(edge: .bottom) {
            if player.current != nil { NowPlayingBar() }
        }
        #endif
    }
}

/// A cover with a neutral placeholder.
struct ArtworkView: View {
    let url: URL?
    var cornerRadius: CGFloat = 6

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
                    .overlay(Image(systemName: "music.note").foregroundStyle(.secondary))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
    }
}

enum Format {
    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "–:––" }
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func speed(_ bytesPerSecond: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
    }
}
