import MonochromeKit
import SwiftUI

#if !os(tvOS)

/// Progress and outcome of a web library import.
struct ImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var importer = LibraryImporter.shared
    @State private var showsMissing = false

    var body: some View {
        NavigationStack {
            Group {
                switch importer.phase {
                case .idle:
                    EmptyView()
                case .matching(let done, let total):
                    VStack(spacing: 18) {
                        if total > 0 {
                            ProgressView(value: Double(done), total: Double(total))
                                .tint(Mono.foreground)
                            Text("Recherche dans le catalogue : \(done) sur \(total)")
                                .font(MonoFont.secondary)
                                .monospacedDigit()
                                .foregroundStyle(Mono.mutedForeground)
                        } else {
                            ProgressView()
                        }
                        Text("Chaque titre, album et artiste est retrouvé dans le catalogue d'Echo. Une grande bibliothèque prend quelques minutes.")
                            .font(MonoFont.secondary)
                            .foregroundStyle(Mono.mutedForeground)
                            .multilineTextAlignment(.center)
                    }
                    .padding(32)
                case .finished(let summary):
                    finished(summary)
                case .failed(let message):
                    MonoMessage(symbol: "exclamationmark.triangle", title: "Import impossible", message: message)
                        .padding(32)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Mono.background.ignoresSafeArea())
            .navigationTitle("Import de la bibliothèque")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if !importer.isRunning { Button("OK") { dismiss() } }
                }
            }
        }
        .interactiveDismissDisabled(importer.isRunning)
    }

    private func finished(_ s: LibraryImporter.Summary) -> some View {
        List {
            Section {
                row("Titres aimés", s.tracks, symbol: "heart.fill")
                row("Albums", s.releases, symbol: "square.stack")
                row("Artistes", s.artists, symbol: "music.mic")
                row("Playlists", s.playlists, symbol: "music.note.list")
                row("Dossiers", s.folders, symbol: "folder")
            } header: {
                LibraryHeader("Ajoutés")
            } footer: {
                Text("Ce qui était déjà dans la bibliothèque n'est pas ajouté deux fois.")
            }
            if !s.missing.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $showsMissing) {
                        ForEach(Array(s.missing.enumerated()), id: \.offset) { _, item in
                            Text(item).font(MonoFont.secondary).foregroundStyle(Mono.mutedForeground)
                        }
                    } label: {
                        Text(s.missing.count == 1 ? "1 élément introuvable" : "\(s.missing.count) éléments introuvables")
                            .foregroundStyle(Mono.foreground)
                    }
                } footer: {
                    Text("Absents du catalogue, ou nommés autrement.")
                }
            }
        }
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
    }

    private func row(_ title: String, _ count: Int, symbol: String) -> some View {
        HStack {
            Label(title, systemImage: symbol).foregroundStyle(Mono.foreground)
            Spacer()
            Text("\(count)").monospacedDigit().foregroundStyle(Mono.mutedForeground)
        }
        .monoRow()
    }
}
#endif
