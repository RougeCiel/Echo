import SwiftUI

/// The web's thin progress bar (.progress-bar / .progress-fill): a 4 pt
/// track, white fill, thicker with a knob while hovered or dragged. Drag or
/// click to seek (not on tvOS, where it is a plain gauge).
struct ScrubBar: View {
    let elapsed: TimeInterval
    let duration: TimeInterval
    var enabled = true
    /// The time under the finger while dragging (for the time labels).
    @Binding var scrubbing: TimeInterval?
    let onSeek: (TimeInterval) -> Void

    @State private var hovering = false

    private var fraction: Double {
        guard duration > 0 else { return 0 }
        return min(max((scrubbing ?? elapsed) / duration, 0), 1)
    }

    var body: some View {
        let active = (hovering || scrubbing != nil) && enabled
        let height: CGFloat = (active ? 7 : 4) * Metrics.scale
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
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
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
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
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(Format.duration(scrubbing ?? elapsed)) sur \(Format.duration(duration))")
        #if !os(tvOS)
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            let step: TimeInterval = direction == .increment ? 10 : -10
            onSeek(min(max(elapsed + step, 0), duration))
        }
        #endif
    }
}
