// Theme.swift — the web app's "monochrome" theme (styles.css,
// :root[data-theme='monochrome']) as SwiftUI values: near-black background,
// off-white foreground and highlight, grey cards and borders.
import SwiftUI

enum Mono {
    // MARK: Colors (styles.css, data-theme='monochrome')

    /// --background #0a0a0a
    static let background = Color(white: 0x0a / 255)
    /// --foreground #f5f5f5
    static let foreground = Color(white: 0xf5 / 255)
    /// --card #141414
    static let card = Color(white: 0x14 / 255)
    /// --secondary / --muted / --input #1f1f1f (hover, secondary buttons, placeholders)
    static let secondary = Color(white: 0x1f / 255)
    /// --muted-foreground #a0a0a0 (artists, metadata, durations)
    static let mutedForeground = Color(white: 0xa0 / 255)
    /// --border #2a2a2a
    static let border = Color(white: 0x2a / 255)
    /// --highlight: the playing track, focus rings, progress.
    static let highlight = foreground
    /// --primary-foreground: text on a primary (white) button.
    static let primaryForeground = background
    /// --color-warning #f59e0b
    static let warning = Color(red: 0xf5 / 255, green: 0x9e / 255, blue: 0x0b / 255)

    // MARK: Radii (--radius-sm / -md / -lg)

    static let radiusSmall: CGFloat = Metrics.scale * 4
    static let radius: CGFloat = Metrics.scale * 8
    static let radiusLarge: CGFloat = Metrics.scale * 12
}

/// Sizes per platform: the web's desktop values on Mac and iPad, a little
/// tighter on iPhone, the 10-foot sizes on Apple TV.
enum Metrics {
    #if os(tvOS)
    static let scale: CGFloat = 2
    static let pagePadding: CGFloat = 80
    static let cardWidth: CGFloat = 290
    static let artistCardWidth: CGFloat = 260
    static let headerArtwork: CGFloat = 400
    static let rowArtwork: CGFloat = 64
    static let numberColumn: CGFloat = 60
    static let sectionSpacing: CGFloat = 60
    #elseif os(macOS)
    static let scale: CGFloat = 1
    static let pagePadding: CGFloat = 32
    static let cardWidth: CGFloat = 180
    static let artistCardWidth: CGFloat = 180
    static let headerArtwork: CGFloat = 220
    static let rowArtwork: CGFloat = 40
    static let numberColumn: CGFloat = 32
    static let sectionSpacing: CGFloat = 36
    #else
    static let scale: CGFloat = 1
    /// The system's own margin, where the large titles start: 16 on the
    /// narrower iPhones, 20 on the Max ones and the iPad.
    static let pagePadding: CGFloat = MainActor.assumeIsolated {
        min(UIScreen.main.bounds.width, UIScreen.main.bounds.height) < 414 ? 16 : 20
    }
    static let cardWidth: CGFloat = 150
    static let artistCardWidth: CGFloat = 150
    static let headerArtwork: CGFloat = 240
    static let rowArtwork: CGFloat = 44
    static let numberColumn: CGFloat = 28
    static let sectionSpacing: CGFloat = 32
    #endif
}

/// Type scale (Inter on the web; SF here, which has the same proportions).
enum MonoFont {
    #if os(tvOS)
    static let heroTitle = Font.system(size: 76, weight: .heavy)
    static let pageTitle = Font.system(size: 52, weight: .bold)
    static let sectionTitle = Font.system(size: 38, weight: .bold)
    static let body = Font.system(size: 29, weight: .medium)
    static let secondary = Font.system(size: 25, weight: .regular)
    static let caption = Font.system(size: 22, weight: .semibold)
    static let eyebrow = Font.system(size: 22, weight: .semibold)
    #else
    /// .detail-header-info .title: 4rem / 800 on desktop.
    static let heroTitle = Font.system(.largeTitle, design: .default).weight(.heavy)
    static let pageTitle = Font.system(.largeTitle).weight(.bold)
    /// .section-title: 1.75rem / 700.
    static let sectionTitle = Font.system(.title2).weight(.bold)
    /// .track-item .title: 500.
    static let body = Font.system(.body).weight(.medium)
    /// .artist / .card-subtitle: 0.9rem, muted.
    static let secondary = Font.system(.subheadline)
    static let caption = Font.system(.caption).weight(.medium)
    /// .detail-header-info .type: 600.
    static let eyebrow = Font.system(.caption).weight(.semibold)
    #endif
}

