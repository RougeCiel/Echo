import EchoKit
import SwiftUI

/// The scroll bars of the player's panels (lyrics, queue): `.hidden` still shows them on a Mac whose bars are always shown.
#if os(macOS)
let panelIndicators = ScrollIndicatorVisibility.never
#else
let panelIndicators = ScrollIndicatorVisibility.hidden
#endif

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
                message("Pas de paroles", "Les paroles de ce titre ne sont pas disponibles.", symbol: "text.page.slash")
            case .failed:
                VStack(spacing: 12) {
                    message("Paroles indisponibles", "Vérifiez la connexion.", symbol: "wifi.exclamationmark")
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
                    #if os(tvOS)
                    PlainLines(text: plain)
                    #else
                    ScrollView {
                        Text(plain)
                            .font(LyricsFont.line)
                            .foregroundStyle(Mono.foreground.opacity(0.85))
                            .lineSpacing(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 24)
                            .textSelection(.enabled)
                    }
                    .scrollIndicators(panelIndicators)
                    #endif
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
    #if os(tvOS)
    /// The line the remote is on: the scroll follows it, not the song, until
    /// the focus leaves the lyrics.
    @FocusState private var focusedLine: Int?
    #endif

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18 * Metrics.scale) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { i, line in
                        Button { seek(line.time) } label: {
                            LineText(text: line.text.isEmpty ? "♪" : line.text, color: color(i))
                                .scaleEffect(i == current ? 1 : 0.96, anchor: .leading)
                                .contentShape(Rectangle())
                        }
                        #if os(tvOS)
                        .buttonStyle(LyricLineButtonStyle())
                        .focused($focusedLine, equals: i)
                        #else
                        .buttonStyle(.plain)
                        #endif
                        .id(i)
                        .accessibilityAddTraits(i == current ? .isSelected : [])
                    }
                }
                // Room to centre the first and last lines.
                .padding(.vertical, 120 * Metrics.scale)
                .animation(.easeOut(duration: 0.3), value: current)
                #if os(tvOS)
                .lyricPlateRoom()
                #endif
            }
            .scrollIndicators(panelIndicators)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                         .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            #if os(tvOS)
            // After the mask, which would cut the plate's ends.
            .lyricPlateRoom(outside: true)
            #endif
            .onAppear { proxy.scrollTo(current ?? 0, anchor: .center) }
            .onChange(of: current) { _, i in
                #if os(tvOS)
                // The focus engine keeps the focused line in view: scrolling
                // to the song's line too would pull it away from the focus.
                guard focusedLine == nil else { return }
                #endif
                withAnimation(.easeInOut(duration: 0.45)) { proxy.scrollTo(i ?? 0, anchor: .center) }
            }
            #if os(tvOS)
            .onChange(of: focusedLine) { _, line in
                guard line == nil else { return }
                withAnimation(.easeInOut(duration: 0.45)) { proxy.scrollTo(current ?? 0, anchor: .center) }
            }
            #endif
        }
    }

    private func color(_ i: Int) -> Color {
        guard let current else { return Mono.foreground.opacity(0.45) }
        if i == current { return Mono.foreground }
        return Mono.foreground.opacity(i < current ? 0.3 : 0.45)
    }
}

/// A lyric line: its colour at rest, dark on the white focus plate (tvOS).
private struct LineText: View {
    let text: String
    let color: Color
    @Environment(\.monoFocused) private var focused

    var body: some View {
        Text(text)
            .font(LyricsFont.line)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(focused ? Mono.primaryForeground : color)
    }
}

#if os(tvOS)
/// Lyric lines on a TV: a white plate under the focused line (`.plain`
/// only lifts it, too faintly to follow).
private struct LyricLineButtonStyle: ButtonStyle {
    /// How far the plate reaches past the text on each side; the text stays
    /// where the lines at rest are.
    static let inset: CGFloat = 20 * Metrics.scale

    func makeBody(configuration: Configuration) -> some View {
        FocusBody(configuration: configuration)
    }

    private struct FocusBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Mono.radius, style: .continuous)
            configuration.label
                .environment(\.monoFocused, isFocused)
                .padding(.horizontal, LyricLineButtonStyle.inset)
                .padding(.vertical, 6)
                .background { shape.fill(isFocused ? Mono.foreground : .clear) }
                .padding(.horizontal, -LyricLineButtonStyle.inset)
                // Not scaled: the plate fills the panel's width, and its end
                // was cut by the scroll view.
                .shadow(color: .black.opacity(isFocused ? 0.4 : 0), radius: 16, y: 8)
                .animation(.easeOut(duration: 0.15), value: isFocused)
        }
    }
}

private extension View {
    /// The scroll view clips its content at its edges, the focus plate's
    /// overhang too (the plate began right at the first letter): the lines
    /// are inset by it inside, and the scroll view reaches as far past its
    /// place outside (`outside`), so the text does not move.
    func lyricPlateRoom(outside: Bool = false) -> some View {
        padding(.horizontal, outside ? -LyricLineButtonStyle.inset : LyricLineButtonStyle.inset)
    }
}

/// Plain (unsynced) lyrics on a TV, one focusable line each: a scroll view
/// only scrolls by moving the focus, so one block of text would stay cut
/// off. Blank lines (between verses) stay gaps.
private struct PlainLines: View {
    let text: String

    var body: some View {
        let lines = text.components(separatedBy: .newlines)
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    let line = line.trimmingCharacters(in: .whitespaces)
                    if line.isEmpty {
                        Color.clear.frame(height: 24)
                    } else {
                        Button {} label: { LineText(text: line, color: Mono.foreground.opacity(0.85)) }
                            .buttonStyle(LyricLineButtonStyle())
                            .accessibilityRemoveTraits(.isButton)
                    }
                }
            }
            .padding(.vertical, 24)
            .lyricPlateRoom()
        }
        .lyricPlateRoom(outside: true)
        .scrollIndicators(panelIndicators)
    }
}
#endif
