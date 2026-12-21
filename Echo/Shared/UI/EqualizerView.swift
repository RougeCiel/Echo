import EchoKit
import SwiftUI

/// The equalizer (#equalizer-panel): on/off, presets, preamp, number of bands
/// and one vertical slider per band. On Apple TV, without sliders, a band is
/// clicked to open the full-screen band editor (`TVBandEditor`).
struct EqualizerView: View {
    @State private var store = EqualizerStore.shared
    #if os(tvOS)
    @State private var editing = false
    @State private var editedBand = 0
    @FocusState private var focusedBand: Int?
    #endif

    var body: some View {
        Form {
            Section {
                Toggle("Activé", isOn: $store.settings.enabled)
                    .monoRow()
                SettingsPicker("Préréglage", selection: presetBinding, choices: presetChoices) { id in
                    EqualizerPreset.named(id)?.name ?? "Personnalisé"
                }
                .monoRow()
                #if os(tvOS)
                SettingsPicker("Préampli", selection: $store.settings.preamp,
                               choices: Array(stride(from: -12.0, through: 12.0, by: 1))) { Self.db($0) }
                SettingsPicker("Bandes", selection: bandCountBinding, choices: Array(EqualizerSettings.bandRange)) { "\($0)" }
                    .settingsHelp(Self.bandsHelp)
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
                // On Apple TV the side pane already says « Égaliseur ».
                #if !os(tvOS)
                Text("Égaliseur")
                    .font(MonoFont.eyebrow)
                    .textCase(.uppercase)
                    .foregroundStyle(Mono.mutedForeground)
                #endif
            } footer: {
                SettingsFooter(Self.preampHelp)
            }
            .settingsHelp(Self.preampHelp)

            Section {
                bands
                    .opacity(store.settings.enabled ? 1 : 0.4)
                    .monoRow()
                Button("Remettre à zéro") { store.settings.apply(EqualizerPreset.all[0]); store.settings.preamp = 0 }
                    .monoRow()
            }
            #if os(tvOS)
            .settingsHelp("Cliquez sur une bande pour la régler à la télécommande : haut et bas changent son gain, gauche et droite passent à la bande voisine.")
            #endif
        }
        .formStyle(.grouped)
        .settingsFormLayout()
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
        .background(Mono.background.ignoresSafeArea())
        .settingsPage("Égaliseur", symbol: "slider.vertical.3",
                      intro: "Choisissez un préréglage, ou réglez chaque bande à votre goût. L'égaliseur s'applique à tout ce que vous écoutez.")
        #if os(tvOS)
        .fullScreenCover(isPresented: $editing, onDismiss: {
            // Back on the page, on the band left in the editor. A moment after
            // the cover is gone: the focus engine first puts the focus back on
            // the band the editor was opened from.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { focusedBand = editedBand }
        }) {
            TVBandEditor(band: $editedBand)
                .preferredColorScheme(.dark)
        }
        #endif
    }

    private static let preampHelp = "Baissez le préampli si vous montez beaucoup les bandes, pour éviter la saturation."
    #if os(tvOS)
    private static let bandsHelp = "Le nombre de bandes réglables : davantage pour un réglage plus fin, moins pour aller plus vite. Les réglages en cours sont repris sur les nouvelles bandes."
    #endif

    /// « Personnalisé » while the bands match no preset, then the presets.
    private var presetChoices: [String] {
        (store.settings.preset == nil ? ["custom"] : []) + EqualizerPreset.all.map(\.id)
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

    #if os(tvOS)
    /// The bands, each a button that opens the editor on it. Room around
    /// them (padding) for the focused band's scale, which the scroll view
    /// would clip; 16 bands fit the width, more scroll.
    private var bands: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(Array(store.settings.frequencies.enumerated()), id: \.offset) { i, frequency in
                    Button {
                        editedBand = i
                        editing = true
                    } label: {
                        TVBandColumn(gain: store.settings.gains.indices.contains(i) ? store.settings.gains[i] : 0,
                                     label: Self.hz(frequency), height: 220, barWidth: 26)
                            .frame(width: 56)
                    }
                    .buttonStyle(TVBandButtonStyle())
                    .focused($focusedBand, equals: i)
                    .accessibilityLabel("\(Self.hz(frequency)) Hz")
                    .accessibilityValue(Self.db(store.settings.gains.indices.contains(i) ? store.settings.gains[i] : 0))
                }
            }
            .padding(.vertical, 30)
            .padding(.horizontal, 12)
        }
        .focusSection()
    }
    #else
    /// Spread across the card when they fit (a wide iPad or Mac window),
    /// scrolling sideways only when they do not.
    private var bands: some View {
        ViewThatFits(in: .horizontal) {
            bandRow(spread: true)
            ScrollView(.horizontal, showsIndicators: false) {
                bandRow(spread: false)
            }
        }
    }

    private func bandRow(spread: Bool) -> some View {
        // Spread: tight gaps, the columns share out the rest of the card.
        HStack(alignment: .bottom, spacing: spread ? 4 : (store.settings.bandCount > 16 ? 6 : 12)) {
            ForEach(Array(store.settings.frequencies.enumerated()), id: \.offset) { i, frequency in
                BandSlider(gain: gainBinding(i), label: Self.hz(frequency))
                    .frame(maxWidth: spread ? .infinity : nil)
            }
        }
        .padding(.vertical, 8)
    }
    #endif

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

