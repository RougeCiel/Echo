#if os(iOS)
import EchoKit
import SwiftUI
import UIKit

// MARK: - State

/// The full player growing out of the mini player and shrinking back into
/// it, as in Music: one card whose frame goes from the mini player's glass to
/// the whole window, the cover flying from one player to the other.
///
/// An overlay above the tabs rather than a `fullScreenCover` with a zoom: the
/// zoom never found its source in the tab bar's accessory (UIKit hosts it
/// apart), so the system fell back to a card appearing mid-screen.
@Observable
@MainActor
final class PlayerExpansion {
    /// Views whose frame is read from UIKit, in window coordinates.
    enum Slot { case stage, mini, miniArtwork }

    /// The player's own coordinate space in the overlay, which the card's
    /// motion does not move: the covers report their frame in it.
    static let space = "PlayerExpansion.player"

    /// The player is in the overlay: from the first frame of opening to the
    /// last of closing.
    private(set) var isPresented = false
    /// Where it is heading: open (opening or open), or closed.
    private(set) var isExpanded = false
    /// 0: folded into the mini player; 1: open. The animated value.
    private(set) var progress: CGFloat = 0
    /// How far the open player follows the finger down.
    private(set) var dragOffset: CGFloat = 0
    /// The cover flies between the two players: the real ones hide meanwhile.
    private(set) var isTransitioning = false
    /// Reduce Motion: a cross-fade, nothing moves.
    var reducesMotion = false

    private(set) var miniFrame: CGRect?
    private(set) var miniCornerRadius: CGFloat = 24
    /// The tab bar's accessory is beside the shrunk tab bar: its row holds
    /// the title and play / pause alone (the copy on the card follows it).
    var miniIsInline = false
    private(set) var miniArtworkFrame: CGRect?
    private(set) var miniArtworkCornerRadius: CGFloat = 6
    /// Where the player is laid out (the window's safe area).
    private(set) var stageFrame: CGRect = .zero
    private(set) var windowBounds: CGRect = .zero
    private(set) var bottomSafeInset: CGFloat = 0
    /// The screen's rounded corners, which the card takes while it moves.
    private(set) var screenCornerRadius: CGFloat = 0
    /// The cover the player shows (the large one, the lyrics' and queue's
    /// thumbnail, or the wide layout's), as drawn, in `space`.
    private(set) var fullArtworkLocalFrame: CGRect?
    private(set) var fullArtworkCornerRadius: CGFloat = 18
    /// That cover's shadow, as drawn: the flying one lands with it.
    private(set) var fullArtworkShadow = ArtworkShadow.none

    /// The player's cover in window coordinates, the player open and still.
    var fullArtworkFrame: CGRect? {
        fullArtworkLocalFrame?.offsetBy(dx: stageFrame.minX, dy: stageFrame.minY)
    }

    /// The mini player's titles and buttons: a copy rides the card's top
    /// edge, swapped with them in the same frame, until the player is gone
    /// (with Reduce Motion they fade with the rest).
    var hidesMiniContent: Bool { reducesMotion ? isExpanded : isPresented }
    /// The mini player's cover: the flying one stands in for it until the
    /// player is gone (with Reduce Motion it fades with the rest).
    var hidesMiniArtwork: Bool { reducesMotion ? isExpanded : isPresented }

    /// Bumped by every open and close: the completion of an animation that a
    /// newer one took over does nothing.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var probes: [Slot: [WeakProbe]] = [:]
    @ObservationIgnored private var stamp = 0

    // MARK: Open and close

    private static let openAnimation = Animation.interpolatingSpring(duration: 0.5, bounce: 0)
    private static let fadeAnimation = Animation.easeInOut(duration: 0.25)

    func open() {
        guard !isExpanded else { return }
        // A search field's keyboard would stay over the player (it is not
        // presented, so UIKit does not end the editing).
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        refreshFrames()
        generation += 1
        let generation = generation
        isExpanded = true
        // Inserted without animation: the card is drawn from the progress
        // alone, which starts from where it is (0, or mid-way when closing).
        isPresented = true
        isTransitioning = !reducesMotion && miniArtworkFrame != nil
        withAnimation(reducesMotion ? Self.fadeAnimation : Self.openAnimation, completionCriteria: .removed) {
            progress = 1
            dragOffset = 0
        } completion: { [weak self] in
            guard let self, self.generation == generation else { return }
            self.isTransitioning = false
        }
        announceScreenChange(generation)
    }

