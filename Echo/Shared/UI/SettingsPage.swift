import SwiftUI

// Settings pages on every platform: the page title, the explanation of each
// section, the choices. iPhone, iPad and Mac keep the system's form (title,
// footers, pickers); Apple TV gets a page made for the remote, as in the
// system's Settings: a side pane (symbol, title, the explanation of the
// focused row) left of the form, and no text ever left below the last row
// that can take the focus (a TV list only scrolls by moving the focus).

// MARK: - Explanations

#if os(tvOS)
/// The explanation shown by the Apple TV side pane, set by the row that takes
/// the focus. Not a focused value: that one often stayed empty after the
/// focus came back from the tab bar or a pushed page.
@Observable
private final class SettingsHelpPane {
    var text: String?
}

private struct SettingsHelpPaneKey: EnvironmentKey {
    static let defaultValue: SettingsHelpPane? = nil
}

/// Tells the page's side pane when one of the rows it modifies takes the focus.
private struct SettingsHelpRow: ViewModifier {
    let text: String
    @Environment(\.settingsHelpPane) private var pane
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .onChange(of: focused) { _, focused in
                if focused { pane?.text = text }
            }
    }
}
#endif

private struct SettingsHelpEnvironmentKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private struct SettingsSymbolKey: EnvironmentKey {
    static let defaultValue = "gearshape"
}

extension EnvironmentValues {
    /// The explanation of the section around a row (for the choice lists it pushes).
    var settingsHelp: String? {
        get { self[SettingsHelpEnvironmentKey.self] }
        set { self[SettingsHelpEnvironmentKey.self] = newValue }
    }

    /// The symbol of the page, reused by the choice lists it pushes.
    var settingsSymbol: String {
        get { self[SettingsSymbolKey.self] }
        set { self[SettingsSymbolKey.self] = newValue }
    }

    #if os(tvOS)
    fileprivate var settingsHelpPane: SettingsHelpPane? {
        get { self[SettingsHelpPaneKey.self] }
        set { self[SettingsHelpPaneKey.self] = newValue }
    }
    #endif
}

extension View {
    /// The explanation of a section's rows. On Apple TV the side pane shows
    /// it while one of them has the focus; elsewhere the footer does.
    @ViewBuilder
    func settingsHelp(_ text: String) -> some View {
        #if os(tvOS)
        modifier(SettingsHelpRow(text: text))
            .environment(\.settingsHelp, text)
        #else
        self
        #endif
    }

    /// The page's title. On iPhone, iPad and Mac, the navigation title. On
    /// Apple TV, the side pane: the big faded title of a TV navigation bar
    /// would sit over the form, which scrolls under it. `showsTitle: false`
    /// for the root page, already named by its tab.
    func settingsPage(_ title: String, symbol: String, intro: String, showsTitle: Bool = true) -> some View {
        settingsPage(title, symbol: symbol, intro: intro, showsTitle: showsTitle) { EmptyView() }
    }

    /// Same, with something kept at the bottom of the Apple TV side pane.
    @ViewBuilder
    func settingsPage<Accessory: View>(
        _ title: String, symbol: String, intro: String, showsTitle: Bool = true,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        #if os(tvOS)
        TVSettingsPage(title: title, symbol: symbol, intro: intro, showsTitle: showsTitle,
                       content: self, accessory: accessory())
        #else
        navigationTitle(title)
        #endif
    }
}

extension View {
    /// The label of a destructive row (« Vider le cache »). On Apple TV the
    /// system's red turns light pink on the white platter of the focused row,
    /// barely readable: a dark red there.
    @ViewBuilder
    func destructiveRowLabel() -> some View {
        #if os(tvOS)
        modifier(DestructiveRowLabel())
        #else
        self
        #endif
    }
}

#if os(tvOS)
private struct DestructiveRowLabel: ViewModifier {
    @Environment(\.isFocused) private var focused

    func body(content: Content) -> some View {
        content.foregroundStyle(focused ? Color(red: 0.7, green: 0.05, blue: 0.08) : Color.red)
    }
}
#endif

/// A section's explanation: its footer on iPhone, iPad and Mac. On Apple TV,
/// a footer after the last row that can take the focus can never be scrolled
/// into view: the side pane shows the text instead (`settingsHelp`).
struct SettingsFooter: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        #if os(tvOS)
        EmptyView()
        #else
        Text(text)
            .foregroundStyle(Mono.mutedForeground)
        #endif
    }
}

#if os(tvOS)
/// The side pane and the form, side by side.
private struct TVSettingsPage<Content: View, Accessory: View>: View {
    let title: String
    let symbol: String
    let intro: String
    let showsTitle: Bool
    let content: Content
    let accessory: Accessory
    @State private var pane = SettingsHelpPane()
    private var help: String? { pane.text }