// MARK: - Logo

/// The Echo mark: a dot and two arcs spreading to its right, each fainter than
/// the last (a sound and its echoes). Same geometry as tools/make-icons.py.
struct EchoLogo: View {
    var size: CGFloat = 16
    var color: Color = Mono.foreground

    private static let center = CGPoint(x: 0.29, y: 0.5)
    private static let dot: CGFloat = 0.115
    private static let arcs: [(radius: CGFloat, opacity: Double)] = [(0.32, 0.6), (0.52, 0.3)]
    private static let stroke: CGFloat = 0.11
    private static let halfAngle = Angle.degrees(48)

    var body: some View {
        Canvas { context, canvas in
            let s = canvas.width
            let c = CGPoint(x: Self.center.x * s, y: Self.center.y * s)
            let r = Self.dot * s
            context.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(color))
            for arc in Self.arcs {
                var path = Path()
                path.addArc(center: c, radius: arc.radius * s, startAngle: -Self.halfAngle, endAngle: Self.halfAngle, clockwise: false)
                context.stroke(path, with: .color(color.opacity(arc.opacity)),
                               style: StrokeStyle(lineWidth: Self.stroke * s, lineCap: .round))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Logo + wordmark, as in the sidebar header (.sidebar-logo).
struct EchoWordmark: View {
    var body: some View {
        HStack(spacing: 8 * Metrics.scale) {
            EchoLogo(size: 15 * Metrics.scale)
            Text(verbatim: "Echo")
                .font(.system(size: 17 * Metrics.scale, weight: .semibold))
                .foregroundStyle(Mono.foreground)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "Echo"))
    }
}

// MARK: - Formatting

enum Format {
    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "–:––" }
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// A playback position: 0:00 at the start, never dashes.
    static func position(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0.5 else { return "0:00" }
        return duration(seconds)
    }

    /// "48 min" / "1 h 12 min", for a release's total length.
    static func totalLength(_ seconds: TimeInterval) -> String? {
        guard seconds.isFinite, seconds >= 60 else { return nil }
        let minutes = Int((seconds / 60).rounded())
        return minutes >= 60 ? "\(minutes / 60) h \(String(format: "%02d", minutes % 60)) min" : "\(minutes) min"
    }

    /// French conventions whatever the region: the interface is in French,
    /// and « 8,850 casques » or « 191.5 Mo » read wrong in a French sentence.
    static let locale = Locale(identifier: "fr_FR")

    /// "8 850": a count in a sentence.
    static func number(_ value: Int) -> String { value.formatted(.number.locale(locale)) }

    /// "0 octet", "2,1 Go": the system's own formatter says "Zéro ko" for 0.
    static func bytes(_ count: Int64) -> String {
        count.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
    }

    /// A size counted in powers of 1024, as the cache's choices are: "2 Go",
    /// not "2,15 Go".
    static func binaryBytes(_ count: Int64) -> String {
        count.formatted(.byteCount(style: .memory, spellsOutZero: false).locale(locale))
    }

    static func speed(_ bytesPerSecond: Int) -> String {
        bytes(Int64(bytesPerSecond)) + "/s"
    }

    /// .detail-header-info .title, smaller for long titles (.long-title / .very-long-title).
    static func heroFont(for title: String) -> Font {
        switch title.count {
        case ..<28: return MonoFont.heroTitle
        case ..<60: return MonoFont.pageTitle
        default: return MonoFont.sectionTitle
        }
    }

    /// "4 016 titres".
    static func titles(_ count: Int) -> String { count > 1 ? "\(number(count)) titres" : "\(count) titre" }
}
