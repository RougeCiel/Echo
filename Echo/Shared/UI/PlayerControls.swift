import AVKit
import EchoKit
import MediaPlayer
import SwiftUI

// MARK: - AirPlay and volume (iPhone, iPad)

#if os(iOS)
/// The system's AirPlay button: lists the speakers, TVs and headphones to
/// play on (AirPlay 2 works with the long-form audio session).
struct AirPlayButton: UIViewRepresentable {
    var diameter: CGFloat = 44

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = false
        view.backgroundColor = .clear
        view.tintColor = UIColor(white: 1, alpha: 0.6)
        view.activeTintColor = .white
        view.accessibilityLabel = "AirPlay"
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: AVRoutePickerView, context: Context) -> CGSize? {
        CGSize(width: diameter, height: diameter)
    }
}

/// The volume bar's level. Normally the system volume (the hardware buttons
/// move it, and it is the volume of whatever route plays, AirPlay included):
/// read from the audio session, set through the system's volume slider,
/// hidden in `VolumeRow`, the one way an app may change it. With that slider
/// on screen, the system's volume overlay stays away while the player shows.
///
/// Some routes take no volume from apps (many Bluetooth speakers, headsets
/// and car kits: the system then disables its slider, or ignores it): there
/// the bar sets Echo's own level instead (`PlayerController.outputGain`),
/// under the device's, which its buttons still set.
@MainActor
@Observable
final class SystemVolume {
    private(set) var level: Float = AVAudioSession.sharedInstance().outputVolume
    /// False on a route that refuses: the bar shows and sets Echo's level.
    private(set) var setsSystem = true
    /// The hidden `MPVolumeView`'s slider.
    @ObservationIgnored weak var slider: UISlider? {
        didSet { refresh() }
    }
    /// While dragging, the session's value lags behind the finger.
    @ObservationIgnored var isDragging = false {
        didSet { if oldValue, !isDragging { settleLater() } }
    }
    /// The system volume when the bar started moving it, and where to.
    @ObservationIgnored private var request: (from: Float, to: Float)?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored nonisolated(unsafe) private var routeObserver: NSObjectProtocol?
    @ObservationIgnored private var check: Task<Void, Never>?

    init() {
        observation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] session, _ in
            let value = session.outputVolume
            Task { @MainActor in
                guard let self, !self.isDragging, self.setsSystem else { return }
                self.level = value
            }
        }
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
                                                               object: nil, queue: .main) { [weak self] _ in
            // Once the system has set the new route up (the player resets
            // Echo's level when the device changes).
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                self?.refresh()
            }
        }
        refresh()
    }

    deinit {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
    }

    func set(_ value: Float) {
        let value = min(max(value, 0), 1)
        level = value
        guard setsSystem, let slider else {
            PlayerController.shared.outputGain = value
            return
        }
        let now = AVAudioSession.sharedInstance().outputVolume
        request = (request?.from ?? now, value)
        slider.value = value
        // The system answers a moment later; not at all on a route that
        // refuses. Judged once the bar has stopped moving.
        check?.cancel()
        check = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard let self, !Task.isCancelled, !self.isDragging else { return }
            self.judge()
        }
    }

    /// Whether the system followed the bar. A route that refuses keeps its
    /// volume where it was; a volume held under a cap (headphone safety)
    /// only refuses going up, so only a move down, or up from low, tells.
    private func judge() {
        guard let request, setsSystem else { return }
        self.request = nil
        let now = AVAudioSession.sharedInstance().outputVolume
        let moved = abs(now - request.from) >= 0.01, missed = abs(now - request.to) > 0.05
        let telling = request.to < request.from || request.from < 0.4
        guard !moved, missed, telling else { return }
        PlayerController.shared.volumeRefused = true
        // What the bar was moved to, as Echo's own level.
        PlayerController.shared.outputGain = request.to
        refresh()
    }

    /// Also called by the volume view as it lays out: the system hides and
    /// disables its slider there when the route refuses.
    func refresh() {
        let system = (slider?.isEnabled ?? true) && !PlayerController.shared.volumeRefused
        if system != setsSystem { setsSystem = system }
        // A route that takes the system volume never stays under Echo's
        // (known once the system's slider is there to tell).
        if system, slider != nil, PlayerController.shared.outputGain != 1 { PlayerController.shared.outputGain = 1 }
        guard !isDragging else { return }
        let value = system ? AVAudioSession.sharedInstance().outputVolume : PlayerController.shared.outputGain
        if value != level { level = value }
    }

    /// After a drag, the bar follows the system again once it has answered.
    private func settleLater() {
        check?.cancel()
        check = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard let self, !Task.isCancelled, !self.isDragging else { return }
            self.judge()
            self.refresh()
        }
    }
}

