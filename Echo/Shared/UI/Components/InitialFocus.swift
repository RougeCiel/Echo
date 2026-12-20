import SwiftUI

#if os(tvOS)
/// Takes the focus once, when the view first shows (tvOS). A pushed page
/// otherwise starts on whatever focusable view comes first (an artist link
/// above Lire), or, when its content loads after the push, stays on the tab
/// bar. Once only: back from a page opened here, the focus stays where it was.
private struct InitialFocus: ViewModifier {
    var isEnabled: Bool
    @FocusState private var focused: Bool
    @State private var done = false

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .onAppear {
                guard isEnabled, !done else { return }
                done = true
                // After the push has placed its own focus.
                DispatchQueue.main.async { focused = true }
            }
    }
}
#endif

extension View {
    /// The page's main action, focused when the page opens (tvOS; nothing
    /// elsewhere). `isEnabled` false: another view takes it.
    func initialFocus(_ isEnabled: Bool = true) -> some View {
        #if os(tvOS)
        modifier(InitialFocus(isEnabled: isEnabled))
        #else
        self
        #endif
    }
}
