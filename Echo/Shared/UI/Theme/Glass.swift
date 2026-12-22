// Glass.swift — Liquid Glass with fallbacks, adapted from PopcornTimeTV's
// GlassKit (PopcornTime/UI/Shared SwiftUI/Glass/GlassKit.swift).
//
// iOS / macOS / tvOS 26+: real Liquid Glass (glassEffect, .glass button
// style). Before: a thin material over the web's card colour with a hairline
// border, like the web's floating bar (card 85 %, backdrop blur, 1 px border).
// No `.bar` material (not on tvOS) and no GlassEffectContainer (on tvOS it logs
// "glassEffect() tried to update multiple times per frame" when the focus
// moves between its children; see GlassKit).
//
// The primary button stays solid white with black type on every OS:
// that is the web app's identity (.btn-primary), glass is for the chrome
// (player bar, secondary buttons, pills).
import SwiftUI

// MARK: - Surfaces

private struct GlassSurfaceModifier<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, tvOS 26.0, *) {
            #if os(iOS)
            content.glassEffect(interactive ? Glass.regular.interactive() : Glass.regular, in: shape)
            #else
            content.glassEffect(.regular, in: shape)
            #endif
        } else {
            content
                .background {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(Mono.card.opacity(0.7))
                }
                .overlay { shape.stroke(Mono.border, lineWidth: 1) }
        }
    }
}

extension View {
    /// A glass surface (regular Liquid Glass on OS 26+, a material before).
    func glassSurface<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        modifier(GlassSurfaceModifier(shape: shape, interactive: interactive))
    }

    /// Rounded-rectangle glass panel.
    func glassPanel(cornerRadius: CGFloat = Mono.radiusLarge, interactive: Bool = false) -> some View {
        glassSurface(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), interactive: interactive)
    }

    /// Secondary action (.btn-secondary): system glass button on OS 26+,
    /// a grey capsule before (.bordered on tvOS, whose focus it draws) and
    /// on the Mac, where the system's glass button took the app's white tint
    /// and passed for the primary one.
    func monoSecondaryButtonStyle() -> some View {
        modifier(SecondaryButtonStyleModifier())
    }

    /// The « … » menu of an action row: the secondary look without the menu's
    /// chevron. Its label is `MonoMoreLabel`, which finds the row's height by
    /// itself: `FillingGlassStyle` wraps a button, and would not open a menu.
    @ViewBuilder
    func monoMoreMenuStyle() -> some View {
        #if os(tvOS)
        monoSecondaryButtonStyle()
        #elseif os(macOS)
        // Menus take the width offered on the Mac: this one keeps its label's.
        monoSecondaryButtonStyle()
            .environment(\.monoPillsFillHeight, false)
            .fixedSize(horizontal: true, vertical: false)
        #else
        monoSecondaryButtonStyle()
            .environment(\.monoPillsFillHeight, false)
        #endif
    }

    /// A row of action buttons (« Lire », « Aléatoire »…): the secondary
    /// buttons as tall as the primary one. Nothing on Apple TV, whose buttons
    /// already share a height.
    @ViewBuilder
    func monoActionRow() -> some View {
        #if os(tvOS)
        self
        #else
        fixedSize(horizontal: false, vertical: true)
            .environment(\.monoPillsFillHeight, true)
        #endif
    }

    /// The name of an icon-only button: for VoiceOver, and as a tooltip on the
    /// Mac (elsewhere a tooltip is a hint, and VoiceOver would say it twice).
    @ViewBuilder
    func monoIconLabel(_ text: String) -> some View {
        #if os(macOS)
        accessibilityLabel(text).help(text)
        #else
        accessibilityLabel(text)
        #endif
    }
}

/// Symbols whose shape follows the system's look.
enum MonoSymbol {
    /// The « … » of a toolbar menu: bare where the bar draws a glass circle
    /// around it (OS 26), circled before.
    static var more: String {
        #if os(tvOS)
        return "ellipsis.circle"
        #else
        if #available(iOS 26.0, macOS 26.0, *) { return "ellipsis" }
        return "ellipsis.circle"
        #endif
    }
}

