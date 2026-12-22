import EchoKit
import SwiftUI

/// One slide of the home page's hero: an album or a playlist of the moment.
struct HeroSlide: Identifiable, Hashable {
    enum Item: Hashable {
        case release(Release)
        case playlist(CatalogPlaylist)
    }

    let item: Item
    let eyebrow: String

    var id: String {
        switch item {
        case .release(let r): return "release-\(r.id)"
        case .playlist(let p): return "playlist-\(p.id)"
        }
    }

    var title: String {
        switch item {
        case .release(let r): return r.title
        case .playlist(let p): return p.title
        }
    }

    var subtitle: String {
        switch item {
        case .release(let r): return [r.artistLine, r.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
        case .playlist(let p): return ["Playlist", p.trackCount.map(Format.titles)].compactMap { $0 }.joined(separator: " · ")
        }
    }

    var artworkURL: URL? {
        switch item {
        case .release(let r): return r.artworkURL
        case .playlist(let p): return p.pictureURL
        }
    }
}

/// The hero: large slides scrolled sideways one at a time, which turn by
/// themselves every few seconds (not on Apple TV, where the focus moves
/// them, nor with Reduce Motion). The page dots follow and can be tapped.
struct HeroCarousel: View {
    let slides: [HeroSlide]
    /// The slide on show (its colour tints the page).
    @Binding var current: HeroSlide.ID?
    @State private var interacting = false
    /// A finger is down on a slide (a tap does not change the scroll phase).
    @State private var pressing = false
    /// On screen: a pushed page leaves the carousel alive but hidden, and
    /// it must not turn meanwhile.
    @State private var visible = false
    /// The carousel's width, page margins included (nil until measured).
    @State private var width: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    private static let interval: Duration = .seconds(7)
    private var layout: HeroLayout {
        #if os(iOS)
        HeroLayout(width: width, compactClass: sizeClass == .compact)
        #else
        HeroLayout(width: width, compactClass: false)
        #endif
    }
    private var compact: Bool { layout.tall }
    private var perPage: Int { layout.perPage }
    private var spacing: CGFloat { HeroLayout.spacing }
    private var index: Int { slides.firstIndex { $0.id == current } ?? 0 }

    var body: some View {
        VStack(spacing: 14 * Metrics.scale) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: spacing) {
                        ForEach(slides) { slide in
                            #if os(tvOS)
                            HeroSlideView(slide: slide, compact: compact, width: layout.slideWidth)
                                .containerRelativeFrame(.horizontal, count: perPage, spacing: spacing)
                            #else
                            // A finger down on a slide holds the turn: the slide
                            // under it is the one that opens.
                            HeroSlideView(slide: slide, compact: compact, width: layout.slideWidth) { pressing = $0 }
                                .containerRelativeFrame(.horizontal, count: perPage, spacing: spacing)
                            #endif
                        }
                    }
                    .scrollTargetLayout()
                    #if os(tvOS)
                    .padding(.vertical, 30)
                    #else
                    // Room for the slides' shadow, taken back around the
                    // scroll view: it was cut in a straight line.
                    .padding(.top, 12)
                    .padding(.bottom, 36)
                    #endif
                }
                #if os(macOS)
                // The page dots are enough; `showsIndicators: false` is only a
                // preference, which the Mac overrides with a mouse.
                .scrollIndicators(.never, axes: .horizontal)
                #endif
                .contentMargins(.horizontal, Metrics.pagePadding, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
                #if os(tvOS)
                .scrollPosition(id: $current)
                #else
                // The slide on show is the one at the leading edge: without an
                // anchor, the next slide of a pair counts as already in place, and
                // turning to it leaves the carousel stuck mid-scroll.
                .scrollPosition(id: $current, anchor: .leading)
                #endif
                .modifier(ScrollInteraction(interacting: $interacting))
                #if os(tvOS)
                .scrollClipDisabled()
                #else
                // New slide widths (rotation, Split View) keep the old pixel
                // offset: the carousel lines up on the slide on show again.
                .onChange(of: layout.slideWidth) { realign(proxy) }
                .onChange(of: perPage) { realign(proxy) }
                .padding(.top, -12)
                .padding(.bottom, -36)
                #endif
            }

