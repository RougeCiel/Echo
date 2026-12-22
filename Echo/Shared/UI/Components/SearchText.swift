import SwiftUI

/// The text of a search field. Typed fast, the field can write it while the
/// page is being drawn, and SwiftUI then never draws the page for it: the
/// last letter was not searched, and the results (or the spinner) stayed
/// those of the text before. A second change, just after, makes up for it.
@propertyWrapper
struct SearchText: DynamicProperty {
    @State private var text = ""
    @State private var writes = 0

    var wrappedValue: String {
        get {
            _ = writes
            return text
        }
        nonmutating set { text = newValue }
    }

    /// For the field.
    var projectedValue: Binding<String> {
        Binding(get: { text }, set: { new in
            guard new != text else { return }
            text = new
            DispatchQueue.main.async { writes &+= 1 }
        })
    }
}