/// The label of an action row's « … » menu (see `monoMoreMenuStyle`): as tall
/// as « Lire » beside it, at any text size.
struct MonoMoreLabel: View {
    var body: some View {
        #if os(tvOS)
        Image(systemName: "ellipsis").frame(minWidth: 20 * Metrics.scale, minHeight: 22 * Metrics.scale)
        #else
        ZStack {
            // The primary button's own label, unseen: it gives the height.
            Label { Text(verbatim: " ") } icon: { Image(systemName: "play.fill") }
                .labelStyle(.titleAndIcon)
                .font(MonoFont.body.weight(.semibold))
                .lineLimit(1)
                .fixedSize()
                .frame(width: 1)
                .padding(.vertical, Self.extraHeight / 2)
                .hidden()
                .accessibilityHidden(true)
            Image(systemName: "ellipsis")
        }
        .frame(minWidth: 20, maxHeight: .infinity)
        #endif
    }

    #if !os(tvOS)
    /// What the secondary style's own vertical margins lack of the primary's
    /// (22 pt in all): 14 in the system's glass button, 18 in the grey
    /// capsule, the same 22 in the Mac's.
    private static var extraHeight: CGFloat {
        #if os(macOS)
        return 0
        #else
        if #available(iOS 26.0, *) { return 8 }
        return 4
        #endif
    }
    #endif
}

private struct SecondaryButtonStyleModifier: ViewModifier {
    @Environment(\.monoPillsFillHeight) private var fills

    func body(content: Content) -> some View {
        #if os(macOS)
        // The menu styles reach the Menus only: they take the same capsule,
        // without the chevron.
        content
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(MonoSecondaryFallbackStyle(fills: fills))
        #else
        if #available(iOS 26.0, tvOS 26.0, *) {
            #if os(tvOS)
            content.buttonStyle(.glass)
            #else
            if fills { content.buttonStyle(FillingGlassStyle()) } else { content.buttonStyle(.glass) }
            #endif
        } else {
            #if os(tvOS)
            content.buttonStyle(.bordered)
            #else
            content.buttonStyle(MonoSecondaryFallbackStyle(fills: fills))
            #endif
        }
        #endif
    }
}

private struct MonoPillsFillHeightKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Secondary buttons as tall as the row's tallest pill: set on a row
    /// sized with `.fixedSize(horizontal: false, vertical: true)`.
    var monoPillsFillHeight: Bool {
        get { self[MonoPillsFillHeightKey.self] }
        set { self[MonoPillsFillHeightKey.self] = newValue }
    }
}

#if os(iOS)
/// The system glass button, its label stretched to the height offered.
@available(iOS 26.0, *)
private struct FillingGlassStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label.frame(maxHeight: .infinity)
        }
        .buttonStyle(.glass)
    }
}

#endif

#if !os(tvOS)
private struct MonoSecondaryFallbackStyle: ButtonStyle {
    var fills = false

    func makeBody(configuration: Configuration) -> some View {
        SecondaryBody(configuration: configuration, fills: fills)
    }

    private struct SecondaryBody: View {
        let configuration: ButtonStyleConfiguration
        let fills: Bool
        @Environment(\.isEnabled) private var isEnabled

        #if os(macOS)
        // As tall as « Lire »; narrower, for an album's row of icons to fit
        // the smallest window.
        private static let horizontal: CGFloat = 12
        private static let vertical: CGFloat = 11
        #else
        private static let horizontal: CGFloat = 16
        private static let vertical: CGFloat = 9
        #endif

