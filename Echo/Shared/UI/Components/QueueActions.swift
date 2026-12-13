import EchoKit
import Observation
import SwiftUI

// MARK: - Toast

/// A short confirmation at the top of the screen ("Lu ensuite"), as Music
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

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let toast = center.toast {
                Label(toast.text, systemImage: toast.symbol)
                    .font(MonoFont.secondary.weight(.semibold))
                    .foregroundStyle(Mono.foreground)
                    .padding(.horizontal, 16 * Metrics.scale)
                    .padding(.vertical, 10 * Metrics.scale)
                    .glassSurface(Capsule())
                    .padding(.top, 6)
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
            if playing { ToastCenter.shared.show("Lu ensuite", symbol: "text.line.first.and.arrowtriangle.forward") }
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
            ShareLink(item: url, subject: Text(track.title), message: Text("\(track.title) — \(track.artistLine)")) {
                Label("Partager", systemImage: "square.and.arrow.up")
            }
        }
        #endif
    }
}

enum ShareText {
    /// A playlist as text: its name, then its tracks, numbered.
    static func playlist(named name: String, tracks: [Track]) -> String {
        let lines = tracks.prefix(200).enumerated().map { "\($0.offset + 1). \($0.element.title) — \($0.element.artistLine)" }
        let more = tracks.count > 200 ? ["… et \(tracks.count - 200) autres"] : []
        return (["\(name) (\(Format.titles(tracks.count)))", ""] + lines + more).joined(separator: "\n")
    }
}