    var body: some View {
        HStack(alignment: .top, spacing: 70) {
            VStack(alignment: .leading, spacing: 28) {
                Image(systemName: symbol)
                    .font(.system(size: 130, weight: .light))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Mono.foreground)
                    .frame(height: 170, alignment: .bottomLeading)
                if showsTitle {
                    Text(title)
                        .font(MonoFont.pageTitle)
                        .foregroundStyle(Mono.foreground)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                }
                Text(help ?? intro)
                    .font(MonoFont.secondary)
                    .lineSpacing(6)
                    .foregroundStyle(Mono.mutedForeground)
                    .minimumScaleFactor(0.75)
                    .layoutPriority(1)
                    .animation(.easeInOut(duration: 0.2), value: help)
                Spacer(minLength: 0)
                accessory
            }
            .frame(width: 620, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 30)
            content
                .environment(\.settingsSymbol, symbol)
                .environment(\.settingsHelpPane, pane)
                .frame(maxWidth: .infinity)
                // Rows scrolled up stop below the tab bar instead of showing
                // through it; room left on the sides and below for the
                // focused row, which grows.
                .mask {
                    Rectangle()
                        .padding(.horizontal, -60)
                        .padding(.bottom, -200)
                        .ignoresSafeArea(edges: .bottom)
                }
        }
        .background(Mono.background.ignoresSafeArea())
    }
}
#endif

// MARK: - Choices

/// A choice among a few values. Elsewhere, the system's picker. On Apple TV
/// that one pushes a bare list that starts on the first value, marks none
/// and stays open: this one marks the current value, starts on it, and
/// closes once a value is chosen.
struct SettingsPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [Value]
    let label: (Value) -> String
    #if os(tvOS)
    @Environment(\.settingsSymbol) private var symbol
    @Environment(\.settingsHelp) private var help
    #endif

    init(_ title: String, selection: Binding<Value>, choices: [Value], label: @escaping (Value) -> String) {
        self.title = title
        self._selection = selection
        self.choices = choices
        self.label = label
    }

    var body: some View {
        #if os(tvOS)
        NavigationLink {
            TVChoiceList(title: title, symbol: symbol, intro: help ?? "Choisissez une valeur.",
                         selection: $selection, choices: choices, label: label)
        } label: {
            LabeledContent(title) { Text(label(selection)) }
        }
        #else
        Picker(title, selection: $selection) {
            ForEach(choices, id: \.self) { Text(label($0)).tag($0) }
        }
        #endif
    }
}

#if os(tvOS)
/// The values, the current one checked and focused first; a click chooses
/// and goes back. Not a lazy list: the current value can be far down (the
/// preamp's 0 dB), and only a view that exists can take the focus.
private struct TVChoiceList<Value: Hashable>: View {
    let title: String
    let symbol: String
    let intro: String
    @Binding var selection: Value
    let choices: [Value]
    let label: (Value) -> String
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Value?
    @Namespace private var namespace

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                ForEach(choices, id: \.self) { choice in
                    Button {
                        selection = choice
                        dismiss()
                    } label: {
                        HStack {
                            Text(label(choice))
                            Spacer()
                            if choice == selection {
                                Image(systemName: "checkmark").fontWeight(.semibold)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .focused($focused, equals: choice)
                    .prefersDefaultFocus(choice == selection, in: namespace)
                }
            }
            .padding(.vertical, 40)
            .padding(.horizontal, 20)
        }
        .scrollClipDisabled()
        .focusScope(namespace)
        .defaultFocus($focused, selection)
        .settingsPage(title, symbol: symbol, intro: intro)
    }
}

/// A text setting on Apple TV. A text field there is a full-width white bar
/// that loses its label once filled: this row shows the label and the value
/// (masked when secret), and a click opens the keyboard in an alert, kept
/// with « OK ».
struct SettingsTextRow: View {
    let title: String
    @Binding var text: String
    /// Shown as the value while the text is empty.
    let placeholder: String
    let secure: Bool
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    init(_ title: String, text: Binding<String>, placeholder: String = "Non renseigné", secure: Bool = false) {
        self.title = title
        self._text = text
        self.placeholder = placeholder
        self.secure = secure
    }

    var body: some View {
        Button {
            draft = text
            editing = true
        } label: {
            LabeledContent(title) {
                Text(shown).lineLimit(1).truncationMode(.middle)
            }
        }
        .alert(title, isPresented: $editing) {
            Group {
                if secure {
                    SecureField(title, text: $draft)
                } else {
                    TextField(title, text: $draft)
                        .autocorrectionDisabled()
                }
            }
            // The text in the app's white stayed white on the light field of
            // the focused text field, unreadable: dark there, white on the
            // dark field once the focus is on the buttons.
            .focused($fieldFocused)
            .foregroundStyle(fieldFocused ? Color.black : Mono.foreground)
            Button("Annuler", role: .cancel) {}
            Button("OK") { text = draft }
        }
    }

    private var shown: String {
        if text.isEmpty { return placeholder }
        return secure ? String(repeating: "•", count: min(text.count, 12)) : text
    }
}
#endif
