import EchoKit
import SwiftUI
import UniformTypeIdentifiers

#if !os(tvOS)

/// « Importer »: a playlist or album shared as a link, or a whole library
/// exported from another service; then the progress and what came in.
struct ImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var importer = LibraryImporter.shared
    @State private var link = ""
    @State private var choosingFiles = false
    @State private var showsMissing = false

    @State private var showsUnverified = false
    @FocusState private var linkFocused: Bool

    var body: some View {
        NavigationStack {
            Group {
                switch importer.phase {
                case .idle:
                    choices
                case .working(let label, let done, let total):
                    progress(label, done: done, total: total)
                case .finished(let summary):
                    finished(summary)
                case .failed(let message):
                    VStack(spacing: 20) {
                        MonoMessage(symbol: "exclamationmark.triangle", title: "Import impossible", message: message)
                        Button("Réessayer") { importer.reset() }
                            .buttonStyle(MonoPillButtonStyle(selected: true))
                    }
                    .padding(32)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Mono.background.ignoresSafeArea())
            .navigationTitle("Importer")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if importer.phase == .idle { Button("Annuler") { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if !importer.isRunning, importer.phase != .idle { Button("OK") { dismiss() } }
                }
            }
            .fileImporter(isPresented: $choosingFiles, allowedContentTypes: Self.fileTypes, allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { importer.importFiles(urls) }
            }
        }
        .interactiveDismissDisabled(importer.isRunning)
        #if os(macOS)
        // Lower than the smallest window, title and buttons included.
        .frame(minWidth: 480, minHeight: 420, idealHeight: 560)
        #endif
    }

    static let fileTypes: [UTType] = [.json, .commaSeparatedText, .tabSeparatedText, .plainText, .utf16PlainText, .xml, .text]

    private var linkIsValid: Bool { ServiceLink(text: link) != nil || ServiceLink.isShortLink(link) != nil }

    // MARK: Choices

    @ViewBuilder
    private var choices: some View {
        #if os(macOS)
        // The cards of Réglages: a List on the Mac cuts each explanation
        // after one line.
        Form { choiceSections }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        #else
        List { choiceSections }
            .scrollContentBackground(.hidden)
        #endif
    }

    private static let linkTitle = "Lien de la playlist ou de l'album"
    /// iPhone, iPad: the field under the titles of the other rows.
    #if os(iOS)
    private static let linkSpacing: CGFloat = 16
    #else
    private static let linkSpacing: CGFloat = 10
    #endif

    @ViewBuilder
    private var choiceSections: some View {
        #if os(iOS)
        Section {
            Button { importer.importAppleMusic() } label: {
                Label("Bibliothèque Apple Music de cet appareil", systemImage: "music.note.house")
                    .foregroundStyle(Mono.foreground)
            }
            .monoRow()
        } header: {
            LibraryHeader("En un geste")
        } footer: {
            Text("Vos playlists, vos albums et vos titres favoris, tels que l'app Musique les montre sur cet appareil. Echo demande d'abord l'accès.")
        }
        #endif
        Section {
            HStack(spacing: Self.linkSpacing) {
                Image(systemName: "link")
                    .foregroundStyle(Mono.mutedForeground)
                    #if os(iOS)
                    .frame(width: 24)
                    #endif
                TextField(Self.linkTitle, text: $link, prompt: settingsPrompt(Self.linkTitle, mac: Self.linkTitle))
                    #if os(macOS)
                    // The form would write the name beside the field too.
                    .labelsHidden()
                    #endif
                    .focused($linkFocused)
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                    .submitLabel(.go)
                    .onSubmit { if linkIsValid { importer.importLink(link) } }
                if link.isEmpty {
                    PasteButton(payloadType: String.self) { strings in
                        if let first = strings.first { link = first }
                    }
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.capsule)
                } else {
                    Button { link = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Mono.mutedForeground)
                    }
                    .buttonStyle(.plain)
                    .monoIconLabel("Effacer")
                }
            }
            .monoRow()
            Button {
                linkFocused = false
                importer.importLink(link)
            } label: {
                Label("Importer le lien", systemImage: "arrow.down.circle")
                    .foregroundStyle(linkIsValid ? Mono.foreground : Mono.mutedForeground)
            }
            .disabled(!linkIsValid)
            .monoRow()
        } header: {
            LibraryHeader("Une playlist ou un album")
        } footer: {
            Text("Le lien de partage d'une playlist ou d'un album Spotify, Apple Music, YouTube Music ou Deezer. La playlist doit être publique.")
        }

        Section {
            Button { choosingFiles = true } label: {
                Label("Choisir des fichiers…", systemImage: "doc.badge.plus").foregroundStyle(Mono.foreground)
            }
            .monoRow()
            ForEach(Self.guides, id: \.title) { guide in
                DisclosureGroup {
                    Text(guide.steps)
                        .font(MonoFont.secondary)
                        .foregroundStyle(Mono.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 4)
                } label: {
                    Text(guide.title).foregroundStyle(Mono.foreground)
                }
                .monoRow()
            }
        } header: {
            LibraryHeader("Toute une bibliothèque")
        } footer: {
            Text("Titres aimés, albums, artistes et playlists sont retrouvés dans le catalogue d'Echo, sinon sur YouTube ou SoundCloud : aucun titre n'est laissé de côté. Aucun compte n'est nécessaire, et rien n'est ajouté deux fois.")
        }
    }

    #if os(macOS)
    private static let unzipHint = "double-cliquez dessus dans le Finder"
    #else
    private static let unzipHint = "touchez-le dans Fichiers"
    #endif

    /// How each service hands a library over.
    private static let guides: [(title: String, steps: String)] = [
        ("Comment exporter depuis Spotify", """
        Sur spotify.com : Compte › Confidentialité › « Télécharger vos données » (données du compte). Spotify envoie un e-mail sous quelques jours. Décompressez le fichier .zip (\(unzipHint)), puis choisissez YourLibrary.json et les fichiers Playlist….json.
        Plus rapide : le fichier CSV d'Exportify, de TuneMyMusic ou de Soundiiz.
        """),
        ("Comment exporter depuis Apple Music", """
        Sur Mac, dans l'app Musique : Fichier › Bibliothèque › « Exporter la bibliothèque… » (titres favoris, albums et playlists). Pour une seule playlist, sélectionnez-la, puis Fichier › Bibliothèque › « Exporter la playlist… » (au format XML ou texte).
        """),
        ("Comment exporter depuis YouTube Music", """
        Sur takeout.google.com : ne cochez que « YouTube et YouTube Music », puis dans ses options, la musique de la bibliothèque et les playlists. Décompressez l'archive, puis choisissez ses fichiers .csv.
        """),
        ("Autres fichiers", """
        Tout fichier CSV avec une colonne de titres et une d'artistes, et l'export de la version web de Monochrome (Réglages › Exporter la bibliothèque).
        """),
    ]

    // MARK: Progress

    private func progress(_ label: String, done: Int, total: Int) -> some View {
        VStack(spacing: 18) {
            if total > 0 {
                ProgressView(value: Double(done), total: Double(total))
                    .tint(Mono.foreground)
                Text("\(label) : \(Format.number(done)) sur \(Format.number(total))")
                    .font(MonoFont.secondary)
                    .monospacedDigit()
                    .foregroundStyle(Mono.mutedForeground)
            } else {
                ProgressView()
                Text(label)
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
            }
            Text("Chaque titre est cherché dans le catalogue d'Echo, sinon sur YouTube puis SoundCloud. Une grande bibliothèque prend quelques minutes.")
                .font(MonoFont.secondary)
                .foregroundStyle(Mono.mutedForeground)
                .multilineTextAlignment(.center)
        }
        .padding(32)
    }

    // MARK: Outcome

    private func finished(_ s: LibraryImporter.Summary) -> some View {
        List {
            if let title = s.title {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title)
                            .font(MonoFont.body.weight(.semibold))
                            .foregroundStyle(Mono.foreground)
                        if let found = s.found, let total = s.total {
                            Text(found == total ? Format.titles(found) : "\(Format.number(found)) titres trouvés sur \(Format.number(total))")
                                .font(MonoFont.secondary)
                                .foregroundStyle(Mono.mutedForeground)
                        }
                    }
                    .padding(.vertical, 4)
                    .monoRow()
                    if let id = s.playlistId {
                        Button {
                            importer.playlistToOpen = id
                            dismiss()
                        } label: {
                            Label("Voir la playlist", systemImage: "music.note.list").foregroundStyle(Mono.foreground)
                        }
                        .monoRow()
                    }
                } footer: {
                    if let note = s.note { Text(note) }
                }
            } else {
                Section {
                    row("Titres aimés", s.tracks, symbol: "heart.fill")
                    row("Albums", s.releases, symbol: "square.stack")
                    row("Artistes", s.artists, symbol: "music.mic")
                    row("Playlists", s.playlists, symbol: "music.note.list")
                    if s.folders > 0 { row("Dossiers", s.folders, symbol: "folder") }
                    if s.updated > 0 { row("Playlists mises à jour", s.updated, symbol: "arrow.triangle.2.circlepath") }
                } header: {
                    LibraryHeader("Ajoutés")
                } footer: {
                    if s.albumsAsPlaylists > 0 {
                        Text("Ce qui était déjà dans la bibliothèque n'est pas ajouté deux fois. \(s.albumsAsPlaylists == 1 ? "Un album absent du catalogue est gardé" : "\(s.albumsAsPlaylists) albums absents du catalogue sont gardés") comme playlists, dans le dossier « Albums hors catalogue ».")
                    } else {
                        Text("Ce qui était déjà dans la bibliothèque n'est pas ajouté deux fois.")
                    }
                }
            }
            if !s.sources.isEmpty {
                Section {
                    sourceRow("Catalogue d'Echo", s.sources[.catalog], symbol: "music.note")
                    sourceRow("YouTube", s.sources[.youtube], symbol: "play.rectangle")
                    sourceRow("SoundCloud", s.sources[.soundcloud], symbol: "cloud")
                    if !s.unverified.isEmpty {
                        DisclosureGroup(isExpanded: $showsUnverified) {
                            ForEach(Array(s.unverified.enumerated()), id: \.offset) { _, item in
                                Text(item).font(MonoFont.secondary).foregroundStyle(Mono.mutedForeground)
                            }
                        } label: {
                            HStack {
                                Label("Pas encore trouvés", systemImage: "questionmark.circle").foregroundStyle(Mono.foreground)
                                Spacer()
                                Text(Format.number(s.unverified.count)).monospacedDigit().foregroundStyle(Mono.mutedForeground)
                            }
                        }
                        .monoRow()
                    }
                } header: {
                    LibraryHeader("D'où ils se lisent")
                } footer: {
                    Text(s.unverified.isEmpty
                         ? "Tous les titres sont dans la bibliothèque. Ceux du catalogue se lisent en qualité CD quand une source le permet."
                         : "Tous les titres sont dans la bibliothèque. Ceux pas encore trouvés sont cherchés à nouveau sur YouTube quand vous les écoutez.")
                }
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
                    .monoRow()
                } footer: {
                    Text(s.sources.isEmpty ? "Absents du catalogue, ou nommés autrement." : "Albums et artistes absents du catalogue, ou nommés autrement. Leurs titres, eux, sont dans la bibliothèque.")
                }
            }
            if !s.unreadable.isEmpty {
                Section {
                    ForEach(s.unreadable, id: \.self) { name in
                        Text(name).font(MonoFont.secondary).foregroundStyle(Mono.mutedForeground).monoRow()
                    }
                } header: {
                    LibraryHeader("Laissés de côté")
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder
    private func sourceRow(_ title: String, _ count: Int?, symbol: String) -> some View {
        if let count, count > 0 { row(title, count, symbol: symbol) }
    }

    private func row(_ title: String, _ count: Int, symbol: String) -> some View {
        HStack {
            Label(title, systemImage: symbol).foregroundStyle(Mono.foreground)
            Spacer()
            Text(Format.number(count)).monospacedDigit().foregroundStyle(Mono.mutedForeground)
        }
        .monoRow()
    }
}
#endif