/// The system's volume view, invisible: it gives `SystemVolume` its slider.
private struct HiddenVolumeView: UIViewRepresentable {
    let volume: SystemVolume

    /// Tells `SystemVolume` when the system shows or hides its slider.
    final class VolumeView: MPVolumeView {
        weak var volume: SystemVolume?
        override func layoutSubviews() {
            super.layoutSubviews()
            // Out of the layout pass (it may run inside a SwiftUI update).
            DispatchQueue.main.async { [weak volume] in volume?.refresh() }
        }
    }

    func makeUIView(context: Context) -> MPVolumeView {
        let view = VolumeView(frame: CGRect(x: 0, y: 0, width: 40, height: 20))
        view.volume = volume
        view.alpha = 0.0001
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        DispatchQueue.main.async {
            volume.slider = view.subviews.lazy.compactMap { $0 as? UISlider }.first
        }
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {
        if volume.slider == nil {
            volume.slider = view.subviews.lazy.compactMap { $0 as? UISlider }.first
        }
    }
}

/// Speaker, the volume line, louder speaker. Like the progress bar: thin,
/// thicker under the finger; the drag moves the level from where it is, so
/// touching the line never jumps to full volume.
struct VolumeRow: View {
    @State private var volume = SystemVolume()
    @State private var dragStart: Float?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .accessibilityHidden(true)
            bar
            Image(systemName: "speaker.wave.3.fill")
                .accessibilityHidden(true)
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Color.white.opacity(dragStart != nil ? 0.85 : 0.55))
        .background { HiddenVolumeView(volume: volume).frame(width: 1, height: 1) }
    }

    private var bar: some View {
        let active = dragStart != nil
        let height: CGFloat = active ? 8 : 5
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.2))
                Capsule().fill(Color.white.opacity(active ? 1 : 0.8))
                    .frame(width: max(height, geo.size.width * CGFloat(volume.level)))
            }
            .frame(height: height)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if dragStart == nil {
                        dragStart = volume.level
                        volume.isDragging = true
                    }
                    let delta = Float(g.translation.width / max(geo.size.width, 1))
                    volume.set((dragStart ?? volume.level) + delta)
                }
                .onEnded { _ in
                    dragStart = nil
                    volume.isDragging = false
                })
        }
        .frame(height: 30)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: active)
        .accessibilityElement()
        .accessibilityLabel(volume.setsSystem ? "Volume" : "Volume d'Echo")
        .accessibilityHint(volume.setsSystem ? "" : "Cet appareil règle lui-même son volume : la barre règle celui d'Echo, en dessous.")
        .accessibilityValue("\(Int((volume.level * 100).rounded())) %")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: volume.set(volume.level + 0.0625)
            case .decrement: volume.set(volume.level - 0.0625)
            default: break
            }
        }
    }
}
#endif

#if os(macOS)
/// The Mac's volume: Echo's own level (`PlayerController.outputGain`, the
/// player's volume), under the system's, as Music's slider is. Kept between
/// launches; the player bar and À l'écoute share it.
struct VolumeSlider: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.fill")
                .accessibilityHidden(true)
            // Saved once the drag ends, not on every tick; the player reads
            // it back at launch.
            Slider(value: Binding(get: { Double(player.outputGain) },
                                  set: { player.outputGain = Float($0) }),
                   in: 0...1) { editing in
                if !editing { save() }
            }
                .controlSize(.small)
                .tint(Color.white.opacity(0.8))
                .accessibilityLabel("Volume")
                .accessibilityValue("\(Int((player.outputGain * 100).rounded())) %")
            Image(systemName: "speaker.wave.3.fill")
                .accessibilityHidden(true)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Color.white.opacity(0.55))
        .help("Volume")
    }

    private func save() {
        UserDefaults.standard.set(Double(player.outputGain), forKey: PlayerController.volumeKey)
    }
}