            #if !os(tvOS)
            if slides.count > perPage {
                PageDots(count: slides.count - perPage + 1, index: min(index, slides.count - perPage)) { i in
                    withAnimation(.smooth(duration: 0.5)) { current = slides[i].id }
                }
            }
            #endif
        }
        // The layout follows the room the page gives the carousel (an iPad
        // in portrait, Split View, a Mac window), not the size class alone.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onAppear { if current == nil { current = slides.first?.id } }
        // The listener's slides (their artists' new releases, the top of their
        // genre) come in after the feed, in front: on Apple TV the carousel
        // starts over on them, unless the listener has moved on from the
        // first slide.
        #if os(tvOS)
        .onChange(of: slides.first?.id) { old, new in
            if current == nil || current == old { current = new }
        }
        .task(id: "\(current ?? "")|\(interacting)") { await advanceLater() }
        #else
        // Back from a slide's page, a scroll or a press that never ended
        // (the page was pushed meanwhile) must not hold the turn for good.
        .onAppear { interacting = false; pressing = false; visible = true }
        .onDisappear { interacting = false; pressing = false; visible = false }
        // Slides added in front move the one on show, and the carousel shows
        // again: the turn starts over, a full interval.
        .task(id: "\(current ?? "")|\(interacting || pressing)|\(slides.count)|\(visible)") { await advanceLater() }
        #endif
    }

    #if !os(tvOS)
    /// Puts the slide on show back at the leading edge, at once, after the
    /// slides changed width; a pair that grew past the last slide shows the
    /// last pair.
    private func realign(_ proxy: ScrollViewProxy) {
        guard !slides.isEmpty else { return }
        let target = slides[min(index, max(slides.count - perPage, 0))].id
        if target != current { current = target }
        // After the layout pass that gave the slides their new width.
        Task { @MainActor in
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { proxy.scrollTo(target, anchor: .leading) }
        }
    }
    #endif

    private func advanceLater() async {
        #if !os(tvOS)
        guard visible, !reduceMotion, !interacting, !pressing, slides.count > perPage else { return }
        try? await Task.sleep(for: Self.interval)
        guard !Task.isCancelled, visible else { return }
        let next = index + 1 > slides.count - perPage ? 0 : index + 1
        withAnimation(.smooth(duration: 0.8)) { current = slides[next].id }
        #endif
    }
}

/// How the hero shares its width: the iPhone's tall slide where the page is
/// narrow, one wide slide (cover and text side by side) on an iPad in
/// portrait or a half screen, two where each still has room for its title.
struct HeroLayout {
    var tall: Bool
    var perPage: Int
    /// The width of a slide, when the carousel's is known.
    var slideWidth: CGFloat?

    static var spacing: CGFloat { 12 * Metrics.scale }
    /// Below it, a wide slide's text has too little room beside its cover.
    static let minWideSlide: CGFloat = 520
    /// Two slides a page from this width each: the same smallest wide slide
    /// as alone, so an iPad mini in landscape (about 540 pt each) pairs them
    /// like an iPad Air does (about 564), with room to spare.
    static let minPairedSlide: CGFloat = 520
    /// Below this room beside the cover (narrow pairs, Split View halves),
    /// a wide slide's title takes a smaller size, so that it reads whole.
    static let minLargeTitleCaption: CGFloat = 240
    /// A wide slide's height on an iPhone in landscape (about 230 pt between
    /// the title bar and the mini player).
    static let landscapePhoneHeight: CGFloat = 200
    /// The most of a wide slide its cover takes.
    static let maxCoverShare: CGFloat = 0.42

    init(width: CGFloat?, compactClass: Bool) {
        #if os(tvOS)
        // The TV's width is known: two slides, as ever.
        tall = false
        perPage = 2
        slideWidth = nil
        #else
        guard let width, width > 0 else {
            // Not measured yet: the size class guesses.
            tall = compactClass
            perPage = compactClass ? 1 : 2
            slideWidth = nil
            return
        }
        let room = width - 2 * Metrics.pagePadding
        let paired = (room - Self.spacing) / 2
        if paired >= Self.minPairedSlide {
            tall = false
            perPage = 2
            slideWidth = paired
        } else {
            #if os(iOS)
            tall = room < Self.minWideSlide
            #else
            tall = false
            #endif
            perPage = 1
            slideWidth = room
        }
        #endif
    }
}