    /// Back into the mini player, from wherever the card is. `velocity`: the
    /// finger's, downwards, in points per second.
    func close(velocity: CGFloat = 0) {
        guard isExpanded else { return }
        refreshFrames()
        generation += 1
        let generation = generation
        isExpanded = false
        isTransitioning = !reducesMotion && miniArtworkFrame != nil
        // The spring starts at the finger's speed: the share of the way
        // left to the mini player covered per second. None once pulled past
        // the mini player's top: the card then goes up to it, against the
        // finger, and a head start would only make it jump.
        let remaining = geometry.mini.minY - max(dragOffset, 0)
        let speed = remaining > 1 ? Double(min(max(velocity / remaining, 0), 8)) : 0
        let animation = reducesMotion
            ? Self.fadeAnimation
            : .interpolatingSpring(duration: 0.45, bounce: 0, initialVelocity: speed)
        // The drag offset stays: the card shrinks from where the finger left it.
        withAnimation(animation, completionCriteria: .removed) {
            progress = 0
        } completion: { [weak self] in
            guard let self, self.generation == generation else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                self.isPresented = false
                self.isTransitioning = false
                self.dragOffset = 0
            }
        }
        announceScreenChange(generation)
    }

    /// VoiceOver: the page changed (the player hides the tabs, or gives them
    /// back), as a presented player would tell it. Once the change is in the
    /// accessibility tree, and only if no newer open or close came meanwhile.
    private func announceScreenChange(_ generation: Int) {
        guard UIAccessibility.isVoiceOverRunning else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, self.generation == generation else { return }
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
    }

    /// Gone at once (nothing plays any more).
    func dismiss() {
        generation += 1
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            isExpanded = false
            isPresented = false
            isTransitioning = false
            progress = 0
            dragOffset = 0
        }
    }

    // MARK: Interactive dismissal

    func dragChanged(_ translation: CGFloat) {
        guard isExpanded else { return }
        // Up: a little give, nothing more.
        dragOffset = translation >= 0 ? translation : -Self.rubberBand(-translation)
    }

    func dragEnded(translation: CGFloat, predicted: CGFloat, velocity: CGFloat) {
        guard isExpanded else { return }
        if predicted > 250 || (translation > 120 && velocity > -100) {
            close(velocity: velocity)
        } else {
            withAnimation(.interpolatingSpring(duration: 0.35, bounce: 0)) { dragOffset = 0 }
        }
    }

    /// The gesture ended without `dragEnded` (the system took the touch).
    func dragCancelled() {
        guard isExpanded, dragOffset != 0 else { return }
        withAnimation(.interpolatingSpring(duration: 0.35, bounce: 0)) { dragOffset = 0 }
    }

    private static func rubberBand(_ distance: CGFloat) -> CGFloat {
        let limit: CGFloat = 24
        return limit * (1 - 1 / (distance / limit * 0.55 + 1))
    }

    // MARK: Geometry

    var geometry: ExpansionGeometry {
        let mini = miniFrame ?? fallbackMiniFrame
        return ExpansionGeometry(window: windowBounds, stage: stageFrame, mini: mini,
                                 miniCornerRadius: miniFrame == nil ? mini.height / 2 : miniCornerRadius,
                                 screenCornerRadius: screenCornerRadius, reducesMotion: reducesMotion)
    }

    /// Before the mini player was ever laid out: a capsule above the tab bar.
    private var fallbackMiniFrame: CGRect {
        let width = min(windowBounds.width - 40, 480)
        let height: CGFloat = 52
        return CGRect(x: windowBounds.midX - width / 2, y: windowBounds.maxY - bottomSafeInset - 60 - height,
                      width: width, height: height)
    }

    func reportFullArtwork(_ frame: CGRect, cornerRadius: CGFloat, shadow: ArtworkShadow) {
        update(\.fullArtworkLocalFrame, frame)
        update(\.fullArtworkCornerRadius, cornerRadius)
        update(\.fullArtworkShadow, shadow)
    }

    // MARK: Probes

    private struct WeakProbe { weak var view: ExpansionProbeView? }

    fileprivate func attach(_ probe: ExpansionProbeView) {
        stamp += 1
        probe.stamp = stamp
        var list = probes[probe.slot, default: []].filter { $0.view != nil && $0.view !== probe }
        list.append(WeakProbe(view: probe))
        probes[probe.slot] = list
    }

    /// The one on screen: the tabs each have a mini player before iOS 26.1,
    /// only the selected tab's is in the window. The latest shown wins.
    private func current(_ slot: Slot) -> ExpansionProbeView? {
        probes[slot]?.compactMap(\.view).filter(\.isOnScreen).max { $0.stamp < $1.stamp }
    }

    fileprivate func probeDidLayout(_ probe: ExpansionProbeView) {
        guard current(probe.slot) === probe else { return }
        read(probe)
    }

    /// Read again at each open and close: the accessory moves (the tab bar
    /// shrinks on scroll) without its size changing, so without a layout.
    func refreshFrames() {
        for slot in [Slot.stage, .mini, .miniArtwork] {
            if let probe = current(slot) { read(probe) }
        }
    }

    private func read(_ probe: ExpansionProbeView) {
        guard let window = probe.window else { return }
        let frame = probe.convert(probe.bounds, to: nil)
        switch probe.slot {
        case .stage:
            update(\.stageFrame, frame)
            update(\.windowBounds, window.bounds)
            update(\.bottomSafeInset, window.safeAreaInsets.bottom)
            // No public API gives the display's corner radius; these sit
            // inside the real ones, so the switch to square at rest is unseen.
            let rounded = window.safeAreaInsets.bottom > 0
            let radius: CGFloat = rounded ? (window.traitCollection.userInterfaceIdiom == .pad ? 18 : 44) : 0
            update(\.screenCornerRadius, radius)
        case .mini:
            update(\.miniFrame, frame)
            update(\.miniCornerRadius, probe.cornerRadius ?? frame.height / 2)
        case .miniArtwork:
            update(\.miniArtworkFrame, frame)
            update(\.miniArtworkCornerRadius, probe.cornerRadius ?? 6)
        }
    }

    /// Only real changes: an observed property notifies on every write.
    private func update<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<PlayerExpansion, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }
}

