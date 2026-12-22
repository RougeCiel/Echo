import EchoKit
import SwiftUI

/// A square cover with the web's muted placeholder (--muted + a note glyph).
struct ArtworkView: View {
    let url: URL?
    var cornerRadius: CGFloat = Mono.radius
    /// Round (artist avatars, .card.artist / .detail-header-image.artist).
    var circle = false
    var placeholderSymbol = "music.note"

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle().fill(Mono.secondary)
            .overlay {
                GeometryReader { geo in
                    // Not before its size is known: no request at the wrong size.
                    if geo.size.width > 0 {
                        let size = ArtworkSizing.bucket(for: geo.size.width * displayScale)
                        // Not loaded yet at this size but at a smaller one:
                        // that one, scaled up, rather than the placeholder.
                        let lower = url.flatMap { url in
                            ImagePipeline.shared.cached(url, size: size) == nil
                                ? ImagePipeline.shared.cached(url, below: size) : nil
                        }
                        ZStack {
                            if let lower {
                                Image(decorative: lower, scale: 1).resizable().scaledToFill()
                            }
                            CachedImage(url: url, size: size) {
                                if lower == nil {
                                    Image(systemName: placeholderSymbol)
                                        .font(.system(size: max(10, geo.size.width * 0.3)))
                                        .foregroundStyle(Mono.mutedForeground.opacity(0.6))
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                }
                            }
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                    }
                }
            }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)))
        .accessibilityHidden(true)
    }
}

/// The page's blurred cover wash (#page-background): the artwork blurred
/// (50 px), darkened (brightness 0.4) and faded out towards the bottom, behind
/// the top of album, artist and player pages.
struct PageBackdrop: View {
    let url: URL?
    var height: CGFloat = 520 * Metrics.scale
    /// Set behind the page's content, with which it scrolls, and not behind
    /// the page: only the sides reach under the safe areas (the top would
    /// shift inside a scroll view).
    var inContent = false

    var body: some View {
        ZStack(alignment: .top) {
            Mono.background
            if let url {
                // Small: it is blurred anyway.
                CachedImage(url: url, size: 250, fade: 0.5) { Color.clear }
                    .frame(height: height)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .blur(radius: 60, opaque: true)
                    .brightness(-0.35)
                    .saturation(1.2)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                                 .init(color: .black.opacity(0.8), location: 0.4),
                                                 .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                .frame(height: height)
            }
        }
        .ignoresSafeArea(inContent ? .container : .all, edges: inContent ? .horizontal : .all)
        .accessibilityHidden(true)
    }
}

/// A colour washing down from the top of a page: a mix's, or that of a
/// playlist's first cover.
struct PageWash: View {
    let color: Color

    var body: some View {
        ZStack(alignment: .top) {
            Mono.background
            LinearGradient(stops: [.init(color: color.opacity(0.5), location: 0),
                                   .init(color: color.opacity(0.18), location: 0.45),
                                   .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 560 * Metrics.scale)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// .section-title, with an optional trailing action.
struct SectionHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var typeSize
    #endif

    var body: some View {
        #if os(iOS)
        // At accessibility sizes side by side, both would hyphenate.
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                titleText
                trailing
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            row
        }
        #else
        row
        #endif
    }

    private var row: some View {
        HStack(alignment: .firstTextBaseline) {
            titleText
            Spacer(minLength: 12)
            trailing
        }
    }

    private var titleText: some View {
        Text(title)
            .font(MonoFont.sectionTitle)
            .foregroundStyle(Mono.foreground)
            .accessibilityAddTraits(.isHeader)
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(_ title: String) {
        self.title = title
        self.trailing = EmptyView()
    }
}

/// A full-page message (empty search, errors): the logo, a title and a line
/// of muted text, and « Réessayer » where asking again may help.
struct MonoMessage: View {
    var symbol: String?
    let title: String
    var message: String?
    var retry: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 14 * Metrics.scale) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 34 * Metrics.scale, weight: .regular))
                    .foregroundStyle(Mono.mutedForeground)
            } else {
                EchoLogo(size: 40 * Metrics.scale)
            }
            Text(title)
                .font(MonoFont.sectionTitle)
                .foregroundStyle(Mono.foreground)
                .multilineTextAlignment(.center)
            if let message {
                Text(message)
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420 * Metrics.scale)
            }
            if let retry {
                Button("Réessayer", action: retry)
                    .monoSecondaryButtonStyle()
                    .padding(.top, 4 * Metrics.scale)
            }
        }
        .padding(Metrics.pagePadding)
        .frame(maxWidth: .infinity)
    }
}