/// Pauses the carousel while a finger is on it (iOS 18 and later know when).
private struct ScrollInteraction: ViewModifier {
    @Binding var interacting: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, tvOS 18.0, *) {
            content.onScrollPhaseChange { _, phase in interacting = phase != .idle }
        } else {
            content
        }
    }
}

#if !os(tvOS)
/// The slides' button style, which also says when a finger is down.
private struct PressReportingStyle: ButtonStyle {
    let onPress: ((Bool) -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        MonoTileButtonStyle(focusScale: 1.04).makeBody(configuration: configuration)
            .onChange(of: configuration.isPressed) { _, pressed in onPress?(pressed) }
    }
}
#endif

/// A slide: the cover on its own colour, the type of item, its title, and a
/// play disc. Tapping the slide opens the album or the playlist.
struct HeroSlideView: View {
    let slide: HeroSlide
    let compact: Bool
    /// The slide's width, when known: the cover of a wide slide leaves its
    /// text room in it.
    var width: CGFloat? = nil
    /// Told when a finger goes down on the slide and up again.
    var onPress: ((Bool) -> Void)? = nil
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalClass
    #endif

    /// A wide slide's height: lower on an iPhone in landscape, so that the
    /// whole slide shows between the title bar and the mini player.
    private var wideHeight: CGFloat {
        #if os(iOS)
        verticalClass == .compact ? HeroLayout.landscapePhoneHeight : HomeMetrics.heroWideHeight
        #else
        HomeMetrics.heroWideHeight
        #endif
    }

    var body: some View {
        ArtworkTinted(url: slide.artworkURL) { tint in
            ZStack(alignment: .bottomTrailing) {
                link {
                    Group {
                        if compact { tall(tint) } else { wide(tint) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: HomeMetrics.heroRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: HomeMetrics.heroRadius, style: .continuous)
                            .strokeBorder(.white.opacity(0.08), lineWidth: 1)
                    }
                    .modifier(FocusRing(cornerRadius: HomeMetrics.heroRadius))
                    .shadow(color: tint.shade(0.4).opacity(0.55), radius: 22, y: 12)
                }
                #if os(tvOS)
                .buttonStyle(MonoTileButtonStyle(focusScale: 1.04))
                #else
                .buttonStyle(PressReportingStyle(onPress: onPress))
                #endif
                #if !os(tvOS)
                play
                    .padding(compact ? 18 : 22 * Metrics.scale)
                    // A neighbour peeking into the page margins (wide on an
                    // iPhone in landscape, safe area included) shows no stray
                    // play disc: it fades in as its slide comes on show.
                    .scrollTransition(axis: .horizontal) { content, phase in
                        content.opacity(1 - abs(phase.value))
                    }
                #endif
            }
        }
    }

    @ViewBuilder
    private func link<Label: View>(@ViewBuilder _ label: () -> Label) -> some View {
        switch slide.item {
        case .release(let r): NavigationLink(value: r, label: label)
        case .playlist(let p): NavigationLink(value: p, label: label)
        }
    }

    @ViewBuilder
    private var play: some View {
        switch slide.item {
        case .release(let r): PlayDiscButton(release: r)
        case .playlist(let p): PlayDiscButton(playlist: p)
        }
    }