// MARK: - Geometry

/// Where the card and the cover are for a progress and a drag, in window
/// coordinates.
struct ExpansionGeometry {
    var window: CGRect
    /// Where the player is laid out: the overlay's own coordinates.
    var stage: CGRect
    var mini: CGRect
    var miniCornerRadius: CGFloat
    var screenCornerRadius: CGFloat
    var reducesMotion: Bool

    /// Down to 0.92 as the finger pulls the player down.
    func dragScale(_ drag: CGFloat) -> CGFloat {
        1 - 0.08 * min(max(drag, 0) / 600, 1)
    }

    /// `rect` of the open player, where the drag draws it: scaled about the
    /// window's top centre, moved down with the finger.
    func placed(_ rect: CGRect, drag: CGFloat) -> CGRect {
        let scale = dragScale(drag)
        return CGRect(x: window.midX + (rect.minX - window.midX) * scale,
                      y: window.minY + max(drag, 0) + (rect.minY - window.minY) * scale,
                      width: rect.width * scale, height: rect.height * scale)
    }

    func card(_ progress: CGFloat, drag: CGFloat) -> CGRect {
        let open = placed(window, drag: drag)
        return reducesMotion ? open : mini.interpolated(to: open, progress)
    }

    /// Open and still: no clipping at all (nothing to round, and a rotation
    /// never shows a stale clip).
    func isAtRest(_ progress: CGFloat, drag: CGFloat) -> Bool {
        progress >= 1 && drag == 0
    }

    func cornerRadius(_ progress: CGFloat) -> CGFloat {
        reducesMotion ? screenCornerRadius : miniCornerRadius + (screenCornerRadius - miniCornerRadius) * progress
    }
}

private extension CGRect {
    func interpolated(to other: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: minX + (other.minX - minX) * t, y: minY + (other.minY - minY) * t,
               width: width + (other.width - width) * t, height: height + (other.height - height) * t)
    }

    /// Scaled about its centre, as `scaleEffect` draws it.
    func scaled(by scale: CGFloat) -> CGRect {
        insetBy(dx: width * (1 - scale) / 2, dy: height * (1 - scale) / 2)
    }
}