        var body: some View {
            configuration.label
                .frame(maxHeight: fills ? .infinity : nil)
                .font(.body.weight(.semibold))
                .padding(.horizontal, Self.horizontal)
                .padding(.vertical, Self.vertical)
                .foregroundStyle(Mono.foreground)
                .background(Capsule().fill(configuration.isPressed ? Mono.border : Mono.secondary))
                .overlay(Capsule().stroke(Mono.border, lineWidth: 1))
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.5)
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}
#endif

// MARK: - Focus / hover state handed to labels

private struct MonoHighlightedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// true while a row or card is focused (tvOS) — its label switches to
    /// dark text on the white focus fill.
    var monoFocused: Bool {
        get { self[MonoHighlightedKey.self] }
        set { self[MonoHighlightedKey.self] = newValue }
    }
}

// MARK: - Primary button (.btn-primary)

/// Solid white capsule, black semibold label. Pressed: 0.96. tvOS: lifts
/// and casts a shadow when focused, and is a light grey plate with white type
/// at rest, so that the focus is never mistaken for it.
struct MonoPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PrimaryBody(configuration: configuration)
    }

    private struct PrimaryBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            #if os(tvOS)
            let lit = isFocused
            #else
            let lit = true
            #endif
            configuration.label
                .font(MonoFont.body.weight(.semibold))
                .padding(.horizontal, 22 * Metrics.scale)
                .padding(.vertical, 11 * Metrics.scale)
                .foregroundStyle(lit ? Mono.primaryForeground : Mono.foreground)
                .background(Capsule().fill(lit ? Mono.foreground : Mono.foreground.opacity(0.28)))
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.5)
                .scaleEffect(configuration.isPressed ? 0.96 : (isFocused ? 1.08 : 1))
                .shadow(color: .black.opacity(isFocused ? 0.5 : 0), radius: 20, y: 10)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isFocused)
        }
    }
}

// MARK: - Track rows (.track-item)

/// Rows: transparent at rest, --secondary on hover / press (Mac, iPad
/// pointer), a white fill with dark text when focused (tvOS).
struct MonoRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        RowBody(configuration: configuration)
    }

    private struct RowBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var isFocused
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Mono.radiusSmall, style: .continuous)
            configuration.label
                .environment(\.monoFocused, isFocused)
                .background {
                    if isFocused {
                        shape.fill(Mono.foreground)
                    } else if configuration.isPressed || hovering {
                        shape.fill(Mono.secondary)
                    }
                }
                .contentShape(shape)
                .scaleEffect(isFocused ? 1.02 : (configuration.isPressed ? 0.99 : 1))
                .shadow(color: .black.opacity(isFocused ? 0.4 : 0), radius: 16, y: 8)
                .animation(.easeOut(duration: 0.15), value: isFocused)
                #if !os(tvOS)
                .onHover { hovering = $0 }
                #endif
        }
    }
}

// MARK: - Cards (.card)

/// Release / artist / set cards: bare, like Apple Music's (see
/// `MonoTileButtonStyle`). The web's grey plate is gone: covers carry the page.
struct MonoCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MonoTileButtonStyle().makeBody(configuration: configuration)
    }
}

// MARK: - Round icon buttons (player transport)

/// Borderless round icon button (.fullscreen-buttons button): muted white
/// glyph, brighter with a faint fill on hover / press / focus.
struct MonoIconButtonStyle: ButtonStyle {
    var diameter: CGFloat = 40 * Metrics.scale

    func makeBody(configuration: Configuration) -> some View {
        IconBody(configuration: configuration, diameter: diameter)
    }

    private struct IconBody: View {
        let configuration: ButtonStyleConfiguration
        let diameter: CGFloat
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(isFocused ? Mono.primaryForeground : Color.white.opacity(hovering || configuration.isPressed ? 0.95 : 0.75))
                .frame(width: diameter, height: diameter)
                .background {
                    Circle().fill(isFocused ? Mono.foreground : Color.white.opacity(hovering || configuration.isPressed ? 0.08 : 0))
                }
                .contentShape(Circle())
                .opacity(isEnabled ? 1 : 0.35)
                .scaleEffect(configuration.isPressed ? 0.94 : (isFocused || hovering ? 1.06 : 1))
                .animation(.easeOut(duration: 0.15), value: isFocused || hovering)
                #if !os(tvOS)
                .onHover { hovering = $0 }
                #endif
        }
    }
}

