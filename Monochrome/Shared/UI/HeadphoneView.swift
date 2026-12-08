import MonochromeKit
import SwiftUI

/// Réglages › Correction casque: search AutoEQ's measurements and apply one
/// headphone's correction, before the equalizer.
struct HeadphoneView: View {
    @State private var audio = EqualizerStore.shared
    @State private var query = ""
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
                        Text("\(profile.filters.count) · préampli \(String(format: "%.1f", profile.preamp)) dB")
                            .monospacedDigit()
                            .foregroundStyle(Mono.mutedForeground)
                    }
                    .monoRow()
                    Button("Désactiver", role: .destructive) { audio.effects.headphone = nil }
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
                Text("La correction ramène la réponse du casque vers une courbe neutre, d'après les mesures publiées par le projet AutoEQ. Elle s'applique avant l'égaliseur, qui reste disponible pour vos goûts.")
                    .foregroundStyle(Mono.mutedForeground)
            }
            Section {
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
                        Text("\(entries.count) casques mesurés. Cherchez le vôtre par sa marque ou son modèle.")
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
        }
        .formStyle(.grouped)
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
        .background(Mono.background.ignoresSafeArea())
        #if os(iOS)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Sennheiser HD 600, AirPods Pro…"))
        #else
        .searchable(text: $query, prompt: Text("Sennheiser HD 600, AirPods Pro…"))
        #endif
        .navigationTitle("Correction casque")
        .task { if entries.isEmpty { await load() } }
    }

    private var results: [AutoEQEntry] { AutoEQIndex.search(query, in: entries) }

    private func row(_ entry: AutoEQEntry) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).foregroundStyle(Mono.foreground)
                Text([entry.source, entry.rig].compactMap { $0 }.joined(separator: " · "))
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
            }
            Spacer()
            if applying == entry {
                ProgressView()
            } else if audio.effects.headphone?.name == entry.name, audio.effects.headphone?.source == entry.source {
                Image(systemName: "checkmark").foregroundStyle(Mono.foreground)
            }
        }
        .contentShape(Rectangle())
    }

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