/// 0 below the range, 1 above, linear in between.
private func ramp(_ value: CGFloat, _ range: ClosedRange<CGFloat>) -> Double {
    Double(min(max((value - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1))
}

// MARK: - Overlay

/// Above the tabs (and their bar and accessory): the dimmed page, the card
/// (the player's backdrop, then its controls), and the flying cover. Always
/// in the hierarchy, empty while closed, so the progress animates from where
/// it is instead of starting at its end with a freshly inserted view.
struct ExpandingPlayer<Player: View, MiniRow: View>: View {
    let expansion: PlayerExpansion
    @ViewBuilder var player: Player
    /// A copy of the mini player's row, without its cover: it rides the
    /// card's top edge and fades, so the mini player itself seems to grow.
    @ViewBuilder var miniRow: MiniRow
    @Environment(PlayerController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Read here, where nothing moves: inside the card, the card's offset
        // takes the backdrop off the screen's edges, and `ignoresSafeArea`
        // then left the band under the status bar empty all through the motion.
        GeometryReader { proxy in
            overlay(safeArea: proxy.safeAreaInsets)
        }
        // Closing, the page is live again: a tap on the mini player reopens,
        // and VoiceOver leaves the player that is going away.
        .allowsHitTesting(expansion.isExpanded)
        .accessibilityHidden(!expansion.isExpanded)
        .onChange(of: reduceMotion, initial: true) { _, reduce in expansion.reducesMotion = reduce }
    }

    private func overlay(safeArea: EdgeInsets) -> some View {
        let geometry = expansion.geometry
        let progress = expansion.progress
        let drag = expansion.dragOffset
        return ZStack {
            // Where the player is laid out, in window coordinates.
            Color.clear
                .background(ExpansionProbe(expansion: expansion, slot: .stage))
            Color.black
                .opacity(0.3 * progress)
                .ignoresSafeArea()
            // The backdrop first: at the start the accessory's own glass
            // still shows, then the card darkens as it grows.
            ZStack {
                if expansion.isPresented {
                    // The whole window, as the card's motion expects, sized in
                    // the same layout pass (a rotation keeps it in step).
                    NowPlayingBackground(ignoresSafeArea: false)
                        .padding(EdgeInsets(top: -safeArea.top, leading: -safeArea.leading,
                                            bottom: -safeArea.bottom, trailing: -safeArea.trailing))
                        .transition(.identity)
                }
            }
            .modifier(CardEffect(progress: progress, drag: drag, geometry: geometry, fade: 0...0.15, followsRubberBand: false))
            ZStack {
                if expansion.isTransitioning {
                    miniRow
                        .modifier(MiniRowEffect(progress: progress, drag: drag, geometry: geometry))
                        .transition(.identity)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            ZStack {
                if expansion.isPresented {
                    player
                        .coordinateSpace(.named(PlayerExpansion.space))
                        .environment(expansion)
                        .transition(.identity)
                }
            }
            .modifier(CardEffect(progress: progress, drag: drag, geometry: geometry, fade: 0.15...0.7,
                                 followsRubberBand: true, drawsFromStart: true))
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(expansion.isExpanded ? .isModal : [])
            .accessibilityAction(.escape) { expansion.close() }
            Color.clear
                .modifier(FlyingCover(progress: progress, drag: drag, geometry: geometry,
                                      url: controller.current?.artworkURL,
                                      from: expansion.miniArtworkFrame, fromRadius: expansion.miniArtworkCornerRadius,
                                      to: expansion.fullArtworkFrame, toRadius: expansion.fullArtworkCornerRadius,
                                      toShadow: expansion.fullArtworkShadow,
                                      isVisible: expansion.isTransitioning))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// One layer of the card: laid out at the full window size all along (no
/// layout per frame), moved with the card's top edge, clipped by it, faded
/// in over its share of the progress.
private struct CardEffect: ViewModifier, Animatable {
    var progress: CGFloat
    var drag: CGFloat
    let geometry: ExpansionGeometry
    let fade: ClosedRange<CGFloat>
    /// The controls give a little when pulled up; the backdrop stays.
    let followsRubberBand: Bool
    /// Drawn, all but transparent, from the first frame rather than from its
    /// fade: its first render (its glass buttons) then costs no frame mid-flight.
    var drawsFromStart = false

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(progress, drag) }
        set { progress = newValue.first; drag = newValue.second }
    }

    func body(content: Content) -> some View {
        let g = geometry
        let p = min(max(progress, 0), 1)
        let card = g.card(p, drag: drag)
        let stage = g.stage
        // The window's top centre, in the stage's unit coordinates.
        let anchor = UnitPoint(x: stage.width > 0 ? (g.window.midX - stage.minX) / stage.width : 0.5,
                               y: stage.height > 0 ? (g.window.minY - stage.minY) / stage.height : 0)
        let lift = followsRubberBand ? min(drag, 0) : 0
        content
            .scaleEffect(g.dragScale(drag), anchor: anchor)
            .offset(x: card.midX - g.window.midX, y: card.minY - g.window.minY + lift)
            .clipShape(CardShape(rect: card.offsetBy(dx: -stage.minX, dy: -stage.minY),
                                 cornerRadius: g.cornerRadius(p),
                                 isUnbounded: g.isAtRest(p, drag: drag)))
            .opacity(g.reducesMotion ? Double(p) : max(ramp(p, fade), drawsFromStart ? 0.002 : 0))
    }
}

/// The copy of the mini player's row: at the mini player's size, on the
/// card's top edge, fading as the player's own controls come in. At 0 it is
/// exactly over the real row, which hides in the same frame.
private struct MiniRowEffect: ViewModifier, Animatable {
    var progress: CGFloat
    var drag: CGFloat
    let geometry: ExpansionGeometry

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(progress, drag) }
        set { progress = newValue.first; drag = newValue.second }
    }

    func body(content: Content) -> some View {
        let g = geometry
        let p = min(max(progress, 0), 1)
        let card = g.card(p, drag: drag)
        // As the card: smaller while pulled down, the mini player's size as it lands.
        let scale = 1 + (g.dragScale(drag) - 1) * p
        content
            .frame(width: g.mini.width, height: g.mini.height)
            .scaleEffect(scale, anchor: .top)
            .position(x: card.midX - g.stage.minX, y: card.minY + g.mini.height / 2 - g.stage.minY)
            .opacity(1 - ramp(p, 0...0.25))
    }
}

/// The card's outline, in the stage's coordinates (it reaches past the
/// stage, under the status bar and the home indicator).
private struct CardShape: Shape {
    let rect: CGRect
    let cornerRadius: CGFloat
    let isUnbounded: Bool

    func path(in bounds: CGRect) -> Path {
        if isUnbounded { return Path(bounds.insetBy(dx: -10_000, dy: -10_000)) }
        let radius = max(min(cornerRadius, rect.width / 2, rect.height / 2), 0)
        return Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
    }
}

/// The cover, from the mini player's thumbnail to its place in the player,
/// above everything. Laid out at the player's cover size and scaled, so the
/// image is fetched once, at the size the player shows.
private struct FlyingCover: ViewModifier, Animatable {
    var progress: CGFloat
    var drag: CGFloat
    let geometry: ExpansionGeometry
    let url: URL?
    let from: CGRect?
    let fromRadius: CGFloat
    let to: CGRect?
    let toRadius: CGFloat
    let toShadow: ArtworkShadow
    let isVisible: Bool

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(progress, drag) }
        set { progress = newValue.first; drag = newValue.second }
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .topLeading) {
            if isVisible, let from, from.width > 0 {
                let p = min(max(progress, 0), 1)
                // The player's cover may be laid out a frame later than the
                // first one: the thumbnail stays put meanwhile.
                let target = to.map { geometry.placed($0, drag: drag) } ?? from
                let rect = from.interpolated(to: target, p)
                let size = to?.size ?? from.size
                let scaleX = size.width > 0 ? rect.width / size.width : 1
                let scaleY = size.height > 0 ? rect.height / size.height : 1
                let dragScale = geometry.dragScale(drag)
                let radius = fromRadius + (toRadius * dragScale - fromRadius) * p
                // None under the thumbnail, the player cover's as it lands.
                let shadow = toShadow.scaled(by: dragScale * p)
                FlyingArtwork(url: url, thumbnailSide: from.width, side: size.width)
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: radius / max(scaleX, 0.01), style: .continuous))
                    .scaleEffect(x: scaleX, y: scaleY)
                    .shadow(color: .black.opacity(shadow.opacity * Double(p)), radius: shadow.radius, y: shadow.y)
                    .position(x: rect.midX - geometry.stage.minX, y: rect.midY - geometry.stage.minY)
            }
        }
    }
}