/// The big white play / pause disc (#fs-play-pause-btn).
struct MonoPlayDiscButtonStyle: ButtonStyle {
    var diameter: CGFloat = 60 * Metrics.scale

    func makeBody(configuration: Configuration) -> some View {
        DiscBody(configuration: configuration, diameter: diameter)
    }

    private struct DiscBody: View {
        let configuration: ButtonStyleConfiguration
        let diameter: CGFloat
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .foregroundStyle(Mono.primaryForeground)
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(Mono.foreground))
                .overlay(Circle().stroke(Color.white.opacity(isFocused ? 0.9 : 0), lineWidth: 4).padding(-8))
                .contentShape(Circle())
                .opacity(isEnabled ? 1 : 0.6)
                .scaleEffect(configuration.isPressed ? 0.95 : (isFocused ? 1.1 : 1))
                .shadow(color: .black.opacity(0.25), radius: 14, y: 8)
                .animation(.easeOut(duration: 0.15), value: isFocused)
        }
    }
}

// MARK: - Pills (.search-tab)

/// Filter pill: white with black text when selected, glass otherwise.
struct MonoPillButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, selected: selected)
    }

    private struct PillBody: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        @Environment(\.isFocused) private var isFocused
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            #if os(tvOS)
            // On Apple TV the white fill (and a ring) is the focus: a choice
            // made is a grey fill instead, so a chosen pill and the focused
            // one never look alike.
            let filled = isFocused
            #else
            let filled = selected || isFocused
            #endif
            configuration.label
                .font(MonoFont.secondary.weight(.semibold))
                .padding(.horizontal, 16 * Metrics.scale)
                .padding(.vertical, 8 * Metrics.scale)
                .foregroundStyle(filled ? Mono.primaryForeground : Mono.foreground)
                .background {
                    // The glass never changes with the focus or the
                    // selection: the white fill fades in over it.
                    ZStack {
                        Color.clear.glassSurface(Capsule())
                        #if os(tvOS)
                        Capsule().fill(Mono.foreground.opacity(0.32)).opacity(selected ? 1 : 0)
                        #endif
                        Capsule().fill(Mono.foreground).opacity(filled ? 1 : 0)
                    }
                }
                .contentShape(Capsule())
                // A choice out of reach (« Style » once 3 are picked) says so.
                .opacity(isEnabled ? 1 : 0.4)
                .scaleEffect(configuration.isPressed ? 0.96 : (isFocused ? 1.08 : 1))
                #if os(tvOS)
                .shadow(color: .black.opacity(isFocused ? 0.4 : 0), radius: 14, y: 8)
                #endif
                .animation(.easeOut(duration: 0.15), value: filled)
                .animation(.easeOut(duration: 0.15), value: selected)
        }
    }
}

// MARK: - Text links (artist / album names)

/// A name that opens a page: plain text at rest; on tvOS a white plate when
/// focused, the text turning dark (see `monoLinkForeground`).
struct MonoTextLinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        #if os(tvOS)
        FocusBody(configuration: configuration)
        #else
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
        #endif
    }

    #if os(tvOS)
    private struct FocusBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .environment(\.monoFocused, isFocused)
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
                .background { Capsule().fill(isFocused ? Mono.foreground : .clear) }
                .padding(.horizontal, -14)
                .scaleEffect(isFocused ? 1.04 : 1, anchor: .leading)
                .shadow(color: .black.opacity(isFocused ? 0.4 : 0), radius: 16, y: 8)
                .animation(.easeOut(duration: 0.15), value: isFocused)
        }
    }
    #endif
}

private struct LinkForeground: ViewModifier {
    let color: Color
    var focusedColor = Mono.primaryForeground
    @Environment(\.monoFocused) private var focused

    func body(content: Content) -> some View {
        content.foregroundStyle(focused ? focusedColor : color)
    }
}

