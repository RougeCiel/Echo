import SwiftUI

/// A square cover with the web's muted placeholder (--muted + a note glyph).
struct ArtworkView: View {
    let url: URL?
    var cornerRadius: CGFloat = Mono.radius
    /// Round (artist avatars, .card.artist / .detail-header-image.artist).
    var circle = false
    var placeholderSymbol = "music.note"

    var body: some View {
        AsyncImage(url: url, transaction: Transaction(animation: .easeInOut(duration: 0.3))) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Rectangle().fill(Mono.secondary)
                    .overlay {
                        GeometryReader { geo in
                            Image(systemName: placeholderSymbol)
                                .font(.system(size: max(10, geo.size.width * 0.3)))
                                .foregroundStyle(Mono.mutedForeground.opacity(0.6))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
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

    var body: some View {
        ZStack(alignment: .top) {
            Mono.background
            if let url {
                AsyncImage(url: url, transaction: Transaction(animation: .easeInOut(duration: 0.5))) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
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
                            .transition(.opacity)
                    }
                }
                .frame(height: height)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// .section-title, with an optional trailing action.
struct SectionHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(MonoFont.sectionTitle)
                .foregroundStyle(Mono.foreground)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            trailing
        }
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(_ title: String) {
        self.title = title
        self.trailing = EmptyView()
    }
}

/// A full-page message (empty search, errors): the logo, a title and a line
/// of muted text.
struct MonoMessage: View {
    var symbol: String?
    let title: String
    var message: String?

    var body: some View {
        VStack(spacing: 14 * Metrics.scale) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 34 * Metrics.scale, weight: .regular))
                    .foregroundStyle(Mono.mutedForeground)
            } else {
                MonochromeLogo(size: 40 * Metrics.scale)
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
        }
        .padding(Metrics.pagePadding)
        .frame(maxWidth: .infinity)
    }
}
