import SwiftUI

extension View {
    /// The settings forms on iPhone and iPad. On a wide iPad window the rows
    /// and footers keep a readable width, centred, as in the system's
    /// Settings, instead of running edge to edge. On iPad the rows scrolled
    /// under the inline title end on a firm edge instead of showing through
    /// the title. Elsewhere, unchanged.
    @ViewBuilder
    func settingsFormLayout() -> some View {
        #if os(iOS)
        modifier(SettingsFormLayout())
        #elseif os(tvOS)
        // The focused row grows past the form's edge, which cut its left end.
        scrollClipDisabled()
        #else
        self
        #endif
    }

    /// iPad, iOS 26: rows scrolled up stop on a firm edge under the inline
    /// title; the soft one left them readable through it.
    @ViewBuilder
    func settingsTitleEdge() -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *), UIDevice.current.userInterfaceIdiom == .pad {
            scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct SettingsFormLayout: ViewModifier {
    /// About the iPad Settings app's column, in landscape.
    static let readableWidth: CGFloat = 720
    @State private var width: CGFloat = 0

    /// Only on a really wide window (iPad landscape, the 13-inch in
    /// portrait): a little room would only shift the rows away from the
    /// page's large title.
    private var sideRoom: CGFloat {
        let room = (width - Self.readableWidth) / 2
        return room >= 100 ? room : 0
    }

    func body(content: Content) -> some View {
        content
            // Only the rows move in: a safe-area padding would also pull the
            // scroll indicator away from the window's edge. No room keeps the
            // form's own margins (nil), as on the iPhone.
            .contentMargins(.horizontal, sideRoom > 0 ? sideRoom : nil, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .settingsTitleEdge()
    }
}
#endif