extension View {
    /// `color` at rest, dark on a focused white plate (tvOS).
    func monoLinkForeground(_ color: Color) -> some View {
        modifier(LinkForeground(color: color))
    }

    /// A row's secondary text: muted grey at rest, a dimmed dark on a focused
    /// white plate (tvOS), as `TrackRow`'s.
    func monoMutedLinkForeground() -> some View {
        modifier(LinkForeground(color: Mono.mutedForeground, focusedColor: Mono.primaryForeground.opacity(0.7)))
    }
}

// MARK: - Switches

#if !os(tvOS)
/// Switches in the system green. The app's tint is white: a switch turned on
/// was a white track under a white knob, and its state could barely be told
/// at a glance.
struct MonoSwitchToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration)
            .toggleStyle(.switch)
            .tint(.green)
    }
}
#endif

// MARK: - Title revealed on scroll

/// The page's name in the navigation bar only once its header, which shows
/// it in large type, has scrolled away (Apple Music's album and artist pages).
/// iOS 18 and later; the title stays in the bar before, and on the Mac. On the
/// iPad the bar keeps its title and only shows or hides it (`BarTitle`). None
/// on Apple TV: its bar draws the title big and faded over the page, which
/// scrolls under it, and the header already shows the name.
struct ScrollRevealedTitle: ViewModifier {
    let title: String
    /// How far the page scrolls before the title shows: the header's height.
    var after: CGFloat = 280
    /// A photo runs up under the bar: nothing of the system's over it.
    var overPhoto = false
    @State private var revealed = false

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *) {
            content
                .onScrollGeometryChange(for: Bool.self) { geo in
                    geo.contentOffset.y + geo.contentInsets.top > after
                } action: { _, isPast in
                    withAnimation(.easeInOut(duration: 0.2)) { revealed = isPast }
                }
                .modifier(BarTitle(title: title, revealed: revealed, overPhoto: overPhoto))
        } else {
            content.navigationTitle(title)
        }
        #elseif os(tvOS)
        content
        #else
        content.navigationTitle(title)
        #endif
    }

    #if os(iOS)
    /// On the iPad the title takes a second row of the bar, under the tabs:
    /// given only once revealed, it changed the bar's height mid-scroll, and
    /// a page reaching under the bar was then drawn away from where it takes
    /// touches. There the title is always set, and fades in.
    private struct BarTitle: ViewModifier {
        let title: String
        let revealed: Bool
        let overPhoto: Bool

        func body(content: Content) -> some View {
            if UIDevice.current.userInterfaceIdiom == .pad {
                content
                    .navigationTitle(title)
                    .toolbar {
                        ToolbarItem(placement: .principal) {
                            Text(title)
                                .font(.headline)
                                .lineLimit(1)
                                .opacity(revealed ? 1 : 0)
                                .accessibilityHidden(!revealed)
                        }
                    }
                    .modifier(RevealedTitleEdge(revealed: revealed, overPhoto: overPhoto))
            } else {
                content.navigationTitle(revealed ? title : "")
            }
        }
    }

    /// iPadOS 26: a clean edge under the title once it shows, or it floats
    /// over the covers. None before: it would lay a band over the header.
    private struct RevealedTitleEdge: ViewModifier {
        let revealed: Bool
        let overPhoto: Bool

        func body(content: Content) -> some View {
            if #available(iOS 26.0, *) {
                // nil leaves a page's own choice (`settingsTitleEdge`) alone.
                content
                    .scrollEdgeEffectStyle(revealed ? .hard : nil, for: .top)
                    .scrollEdgeEffectHidden(overPhoto && !revealed, for: .top)
            } else {
                content
            }
        }
    }
    #endif
}

#if os(iOS)
private struct SectionTitleDisplay: ViewModifier {
    @Environment(\.verticalSizeClass) private var height

    func body(content: Content) -> some View {
        content.toolbarTitleDisplayMode(
            UIDevice.current.userInterfaceIdiom == .pad ? .inline : height == .compact ? .automatic : .inlineLarge)
    }
}

