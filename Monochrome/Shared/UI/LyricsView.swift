import MonochromeKit
import SwiftUI

/// The current track's lyrics (LRCLIB). Synced lyrics follow playback: the
/// line being sung is bright and kept centred, a tap on a line seeks there.
struct LyricsPanel: View {
    @Environment(PlayerController.self) private var player
    let track: Track

    private enum State: Equatable {
        case loading, missing, failed, loaded(Lyrics)
    }

    @SwiftUI.State private var state: State = .loading

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .missing:
                message("Pas de paroles", "LRCLIB n'a pas de paroles pour ce titre.", symbol: "text.page.slash")
            case .failed:
                VStack(spacing: 12) {
                    message("Paroles indisponibles", "Vérifie la connexion.", symbol: "wifi.exclamationmark")
                    Button("Réessayer") { Task { await load() } }
                        .monoSecondaryButtonStyle()
                }
            case .loaded(let lyrics):
                if lyrics.isSynced {
                    TimelineView(.periodic(from: .now, by: 0.2)) { context in
                        // Shown a little early: the eye reads ahead of the voice.
                        SyncedLines(lyrics: lyrics, current: lyrics.lineIndex(at: player.position(at: context.date) + 0.3)) { time in
                            if player.canSeek { player.seek(to: time) }
                        }
                    }
                } else if let plain = lyrics.plain {
                    ScrollView {
                        Text(plain)
                            .font(LyricsFont.line)
                            .foregroundStyle(Mono.foreground.opacity(0.85))
                            .lineSpacing(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 24)
                            #if !os(tvOS)
                            .textSelection(.enabled)
                            #endif
                    }
                    .scrollIndicators(.hidden)
                } else {
                    message("Instrumental", nil, symbol: "music.note")
                }
            }
        }
        .task(id: track.id) { await load() }
    }

    private func load() async {
        state = .loading
        do {
            let lyrics = try await LyricsClient.shared.lyrics(for: track)
            guard !Task.isCancelled else { return }
            state = lyrics.map { .loaded($0) } ?? .missing
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed
        }
    }

    private func message(_ title: String, _ text: String?, symbol: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 28 * Metrics.scale)).foregroundStyle(Mono.mutedForeground)
            Text(title).font(MonoFont.body.weight(.semibold)).foregroundStyle(Mono.foreground)
            if let text {
                Text(text).font(MonoFont.secondary).foregroundStyle(Mono.mutedForeground).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private enum LyricsFont {
    #if os(tvOS)
    static let line = Font.system(size: 40, weight: .bold)
    #else
    static let line = Font.system(.title2, design: .default).weight(.bold)
    #endif
}

private struct SyncedLines: View {
    let lyrics: Lyrics
    let current: Int?
    let seek: (TimeInterval) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18 * Metrics.scale) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { i, line in
                        Button { seek(line.time) } label: {
                            Text(line.text.isEmpty ? "♪" : line.text)
                                .font(LyricsFont.line)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .foregroundStyle(color(i))
                                .scaleEffect(i == current ? 1 : 0.96, anchor: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(i)
                        .accessibilityAddTraits(i == current ? .isSelected : [])
                    }
                }
                // Room to centre the first and last lines.
                .padding(.vertical, 120 * Metrics.scale)
                .animation(.easeOut(duration: 0.3), value: current)
            }
            .scrollIndicators(.hidden)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                         .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .onAppear { proxy.scrollTo(current ?? 0, anchor: .center) }
            .onChange(of: current) { _, i in
                withAnimation(.easeInOut(duration: 0.45)) { proxy.scrollTo(i ?? 0, anchor: .center) }
            }
        }
    }

    private func color(_ i: Int) -> Color {
        guard let current else { return Mono.foreground.opacity(0.45) }
        if i == current { return Mono.foreground }
        return Mono.foreground.opacity(i < current ? 0.3 : 0.45)
    }
}
