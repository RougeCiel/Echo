import EchoKit
import SwiftUI

/// Réglages › Correction casque: search AutoEQ's measurements and apply one
/// headphone's correction, before the equalizer.
struct HeadphoneView: View {
    @State private var audio = EqualizerStore.shared
    @SearchText private var query
    @State private var entries: [AutoEQEntry] = []
    @State private var state: LoadState = .loading
    @State private var applying: AutoEQEntry?
    @State private var failure: String?

    private static let catalog = AutoEQCatalog()

    enum LoadState: Equatable { case loading, ready, failed(String) }

    var body: some View {
        Form {
            Section {
                if let profile = audio.effects.headphone {
                    LabeledContent(profile.name) {
                        Text(profile.source).foregroundStyle(Mono.mutedForeground)
                    }
                    .monoRow()
                    LabeledContent("Filtres") {
                        Text("\(profile.filters.count) · préampli \(EqualizerView.db(profile.preamp))")
                            .monospacedDigit()
                            .foregroundStyle(Mono.mutedForeground)
                    }
                    .monoRow()
                    Button(role: .destructive) { audio.effects.headphone = nil } label: {
                        Text("Désactiver").destructiveRowLabel()
                    }
                    .monoRow()
                } else {
                    Text("Aucune correction").foregroundStyle(Mono.mutedForeground).monoRow()
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(Mono.warning).monoRow()
                }
            } header: {
                header("Casque actuel")
            } footer: {
                SettingsFooter(Self.intro)
            }
            .settingsHelp(Self.intro)
            Section {
                #if os(tvOS)
                // A row that opens the keyboard when clicked: a searchable page
                // on Apple TV opens straight into the full-screen keyboard.
                SettingsTextRow("Rechercher", text: $query, placeholder: "Marque ou modèle")
                #endif
                switch state {
                case .loading:
                    HStack { ProgressView(); Text("Chargement de la liste…").foregroundStyle(Mono.mutedForeground) }
                        .monoRow()
                case .failed(let message):
                    VStack(alignment: .leading, spacing: 8) {
                        Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Mono.warning)
                        Button("Réessayer") { Task { await load() } }
                    }
                    .monoRow()
                case .ready:
                    if query.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text("\(Format.number(entries.count)) casques mesurés. Cherchez le vôtre par sa marque ou son modèle.")
                            .foregroundStyle(Mono.mutedForeground).monoRow()
                    } else if results.isEmpty {
                        Text("Aucun casque ne correspond.").foregroundStyle(Mono.mutedForeground).monoRow()
                    }
                    ForEach(results) { entry in
                        Button { apply(entry) } label: { row(entry) }
                            .disabled(applying != nil)
                            .monoRow()
                    }
                }
            } header: {
                header("Mesures AutoEQ")
            }
            #if os(tvOS)
            .settingsHelp("Cherchez votre casque par sa marque ou son modèle, par exemple « Sennheiser HD 600 » ou « AirPods Pro », puis choisissez-le dans la liste.")
            #endif
        }
        .formStyle(.grouped)
        .settingsFormLayout()
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
        .background(Mono.background.ignoresSafeArea())
        #if os(iOS)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Sennheiser HD 600, AirPods Pro…"))
        .keepsTabsWhileSearching()
        #elseif os(macOS)
        .searchable(text: $query, prompt: Text("Sennheiser HD 600, AirPods Pro…"))
        #endif
        .settingsPage("Correction casque", symbol: "headphones", intro: Self.intro)
        .task { if entries.isEmpty { await load() } }
    }

    private static let intro = "La correction ramène la réponse du casque vers une courbe neutre, d'après les mesures publiées par le projet AutoEQ. Elle s'applique avant l'égaliseur, qui reste disponible pour vos goûts."

    private var results: [AutoEQEntry] { AutoEQIndex.search(query, in: entries) }

    private func row(_ entry: AutoEQEntry) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).foregroundStyle(Self.rowForeground)
                Text([entry.source, entry.rig].compactMap { $0 }.joined(separator: " · "))
                    .font(MonoFont.secondary)
                    .settingsValue()
            }
            Spacer()
            if applying == entry {
                ProgressView()
            } else if audio.effects.headphone?.name == entry.name, audio.effects.headphone?.source == entry.source {
                Image(systemName: "checkmark").foregroundStyle(Self.rowForeground)
            }
        }
        .contentShape(Rectangle())
    }

    #if os(tvOS)
    /// The system's: dark on the white platter of the focused row.
    private static let rowForeground = HierarchicalShapeStyle.primary
    #else
    private static let rowForeground = Mono.foreground
    #endif

    private func header(_ text: LocalizedStringKey) -> some View {
        Text(text).font(MonoFont.eyebrow).textCase(.uppercase).foregroundStyle(Mono.mutedForeground)
    }

    private func load() async {
        state = .loading
        do {
            entries = try await Self.catalog.index()
            state = .ready
        } catch {
            state = .failed("Liste AutoEQ indisponible : \(error.localizedDescription)")
        }
    }

    private func apply(_ entry: AutoEQEntry) {
        applying = entry
        failure = nil
        Task {
            do {
                audio.effects.headphone = try await Self.catalog.profile(entry)
            } catch {
                failure = "Profil de « \(entry.name) » indisponible."
            }
            applying = nil
        }
    }
}