/// The thumbnail's image (in the cache: the mini player shows it) under the
/// large one, so the cover never flashes grey while the large one loads.
private struct FlyingArtwork: View {
    let url: URL?
    let thumbnailSide: CGFloat
    let side: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            Mono.secondary
            CachedImage(url: url, size: ArtworkSizing.bucket(for: thumbnailSide * displayScale), fade: 0) { Color.clear }
            CachedImage(url: url, size: ArtworkSizing.bucket(for: side * displayScale), fade: 0.2) { Color.clear }
        }
        .clipped()
    }
}

// MARK: - Frame probe

/// Reads a view's frame in window coordinates. `GeometryProxy`'s global
/// frame cannot be trusted in the tab bar's accessory: a hosting controller
/// of its own, whose `.global` may be its own space.
struct ExpansionProbe: UIViewRepresentable {
    let expansion: PlayerExpansion
    let slot: PlayerExpansion.Slot
    /// nil: a capsule (half the height).
    var cornerRadius: CGFloat?

    func makeUIView(context: Context) -> ExpansionProbeView {
        let view = ExpansionProbeView()
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: ExpansionProbeView, context: Context) {
        view.expansion = expansion
        view.slot = slot
        view.cornerRadius = cornerRadius
    }
}

final class ExpansionProbeView: UIView {
    weak var expansion: PlayerExpansion?
    var slot: PlayerExpansion.Slot = .mini
    var cornerRadius: CGFloat?
    /// When it last came on screen.
    fileprivate var stamp = 0
    private var reportPending = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    fileprivate var isOnScreen: Bool {
        guard let window, !bounds.isEmpty else { return false }
        return convert(bounds, to: nil).intersects(window.bounds)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        expansion?.attach(self)
        scheduleReport()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scheduleReport()
    }