#if !os(tvOS)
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
                // A fixed width: « 0 » is narrower than « -11,5 », and a row
                // whose width followed the gains would flip between spread
                // and scrolling mid-drag, cancelling it.
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: 36)
            Slider(value: $gain, in: EqualizerSettings.gainRange)
                .frame(width: height)
                .rotationEffect(.degrees(-90))
                .frame(width: 28, height: height)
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

#endif

#if os(tvOS)
/// A band drawn for the TV: the gain on top, the bar, the frequency below.
/// `active`: the focused band, or the one being changed in the editor.
private struct TVBandColumn: View {
    let gain: Double
    let label: String
    let height: CGFloat
    let barWidth: CGFloat
    var active = false
    /// In the editor: the up and down arrows around the band changed.
    var editor = false
    @Environment(\.monoFocused) private var focused

    var body: some View {
        let range = EqualizerSettings.gainRange
        let fraction = (gain - range.lowerBound) / (range.upperBound - range.lowerBound)
        let lit = active || focused
        VStack(spacing: 10) {
            if editor { Image(systemName: "chevron.up").opacity(active ? 1 : 0) }
            Text(EqualizerView.db(gain).replacingOccurrences(of: " dB", with: ""))
                .font(MonoFont.caption)
                .monospacedDigit()
                .foregroundStyle(lit || gain != 0 ? Mono.foreground : Mono.mutedForeground)
            ZStack(alignment: .bottom) {
                Capsule().fill(Mono.foreground.opacity(lit ? 0.25 : 0.12))
                Capsule().fill(lit ? Mono.foreground : Mono.foreground.opacity(0.55))
                    .frame(height: max(barWidth, height * fraction))
            }
            .frame(width: barWidth, height: height)
            Text(label)
                .font(MonoFont.caption)
                .foregroundStyle(lit ? Mono.foreground : Mono.mutedForeground)
                .lineLimit(1)
                .fixedSize()
            if editor { Image(systemName: "chevron.down").opacity(active ? 1 : 0) }
        }
        .font(MonoFont.caption)
        .foregroundStyle(Mono.foreground)
        .animation(.easeOut(duration: 0.15), value: gain)
    }
}

/// A band on the page: grows and lights up when focused.
private struct TVBandButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BandBody(configuration: configuration)
    }

    private struct BandBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .environment(\.monoFocused, isFocused)
                .padding(.vertical, 8)
                .background {
                    RoundedRectangle(cornerRadius: Mono.radius, style: .continuous)
                        .fill(Mono.secondary)
                        .opacity(isFocused ? 1 : 0)
                }
                .scaleEffect(isFocused ? 1.12 : (configuration.isPressed ? 0.97 : 1))
                .shadow(color: .black.opacity(isFocused ? 0.4 : 0), radius: 16, y: 8)
                .animation(.easeOut(duration: 0.15), value: isFocused)
        }
    }
}

/// The bands changed with the remote, full screen so that nothing else can
/// take the focus: in a form, up and down would also move the focus to the
/// rows around the band (or to the tab bar), a step at a time. Up and down
/// change the gain, left and right go to the next band; a click or Menu
/// closes it.
private struct TVBandEditor: View {
    @Binding var band: Int
    @State private var store = EqualizerStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let settings = store.settings
        let count = settings.bandCount
        VStack(spacing: 50) {
            VStack(spacing: 12) {
                Text("Égaliseur").font(MonoFont.eyebrow).textCase(.uppercase).foregroundStyle(Mono.mutedForeground)
                Text("\(EqualizerView.hz(settings.frequencies[min(band, count - 1)])) Hz · \(EqualizerView.db(gain))")
                    .font(MonoFont.pageTitle)
                    .monospacedDigit()
                    .foregroundStyle(Mono.foreground)
                if !settings.enabled {
                    Text("L'égaliseur est désactivé : activez-le pour entendre ces réglages.")
                        .font(MonoFont.secondary)
                        .foregroundStyle(Mono.warning)
                }
            }
            // One button for all the bands: the only thing that can take the
            // focus, so the remote's arrows all come to `onMoveCommand`.
            Button { dismiss() } label: {
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(Array(settings.frequencies.enumerated()), id: \.offset) { i, frequency in
                        TVBandColumn(gain: settings.gains.indices.contains(i) ? settings.gains[i] : 0,
                                     label: EqualizerView.hz(frequency), height: 400,
                                     barWidth: count > 16 ? 26 : 44, active: i == band, editor: true)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .buttonStyle(TVBandEditorButtonStyle())
            .onMoveCommand { direction in
                switch direction {
                case .up: setGain(gain + 1)
                case .down: setGain(gain - 1)
                case .left: band = max(band - 1, 0)
                case .right: band = min(band + 1, count - 1)
                @unknown default: break
                }
            }
            Text("Haut et bas : gain · Gauche et droite : bande · Cliquez ou appuyez sur Retour pour terminer")
                .font(MonoFont.secondary)
                .foregroundStyle(Mono.mutedForeground)
        }
        .padding(Metrics.pagePadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Mono.background.ignoresSafeArea())
    }

    private var gain: Double {
        store.settings.gains.indices.contains(band) ? store.settings.gains[band] : 0
    }

    private func setGain(_ db: Double) {
        store.settings.setGain((db * 2).rounded() / 2, band: band)
    }
}

/// The editor's bands as they are: no platter, the band changed is lit.
private struct TVBandEditorButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}
#endif