    /// iPhone: the cover across the top, fading into its colour, the text under it.
    private func tall(_ tint: ArtworkColor) -> some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [tint.color, tint.shade(0.55)], startPoint: .top, endPoint: .bottom)
            VStack(spacing: 0) {
                ArtworkView(url: slide.artworkURL, cornerRadius: 0)
                    .scrollTransition(axis: .horizontal) { content, phase in
                        content
                            .scaleEffect(1.14)
                            .offset(x: phase.value * -34)
                    }
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                                 // Gone before the text starts:
                                                 // covers have lettering too.
                                                 .init(color: .black, location: 0.5),
                                                 .init(color: .clear, location: 0.9)],
                                         startPoint: .top, endPoint: .bottom))
                Spacer(minLength: 0)
            }
            caption(titleFont: .system(.title2, weight: .bold))
                .padding(.horizontal, 18)
                .padding(.bottom, 20)
                .padding(.trailing, 60)
        }
        .aspectRatio(0.86, contentMode: .fit)
    }

    /// Wide screens: the cover on the left, the text beside it, on the cover's
    /// colour and a blur of it.
    private func wide(_ tint: ArtworkColor) -> some View {
        let height = wideHeight
        let inset = 24 * Metrics.scale
        #if os(tvOS)
        // Two slides share the TV's width: a smaller cover leaves the title room.
        let cover = (height - 2 * inset) * 0.8
        #else
        // Never wider than the slide can give it: the title keeps the rest.
        let cover = min(height - 2 * inset, width.map { $0 * HeroLayout.maxCoverShare } ?? .infinity)
        #endif
        #if !os(tvOS)
        let trailing = 56 * Metrics.scale
        let captionRoom = width.map { $0 - 3 * inset - cover - trailing } ?? .infinity
        let titleFont = captionRoom < HeroLayout.minLargeTitleCaption
            ? Font.system(.title).weight(.bold) : MonoFont.pageTitle
        #endif
        return ZStack {
            LinearGradient(colors: [tint.color, tint.shade(0.5)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let url = slide.artworkURL {
                // In an overlay: the filled image never widens the slide.
                Color.clear.overlay {
                    CachedImage(url: url, size: 250, fade: 0.4) { Color.clear }
                        .blur(radius: 50, opaque: true)
                        .opacity(0.35)
                        .blendMode(.plusLighter)
                }
            }
            #if !os(tvOS)
            // A pale cover's blur whitens the card: darker towards the
            // bottom, where the white text sits.
            LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.35)], startPoint: .top, endPoint: .bottom)
            #endif
            HStack(alignment: .center, spacing: inset) {
                ArtworkView(url: slide.artworkURL, cornerRadius: HomeMetrics.posterRadius)
                    .frame(width: cover, height: cover)
                    .shadow(color: .black.opacity(0.45), radius: 18, y: 10)
                    .scrollTransition(axis: .horizontal) { content, phase in
                        content.offset(x: phase.value * -18)
                    }
                #if os(tvOS)
                // No play disc to leave room for; a title of section size, so
                // that it reads whole beside the cover.
                caption(titleFont: MonoFont.sectionTitle)
                    .frame(maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.bottom, 4)
                #else
                // Three lines: a long title beside the cover of a pair
                // reads whole rather than cut after two.
                caption(titleFont: titleFont, titleLines: 3)
                    .frame(maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.bottom, 4)
                    .padding(.trailing, trailing)
                #endif
                Spacer(minLength: 0)
            }
            .padding(inset)
        }
        .frame(height: height)
    }

    private func caption(titleFont: Font, titleLines: Int = 2) -> some View {
        VStack(alignment: .leading, spacing: 4 * Metrics.scale) {
            Text(slide.eyebrow.uppercased())
                .font(MonoFont.eyebrow)
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.72))
                #if !os(tvOS)
                .lineLimit(1)
                #endif
            Text(slide.title)
                .font(titleFont)
                .foregroundStyle(.white)
                .lineLimit(titleLines)
                .minimumScaleFactor(titleLines > 2 ? 0.7 : 0.8)
            Text(slide.subtitle)
                .font(MonoFont.secondary)
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(1)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// iOS-like page dots: the current one stretched into a pill.
struct PageDots: View {
    let count: Int
    let index: Int
    let select: (Int) -> Void

    var body: some View {
        HStack(spacing: 6 * Metrics.scale) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(Mono.foreground.opacity(i == index ? 0.95 : 0.28))
                    .frame(width: (i == index ? 18 : 6) * Metrics.scale, height: 6 * Metrics.scale)
                    .padding(4)
                    .contentShape(Rectangle())
                    .onTapGesture { select(i) }
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: index)
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel("À la une")
        .accessibilityValue("\(index + 1) sur \(count)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: select(min(index + 1, count - 1))
            case .decrement: select(max(index - 1, 0))
            @unknown default: break
            }
        }
    }
}
