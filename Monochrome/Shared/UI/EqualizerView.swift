import MonochromeKit
import SwiftUI

/// The equalizer (#equalizer-panel): on/off, presets, preamp, number of bands
/// and one vertical slider per band. On Apple TV, without sliders, the bands
/// are shown and changed with the remote's up and down buttons.
struct EqualizerView: View {
    @State private var store = EqualizerStore.shared

    var body: some View {
        Form {
            Section {
                Toggle("Activé", isOn: $store.settings.enabled)
                    .monoRow()
                Picker("Préréglage", selection: presetBinding) {
                    if store.settings.preset == nil { Text("Personnalisé").tag("custom") }
                    ForEach(EqualizerPreset.all) { Text($0.name).tag($0.id) }
                }
                .monoRow()
                #if os(tvOS)
                Picker("Préampli", selection: $store.settings.preamp) {
                    ForEach(Array(stride(from: -12.0, through: 12.0, by: 1)), id: \.self) { Text(Self.db($0)).tag($0) }
                }
                .monoRow()
                #else
                LabeledContent("Préampli") {
                    HStack {
                        Slider(value: $store.settings.preamp, in: EqualizerSettings.preampRange, step: 0.5)
                            .frame(maxWidth: 260)
                        Text(Self.db(store.settings.preamp))
                            .monospacedDigit()
                            .foregroundStyle(Mono.mutedForeground)
                            .frame(width: 64, alignment: .trailing)
                    }
                }
                .monoRow()
                Stepper(value: bandCountBinding, in: EqualizerSettings.bandRange) {
                    LabeledContent("Bandes", value: "\(store.settings.bandCount)")
                }
                .monoRow()
                #endif
            } header: {
                Text("Égaliseur")
                    .font(MonoFont.eyebrow)
                    .textCase(.uppercase)
                    .foregroundStyle(Mono.mutedForeground)
            } footer: {
                Text("Baissez le préampli si vous montez beaucoup les bandes, pour éviter la saturation.")
                    .foregroundStyle(Mono.mutedForeground)
            }

            Section {
                bands
                    .opacity(store.settings.enabled ? 1 : 0.4)
                    .monoRow()
                Button("Remettre à zéro") { store.settings.apply(EqualizerPreset.all[0]); store.settings.preamp = 0 }
                    .monoRow()
            }
        }
        .formStyle(.grouped)
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
        .background(Mono.background.ignoresSafeArea())
        .navigationTitle("Égaliseur")
    }

    private var presetBinding: Binding<String> {
        Binding(get: { store.settings.preset ?? "custom" },
                set: { id in if let p = EqualizerPreset.named(id) { store.settings.apply(p) } })
    }

    private var bandCountBinding: Binding<Int> {
        Binding(get: { store.settings.bandCount }, set: { store.settings.setBandCount($0) })
    }

    private func gainBinding(_ band: Int) -> Binding<Double> {
        Binding(get: { store.settings.gains.indices.contains(band) ? store.settings.gains[band] : 0 },
                set: { store.settings.setGain(($0 * 2).rounded() / 2, band: band) })
    }

    private var bands: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .bottom, spacing: store.settings.bandCount > 16 ? 6 : 12) {
                ForEach(Array(store.settings.frequencies.enumerated()), id: \.offset) { i, frequency in
                    BandSlider(gain: gainBinding(i), label: Self.hz(frequency))
                }
            }
            .padding(.vertical, 8)
        }
    }

    static func db(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return (rounded > 0 ? "+" : "") + String(format: rounded == rounded.rounded() ? "%.0f dB" : "%.1f dB", rounded)
            .replacingOccurrences(of: ".", with: ",")
    }

    static func hz(_ f: Double) -> String {
        f >= 1000 ? String(format: f >= 10_000 || f.truncatingRemainder(dividingBy: 1000) == 0 ? "%.0fk" : "%.1fk", f / 1000)
            .replacingOccurrences(of: ".", with: ",") : String(Int(f))
    }
}

/// A vertical gain slider: the value on top, the frequency below.
private struct BandSlider: View {
    @Binding var gain: Double
    let label: String
    private let height: CGFloat = 180

    var body: some View {
        VStack(spacing: 6) {
            Text(EqualizerView.db(gain).replacingOccurrences(of: " dB", with: ""))
                .font(MonoFont.caption)
                .monospacedDigit()
                .foregroundStyle(gain == 0 ? Mono.mutedForeground : Mono.foreground)
            #if os(tvOS)
            TVBand(gain: $gain, height: height)
            #else
            Slider(value: $gain, in: EqualizerSettings.gainRange)
                .frame(width: height)
                .rotationEffect(.degrees(-90))
                .frame(width: 28, height: height)
            #endif
            Text(label)
                .font(MonoFont.caption)
                .foregroundStyle(Mono.mutedForeground)
                .lineLimit(1)
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) Hz")
        .accessibilityValue(EqualizerView.db(gain))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: gain = min(gain + 1, EqualizerSettings.gainRange.upperBound)
            case .decrement: gain = max(gain - 1, EqualizerSettings.gainRange.lowerBound)
            @unknown default: break
            }
        }
    }
}

#if os(tvOS)
/// A focusable bar changed with up and down on the remote.
private struct TVBand: View {
    @Binding var gain: Double
    let height: CGFloat
    @FocusState private var focused: Bool

    var body: some View {
        let range = EqualizerSettings.gainRange
        let fraction = (gain - range.lowerBound) / (range.upperBound - range.lowerBound)
        ZStack(alignment: .bottom) {
            Capsule().fill(Mono.foreground.opacity(0.15))
            Capsule().fill(focused ? Mono.foreground : Mono.foreground.opacity(0.6))
                .frame(height: max(8, height * fraction))
        }
        .frame(width: 24, height: height)
        .focusable()
        .focused($focused)
        .scaleEffect(focused ? 1.15 : 1)
        .animation(.easeOut(duration: 0.15), value: focused)
        .onMoveCommand { direction in
            switch direction {
            case .up: gain = min(gain + 1, range.upperBound)
            case .down: gain = max(gain - 1, range.lowerBound)
            default: break
            }
        }
    }
}
#endif