    /// After the layout pass: no observed state changes in the middle of it.
    private func scheduleReport() {
        guard !reportPending else { return }
        reportPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.reportPending = false
            self.expansion?.probeDidLayout(self)
        }
    }
}

// MARK: - Mini player

extension View {
    /// The mini player's glass, which the full player grows out of. `nil`
    /// corner radius: a capsule.
    func expansionMiniSurface(_ expansion: PlayerExpansion?, cornerRadius: CGFloat? = nil) -> some View {
        background {
            if let expansion {
                ExpansionProbe(expansion: expansion, slot: .mini, cornerRadius: cornerRadius)
                    .allowsHitTesting(false)
            }
        }
    }

    /// The mini player's cover: where the flying cover leaves from and lands.
    func expansionMiniArtwork(_ expansion: PlayerExpansion?, cornerRadius: CGFloat) -> some View {
        modifier(MiniArtworkModifier(expansion: expansion, cornerRadius: cornerRadius))
    }

    /// The mini player's titles and buttons, which give way to the card.
    func expansionMiniContent(_ expansion: PlayerExpansion?) -> some View {
        modifier(MiniContentModifier(expansion: expansion))
    }

    /// A swipe up on the mini player opens the full player, as a tap does.
    func expansionSwipeUp(_ expansion: PlayerExpansion?) -> some View {
        modifier(MiniSwipeUpModifier(expansion: expansion))
    }
}

private extension PlayerExpansion {
    /// Reduce Motion: out at once, back as the player has nearly faded.
    var miniContentAnimation: Animation {
        .easeOut(duration: 0.15).delay(isExpanded ? 0 : 0.1)
    }
}

private struct MiniContentModifier: ViewModifier {
    let expansion: PlayerExpansion?