/// The tabs are at the top of the page: iPad from iPadOS 18, at full width.
@MainActor
func tabsAtTop(_ sizeClass: UserInterfaceSizeClass?) -> Bool {
    if #available(iOS 18.0, *) { return sizeClass == .regular && UIDevice.current.userInterfaceIdiom == .pad }
    return false
}
#endif

extension View {
    /// The small title on iPad for a pushed page: with the tabs at the top,
    /// the large one opens and comes back folded, over an empty band. The
    /// system's own choice on iPhone.
    @ViewBuilder
    func inlineTitleOnPad() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(UIDevice.current.userInterfaceIdiom == .pad ? .inline : .automatic)
        #else
        self
        #endif
    }

    /// A tab's own title. On iPhone, large and on the row of the bar's
    /// buttons, as in Apple Music: under them it left an empty band below the
    /// Dynamic Island. On iPad, small (`inlineTitleOnPad`), and in landscape
    /// the system's: the large one stood left of the page's content.
    @ViewBuilder
    func sectionTitleDisplay() -> some View {
        #if os(iOS)
        modifier(SectionTitleDisplay())
        #else
        self
        #endif
    }

    /// The page's title in the navigation bar, except on Apple TV, whose bar
    /// draws it big and faded over the content (the page shows its own).
    @ViewBuilder
    func monoNavigationTitle(_ title: String) -> some View {
        #if os(tvOS)
        self
        #else
        navigationTitle(title)
        #endif
    }
}

// MARK: - Small actions beside a title

private struct InlineActionStyleModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(tvOS)
        // A bare text shows no focus on Apple TV: the secondary button,
        // whose focus colours its label.
        content.monoSecondaryButtonStyle()
        #else
        content.buttonStyle(.plain).foregroundStyle(Mono.mutedForeground)
        #endif
    }
}

extension View {
    /// The muted label of a small text action, set before
    /// `monoSecondaryButtonStyle()`: none on Apple TV, whose secondary button
    /// colours the label itself (a grey of its own stays grey on the light
    /// focused plate).
    @ViewBuilder
    func monoMutedActionLabel() -> some View {
        #if os(tvOS)
        self
        #else
        foregroundStyle(Mono.mutedForeground)
        #endif
    }

    /// « Tout afficher », « Plus de styles »…: muted text on iOS and the Mac,
    /// the secondary button on Apple TV. The label sets no colour of its own.
    func monoInlineActionStyle() -> some View {
        modifier(InlineActionStyleModifier())
    }
}

// MARK: - Blocks to read (tvOS)

#if os(tvOS)
/// A block with nothing to press (charts, bars, an introduction) that the
/// remote can still reach: a ScrollView only scrolls as the focus moves, so
/// what sits above the first button or below the last is never shown
/// otherwise. A white ring marks it while focused.
private struct ReadableBlock: ViewModifier {
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Mono.radiusLarge, style: .continuous)
        content
            .padding(20)
            .background(shape.fill(Mono.foreground.opacity(focused ? 0.06 : 0)))
            .overlay(shape.strokeBorder(Mono.foreground, lineWidth: 4).opacity(focused ? 1 : 0))
            .padding(-20)
            .focusable()
            .focused($focused)
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}
#endif

extension View {
    /// tvOS: reachable with the remote, so the page scrolls to it (see
    /// `ReadableBlock`). Nothing elsewhere.
    @ViewBuilder
    func monoReadableBlock() -> some View {
        #if os(tvOS)
        modifier(ReadableBlock())
        #else
        self
        #endif
    }
}

/// On Apple TV, a page's title at the top of its content (the bar's title
/// would float, faded, over the page). Nothing elsewhere: the bar shows it.
struct TVPageTitle: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        #if os(tvOS)
        Text(title)
            .font(MonoFont.pageTitle)
            .foregroundStyle(Mono.foreground)
            .lineLimit(1)
            .padding(.horizontal, Metrics.pagePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        #endif
    }
}
