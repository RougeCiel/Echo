import CoreTransferable
import EchoKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Toast

/// A short confirmation at the top of the screen ("Sera lu ensuite"), as Music
/// shows after Play Next: the action happened, nothing to tap.
@MainActor
@Observable
final class ToastCenter {
    static let shared = ToastCenter()

    struct Toast: Equatable {
        let id = UUID()
        let text: String
        let symbol: String
    }

    private(set) var toast: Toast?
    @ObservationIgnored private var hide: Task<Void, Never>?

    func show(_ text: String, symbol: String) {
        let toast = Toast(text: text, symbol: symbol)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { self.toast = toast }
        hide?.cancel()
        hide = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled, self?.toast?.id == toast.id else { return }
            withAnimation(.easeOut(duration: 0.25)) { self?.toast = nil }
        }
    }
}

private struct ToastOverlay: ViewModifier {
    @State private var center = ToastCenter.shared
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    /// Just under the navigation bar on iOS, whose buttons it covered; on an
    /// iPad with its tabs at the top (iPadOS 18), under their capsule.
    private var topInset: CGFloat {
        #if os(iOS)
        tabsAtTop(sizeClass) ? 62 : 58
        #else
        return 6
        #endif
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let toast = center.toast {
                Label(toast.text, systemImage: toast.symbol)
                    .font(MonoFont.secondary.weight(.semibold))
                    .foregroundStyle(Mono.foreground)
                    .padding(.horizontal, 16 * Metrics.scale)
                    .padding(.vertical, 10 * Metrics.scale)
                    // Opaque: it may cover the page's title, whose letters
                    // showed around its own.
                    .background(Mono.card, in: Capsule())
                    .glassSurface(Capsule())
                    .padding(.top, topInset)
                    // Nothing to tap, and what it covers stays in reach.
                    .allowsHitTesting(false)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .id(toast.id)
                    .accessibilityAddTraits(.isStaticText)
                    .onAppear {
                        #if os(iOS)
                        UIAccessibility.post(notification: .announcement, argument: toast.text)
                        #endif
                    }
            }
        }
        #if os(iOS)
        .sensoryFeedback(.success, trigger: center.toast?.id) { _, new in new != nil }
        #endif
    }
}

extension View {
    /// Shows `ToastCenter`'s confirmations over this view.
    func toastOverlay() -> some View { modifier(ToastOverlay()) }
}

// MARK: - Queue actions

/// "Lire ensuite" and "Ajouter à la file" for a menu, with their confirmation.
struct QueueMenuItems: View {
    @Environment(PlayerController.self) private var player
    let tracks: [Track]

    var body: some View {
        Button {
            let playing = player.current != nil
            player.playNext(tracks)
            #if os(tvOS)
            let text = "Lu ensuite"
            #else
            let text = tracks.count == 1 ? "Sera lu ensuite" : "Seront lus ensuite"
            #endif
            if playing { ToastCenter.shared.show(text, symbol: "text.line.first.and.arrowtriangle.forward") }
        } label: {
            Label("Lire ensuite", systemImage: "text.line.first.and.arrowtriangle.forward")
        }
        .disabled(tracks.isEmpty)
        Button {
            let playing = player.current != nil
            player.addToQueue(tracks)
            if playing { ToastCenter.shared.show("Ajouté à la file", symbol: "text.line.last.and.arrowtriangle.forward") }
        } label: {
            Label("Ajouter à la file", systemImage: "text.line.last.and.arrowtriangle.forward")
        }
        .disabled(tracks.isEmpty)
    }
}

// MARK: - Sharing

/// Shares a catalog track (its Deezer page); nothing for a set or a direct
/// source, which have no page anyone can open.
struct ShareTrackItem: View {
    let track: Track

    var body: some View {
        #if !os(tvOS)
        if !track.id.contains(":"), let url = DeepLink.track(track.id).webURL {
            ShareLink(item: url, subject: Text(track.title), message: Text("\(track.title) — \(track.artistLine)"),
                      preview: .titled("\(track.title) — \(track.artistLine)", artwork: track.artworkURL)) {
                Label("Partager", systemImage: "square.and.arrow.up")
            }
        }
        #endif
    }
}

#if !os(tvOS)
/// The cover in the share sheet's header, fetched only when the sheet asks
/// for it: a share button in a menu is never drawn, so it cannot load it
/// beforehand.
struct ShareArtwork: Transferable {
    let url: URL?

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .jpeg) { artwork in
            guard let url = artwork.url else { throw URLError(.fileDoesNotExist) }
            return try await URLSession.shared.data(from: ArtworkSizing.url(url, size: 250)).0
        }
    }
}

extension SharePreview where Image == ShareArtwork, Icon == Never {
    /// A title and its cover, as Music's share sheet shows them.
    static func titled(_ title: String, artwork: URL?) -> Self {
        SharePreview(title, image: ShareArtwork(url: artwork))
    }
}
#endif

enum ShareText {
    /// A playlist as text: its name, then its tracks, numbered.
    static func playlist(named name: String, tracks: [Track]) -> String {
        let lines = tracks.prefix(200).enumerated().map { "\($0.offset + 1). \($0.element.title) — \($0.element.artistLine)" }
        let more = tracks.count > 200 ? ["… et \(tracks.count - 200) autres"] : []
        return (["\(name) (\(Format.titles(tracks.count)))", ""] + lines + more).joined(separator: "\n")
    }
}