extension PlayerController {
    /// Cmd-↑ / Cmd-↓ and the Lecture menu: a tenth up or down, kept as the
    /// slider keeps it.
    func stepVolume(by delta: Float) {
        outputGain = min(max(((outputGain + delta) * 10).rounded() / 10, 0), 1)
        UserDefaults.standard.set(Double(outputGain), forKey: Self.volumeKey)
    }
}
#endif

// MARK: - Tool buttons

extension View {
    /// iOS: a larger touch area around a small control's label, which keeps
    /// its size and place.
    @ViewBuilder
    func touchMargin(horizontal: CGFloat, vertical: CGFloat) -> some View {
        #if os(iOS)
        padding(.horizontal, horizontal)
            .padding(.vertical, vertical)
            .contentShape(Rectangle())
            .padding(.horizontal, -horizontal)
            .padding(.vertical, -vertical)
        #else
        self
        #endif
    }
}

/// One of the player's bottom buttons (lyrics, queue): plain until it is on,
/// then on a soft disc, as in Music.
struct PlayerToolButton: View {
    let symbol: String
    let label: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            #if os(tvOS)
            // The style draws on and focused apart (the white disc is the focus there).
            Image(systemName: symbol)
                .font(.system(size: 18 * Metrics.scale, weight: .semibold))
            #else
            Image(systemName: symbol)
                .font(.system(size: 18 * Metrics.scale, weight: .semibold))
                .foregroundStyle(active ? Mono.primaryForeground : Color.white.opacity(0.6))
                .frame(width: 40 * Metrics.scale, height: 40 * Metrics.scale)
                .background { Circle().fill(Color.white.opacity(active ? 0.9 : 0)) }
                .contentShape(Circle())
                .animation(.easeOut(duration: 0.15), value: active)
            #endif
        }
        #if os(tvOS)
        .buttonStyle(PlayerToggleButtonStyle(selected: active, diameter: 52 * Metrics.scale))
        #else
        .buttonStyle(.plain)
        #endif
        .monoIconLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

#if os(tvOS)
/// The player's on / off buttons on a TV (lyrics, queue, shuffle, repeat,
/// autoplay): white only while focused, as everywhere on Apple TV; on but
/// not focused, a muted grey fill and a bright glyph, so a button left on
/// never looks like the one the remote is on.
struct PlayerToggleButtonStyle: ButtonStyle {
    let selected: Bool
    /// A disc this wide; nil: a glass pill around the label.
    var diameter: CGFloat?

    func makeBody(configuration: Configuration) -> some View {
        ToggleBody(configuration: configuration, selected: selected, diameter: diameter)
    }

    private struct ToggleBody: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        let diameter: CGFloat?
        @Environment(\.isFocused) private var isFocused
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = diameter == nil ? AnyShape(Capsule()) : AnyShape(Circle())
            configuration.label
                .foregroundStyle(isFocused ? Mono.primaryForeground : Color.white.opacity(selected ? 1 : 0.6))
                .frame(width: diameter, height: diameter)
                .padding(.horizontal, diameter == nil ? 16 * Metrics.scale : 0)
                .padding(.vertical, diameter == nil ? 8 * Metrics.scale : 0)
                .background {
                    ZStack {
                        if diameter == nil { Color.clear.glassSurface(Capsule()) }
                        shape.fill(Color.white.opacity(0.28)).opacity(selected ? 1 : 0)
                        shape.fill(Mono.foreground).opacity(isFocused ? 1 : 0)
                    }
                }
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.35)
                .scaleEffect(configuration.isPressed ? 0.94 : (isFocused ? 1.08 : 1))
                .shadow(color: .black.opacity(isFocused ? 0.4 : 0), radius: 14, y: 8)
                .animation(.easeOut(duration: 0.15), value: isFocused)
                .animation(.easeOut(duration: 0.15), value: selected)
        }
    }
}
#endif