    func body(content: Content) -> some View {
        if let expansion {
            content
                // Swapped with the card's copy in the same frame: no fade.
                // Closing, all but transparent rather than gone: play / pause
                // and next answer at once (and VoiceOver finds them), under
                // the copy that shows them.
                .opacity(expansion.hidesMiniContent ? (expansion.isExpanded ? 0 : 0.001) : 1)
                .animation(expansion.reducesMotion ? expansion.miniContentAnimation : nil, value: expansion.hidesMiniContent)
        } else {
            content
        }
    }
}

private struct MiniArtworkModifier: ViewModifier {
    let expansion: PlayerExpansion?
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if let expansion {
            content
                // Swapped with the flying cover in the same frame: no fade.
                .opacity(expansion.hidesMiniArtwork ? 0 : 1)
                .animation(expansion.reducesMotion ? expansion.miniContentAnimation : nil, value: expansion.hidesMiniArtwork)
                .background {
                    ExpansionProbe(expansion: expansion, slot: .miniArtwork, cornerRadius: cornerRadius)
                        .allowsHitTesting(false)
                }
        } else {
            content
        }
    }
}

private struct MiniSwipeUpModifier: ViewModifier {
    let expansion: PlayerExpansion?

    func body(content: Content) -> some View {
        if let expansion {
            // Above the play / pause and next buttons: once it moves, the drag
            // wins and cancels them, so a flick up only opens. A tap never
            // reaches the distance and still goes to the buttons.
            content.highPriorityGesture(
                DragGesture(minimumDistance: 12)
                    .onEnded { value in
                        let up = -value.translation.height
                        guard up > abs(value.translation.width) else { return }
                        if up > 30 || -value.predictedEndTranslation.height > 90 { expansion.open() }
                    }
            )
        } else {
            content
        }
    }
}

// MARK: - Full player

/// A cover of the full player (the large one, the lyrics' and queue's
/// thumbnail): reports where it is drawn, and hides while the flying cover
/// stands in for it. `scale`: its `scaleEffect` (smaller while paused);
/// `shadow`: the one drawn under it, before that scale.
struct PlayerArtworkSlot: ViewModifier {
    @Environment(PlayerExpansion.self) private var expansion: PlayerExpansion?
    let cornerRadius: CGFloat
    let scale: CGFloat
    let shadow: ArtworkShadow

    func body(content: Content) -> some View {
        if let expansion {
            content
                .opacity(expansion.isTransitioning ? 0 : 1)
                .background {
                    GeometryReader { geo in
                        let visual = geo.frame(in: .named(PlayerExpansion.space)).scaled(by: scale)
                        Color.clear.onChange(of: visual, initial: true) { _, visual in
                            expansion.reportFullArtwork(visual, cornerRadius: cornerRadius * scale,
                                                        shadow: shadow.scaled(by: scale))
                        }
                    }
                }
        } else {
            content
        }
    }
}

/// Pulling the player down closes it: from the top bar, the cover, or the
/// lyrics' and queue's header. Not on the sliders, the lyrics or the queue,
/// which scroll and drag on their own.
struct PlayerDismissDrag: ViewModifier {
    @Environment(PlayerExpansion.self) private var expansion: PlayerExpansion?
    @GestureState private var isDragging = false
    /// Decided on the first move: a sideways drag is left alone.
    @State private var isVertical: Bool?

    func body(content: Content) -> some View {
        if let expansion {
            content
                .contentShape(Rectangle())
                .gesture(
                    // Global: the view moves with the finger.
                    DragGesture(minimumDistance: 10, coordinateSpace: .global)
                        .updating($isDragging) { _, state, _ in state = true }
                        .onChanged { value in
                            if isVertical == nil {
                                isVertical = abs(value.translation.height) > abs(value.translation.width)
                            }
                            guard isVertical == true else { return }
                            expansion.dragChanged(value.translation.height)
                        }
                        .onEnded { value in
                            defer { isVertical = nil }
                            guard isVertical == true else { return }
                            expansion.dragEnded(translation: value.translation.height,
                                                predicted: value.predictedEndTranslation.height,
                                                velocity: value.velocity.height)
                        }
                )
                .onChange(of: isDragging) { _, dragging in
                    guard !dragging else { return }
                    isVertical = nil
                    expansion.dragCancelled()
                }
        } else {
            content
        }
    }
}
#endif
