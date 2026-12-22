import SwiftUI

/// The web's thin progress bar (.progress-bar / .progress-fill): a 4 pt
/// track, white fill, thicker with a knob while hovered or dragged. Drag or
/// click to seek. On tvOS it takes the focus instead: thicker with its knob
/// while focused, left / right move back / forward 10 s.
struct ScrubBar: View {
    let elapsed: TimeInterval
    let duration: TimeInterval
    var enabled = true
    /// How far around the bar a touch still takes it (the full player on iOS,
    /// where nothing else is that close). The layout does not change.
    var touchSlop: CGFloat = 0
    /// The time under the finger while dragging (for the time labels). On
    /// tvOS, where the presses so far lead while their seek lands.
    @Binding var scrubbing: TimeInterval?
    #if os(tvOS)
    /// The bar gained or lost the focus (the player keeps the panel beside
    /// it out of reach meanwhile, so left / right only seek).
    var onFocusChange: (Bool) -> Void = { _ in }
    #endif
    let onSeek: (TimeInterval) -> Void

    @State private var hovering = false
    #if os(tvOS)
    @FocusState private var focused: Bool
    #else
    private let focused = false
    #endif

    private var fraction: Double {
        guard duration > 0 else { return 0 }
        return min(max((scrubbing ?? elapsed) / duration, 0), 1)
    }

    var body: some View {
        // Focused, it shows so even while it cannot seek (a track loading),
        // so the focus never seems lost.
        let active = (hovering || scrubbing != nil) && enabled || focused
        let height: CGFloat = (active ? 7 : 4) * Metrics.scale
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(focused ? 0.3 : 0.18))
                Capsule().fill(Mono.highlight)
                    .frame(width: max(height, geo.size.width * fraction))
                if active {
                    Circle().fill(Mono.highlight)
                        .frame(width: height * 2, height: height * 2)
                        .offset(x: geo.size.width * fraction - height)
                        .shadow(color: .black.opacity(0.3), radius: 3)
                }
            }
            .frame(height: height)
            #if os(tvOS)
            .shadow(color: .white.opacity(focused ? 0.35 : 0), radius: 12)
            #endif
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle().inset(by: -touchSlop))
            #if !os(tvOS)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard enabled, duration > 0 else { return }
                    scrubbing = min(max(value.location.x / geo.size.width, 0), 1) * duration
                }
                .onEnded { _ in
                    if let s = scrubbing { onSeek(s) }
                    scrubbing = nil
                })
            .onHover { hovering = $0 }
            #endif
        }
        .frame(height: 18 * Metrics.scale)
        .animation(.easeOut(duration: 0.15), value: active)
        #if os(tvOS)
        .focusable()
        .focused($focused)
        .onChange(of: focused) { _, focused in onFocusChange(focused) }
        // Removed while focused (nothing plays any more), no change of focus
        // is told: the player would keep its panel out of reach.
        .onDisappear { onFocusChange(false) }
        // The seek has had time to land: the bar follows the player again.
        .task(id: scrubbing) {
            guard scrubbing != nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            scrubbing = nil
        }
        // Another track: a target in the last one means nothing.
        .onChange(of: duration) { scrubbing = nil }
        .onMoveCommand { direction in
            switch direction {
            case .left: step(-10)
            case .right: step(10)
            default: break
            }
        }
        #endif
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(Format.duration(scrubbing ?? elapsed)) sur \(Format.duration(duration))")
        #if !os(tvOS)
        .accessibilityAdjustableAction { direction in
            step(direction == .increment ? 10 : -10)
        }
        #endif
    }

    private func step(_ seconds: TimeInterval) {
        guard enabled else { return }
        #if os(tvOS)
        // From where the last presses lead: `elapsed` lags behind a seek (the
        // player reports the old time until it lands), and quick presses were lost.
        let target = min(max((scrubbing ?? elapsed) + seconds, 0), duration)
        scrubbing = target
        onSeek(target)
        #else
        onSeek(min(max(elapsed + seconds, 0), duration))
        #endif
    }
}