// MARK: - Queue

/// A track to come, at `index` in the player's queue.
struct QueueEntry: Identifiable {
    let index: Int
    let track: Track
    /// Appended by autoplay, not queued by the listener.
    let isAutoplay: Bool
    /// The track's id and how many times it came before: stable when other
    /// tracks move.
    let id: String
}

extension PlayerController {
    /// The tracks after the current one, in the order they will play.
    var upcomingEntries: [QueueEntry] {
        guard let i = index, i + 1 < queue.count else { return [] }
        var seen: [String: Int] = [:]
        return ((i + 1)..<queue.count).map { j in
            let track = queue[j]
            let n = seen[track.id, default: 0]
            seen[track.id] = n + 1
            return QueueEntry(index: j, track: track, isAutoplay: autoplayIds.contains(track.id), id: "\(track.id)#\(n)")
        }
    }
}

/// What plays next: the tracks queued, then those autoplay found. Drag to
/// reorder (touch and hold), swipe to remove, touch to play (on a Mac: drag,
/// the context menu, click).
struct QueuePanel: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        let entries = player.upcomingEntries
        let mine = player.radioName == nil ? entries.filter { !$0.isAutoplay } : entries
        let auto = player.radioName == nil ? entries.filter(\.isAutoplay) : []
        VStack(alignment: .leading, spacing: 8 * Metrics.scale) {
            header(empty: entries.isEmpty)
            if entries.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Rien à suivre.").foregroundStyle(Mono.foreground)
                    Text(player.autoplay
                         ? "La lecture automatique enchaînera des titres proches à la fin de celui-ci."
                         : Self.queueHint)
                        .foregroundStyle(Mono.mutedForeground)
                }
                .font(MonoFont.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, 8)
            } else {
                list(mine: mine, auto: auto)
            }
        }
    }

    #if os(tvOS)
    private static let queueHint = "Appuyez longuement sur un titre, puis Lire ensuite ou Ajouter à la file."
    #elseif os(macOS)
    private static let queueHint = "Faites un clic droit (ou Contrôle-clic) sur un titre, puis Lire ensuite ou Ajouter à la file."
    #else
    private static let queueHint = "Touchez longuement un titre, puis Lire ensuite ou Ajouter à la file."
    #endif

    /// Small text over the blurred cover: brighter than the pages' muted grey,
    /// which a pale cover swallowed. A TV keeps the grey.
    #if os(tvOS)
    private static let quietText = Mono.mutedForeground
    #else
    private static let quietText = Color.white.opacity(0.7)
    #endif

    private func header(empty: Bool) -> some View {
        HStack(spacing: 8) {
            Text(player.radioName.map { "Radio · \($0)" } ?? "À suivre")
                .font(MonoFont.body.weight(.bold))
                .foregroundStyle(Mono.foreground)
                .lineLimit(1)
            Spacer(minLength: 8)
            if player.radioName == nil {
                Button { player.autoplay.toggle() } label: {
                    #if os(tvOS)
                    // A pill: grey when on, white only when focused (`.plain` barely shows the focus).
                    Image(systemName: "infinity")
                        .font(.system(size: 14 * Metrics.scale, weight: .bold))
                    #else
                    Image(systemName: "infinity")
                        .font(.system(size: 14 * Metrics.scale, weight: .bold))
                        .foregroundStyle(player.autoplay ? Mono.primaryForeground : Color.white.opacity(0.7))
                        .frame(width: 34 * Metrics.scale, height: 28 * Metrics.scale)
                        .background { Capsule().fill(Color.white.opacity(player.autoplay ? 0.9 : 0.12)) }
                        .touchMargin(horizontal: 5, vertical: 8)
                    #endif
                }
                #if os(tvOS)
                .buttonStyle(PlayerToggleButtonStyle(selected: player.autoplay))
                #else
                .buttonStyle(.plain)
                #endif
                .monoIconLabel("Lecture automatique")
                .accessibilityValue(player.autoplay ? "Activée" : "Désactivée")
            }
            if !empty {
                Button { withAnimation { player.clearUpcoming() } } label: {
                    Text("Effacer").touchMargin(horizontal: 0, vertical: 12)
                }
                    .font(MonoFont.secondary.weight(.semibold))
                    #if os(tvOS)
                    // No colour of its own: the style's turns dark on the light
                    // focus plate (a muted grey stayed, unreadable).
                    .monoSecondaryButtonStyle()
                    #else
                    .foregroundStyle(Self.quietText)
                    .buttonStyle(.plain)
                    #endif
                    .accessibilityLabel("Effacer la file")
            }
        }
    }

    @ViewBuilder
    private func list(mine: [QueueEntry], auto: [QueueEntry]) -> some View {
        #if os(tvOS)
        // Clipped to the panel (rows scrolled past it drew over the page);
        // the padding leaves room for the focused row's lift and shadow.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2 * Metrics.scale) {
                ForEach(mine) { row($0) }
                if !auto.isEmpty {
                    autoplayHeader
                        .padding(.top, mine.isEmpty ? 0 : 12 * Metrics.scale)
                        .padding(.bottom, 4 * Metrics.scale)
                    ForEach(auto) { row($0) }
                }
            }
            .padding(.horizontal, 8 * Metrics.scale)
            .padding(.vertical, 12 * Metrics.scale)
        }
        #else
        List {
            if !mine.isEmpty {
                Section {
                    ForEach(mine) { row($0) }
                        .onMove { move($0, $1, in: mine) }
                        .onDelete { remove($0, in: mine) }
                }
            }
            if !auto.isEmpty {
                Section {
                    ForEach(auto) { row($0) }
                        .onMove { move($0, $1, in: auto) }
                        .onDelete { remove($0, in: auto) }
                } header: {
                    // On the rows' own padding, so it lines up with their covers.
                    autoplayHeader
                        .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 6, trailing: 0))
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollIndicators(panelIndicators)
        .environment(\.defaultMinListRowHeight, 1)
        // Scrolled to the end, the last row stands clear of the fade.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: Self.bottomFade).allowsHitTesting(false)
        }
        // Rows fade out at the edges, as the lyrics do. Fixed heights: the top
        // one is a row's own padding, so the first cover at rest stays whole.
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 8)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Self.bottomFade)
            }
        }
        // The covers line up with « À suivre »: the whole list moves by the
        // rows' own padding (negative row insets may be clipped).
        .padding(.leading, -Self.rowInset)
        #endif
    }

    #if !os(tvOS)
    private static let bottomFade: CGFloat = 24
    #if os(macOS)
    /// `TrackRow`'s 12 pt, and the 8 pt a plain list adds on the Mac.
    private static let rowInset: CGFloat = 20
    #else
    /// `TrackRow`'s padding.
    private static let rowInset: CGFloat = 12
    #endif
    #endif

    /// Above the tracks autoplay found, apart from those queued.
    private var autoplayHeader: some View {
        Text("Lecture automatique")
            .font(MonoFont.eyebrow)
            .textCase(.uppercase)
            .foregroundStyle(Self.quietText)
    }

    private func row(_ entry: QueueEntry) -> some View {
        let removal = TrackRemoval(title: "Retirer de la file") {
            withAnimation { player.removeFromQueue(at: [entry.index]) }
        }
        return Button { player.playAt(entry.index) } label: {
            HStack(spacing: 0) {
                TrackRow(track: entry.track, removal: removal)
                #if !os(tvOS)
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.35))
                    .padding(.leading, 2)
                    .accessibilityHidden(true)
                #endif
            }
        }
        .buttonStyle(MonoRowButtonStyle())
        .trackMenu(entry.track, removal: removal)
        #if !os(tvOS)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        #endif
    }

    /// List offsets within a section, to offsets in the queue.
    private func move(_ source: IndexSet, _ destination: Int, in entries: [QueueEntry]) {
        let from = IndexSet(source.map { entries[$0].index })
        let to = destination < entries.count ? entries[destination].index : (entries.last?.index ?? 0) + 1
        player.moveInQueue(from: from, to: to)
    }

    private func remove(_ offsets: IndexSet, in entries: [QueueEntry]) {
        player.removeFromQueue(at: IndexSet(offsets.map { entries[$0].index }))
    }
}
