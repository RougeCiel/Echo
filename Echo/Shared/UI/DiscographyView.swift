import EchoKit
import SwiftUI

/// An artist's whole discography: filter by kind, sort by date or title,
/// sections by year (or by letter).
struct DiscographyView: View {
    let artist: Artist
    @State var filter: Discography.Filter
    @AppStorage("discography.sort") private var sortRaw = Discography.Sort.newest.rawValue
    @State private var downloads = DownloadManager.shared
    @State private var confirmDownload = false
    /// The grid's width, page margins aside (nil until measured).
    @State private var gridWidth: CGFloat?

    private var sort: Discography.Sort { Discography.Sort(rawValue: sortRaw) ?? .newest }
    private var releases: [Release] { artist.albums + artist.singles + artist.compilations }

    init(artist: Artist, filter: Discography.Filter = .all) {
        self.artist = artist
        _filter = State(initialValue: filter)
    }

    /// The releases shown that are neither kept nor queued, in the order shown.
    private var notDownloaded: [Release] {
        Discography.sections(releases, filter: filter, sort: sort).flatMap(\.releases)
            .filter { downloads.status(of: $0.id) == .none }
    }

    private func downloadQuestion(_ count: Int) -> String {
        count == 1 ? "Télécharger 1 sortie ?" : "Télécharger \(count) sorties ?"
    }

    var body: some View {
        let sections = Discography.sections(releases, filter: filter, sort: sort)
        let shared = Self.sharedTitles(sections.flatMap(\.releases))
        ScrollView {
            VStack(alignment: .leading, spacing: 8 * Metrics.scale) {
                TVPageTitle("Discographie")
                controls
                // The years are not pinned: under a clear navigation bar a
                // pinned one was a dark band across the covers.
                LazyVGrid(columns: columns,
                          alignment: .leading, spacing: 20 * Metrics.scale) {
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.releases) { r in
                                NavigationLink(value: r) { card(r, shared: shared) }
                                    .buttonStyle(MonoCardButtonStyle())
                            }
                        } header: {
                            sectionHeader(section)
                        }
                    }
                }
                #if !os(tvOS)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
                #endif
                .padding(.horizontal, Metrics.pagePadding)
            }
            .padding(.vertical, 16 * Metrics.scale)
        }
        .scrollIndicators(.hidden)
        .background(Mono.background.ignoresSafeArea())
        .monoNavigationTitle("Discographie")
        .settingsTitleEdge()
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private static let gap = 16 * Metrics.scale

    #if os(tvOS)
    private let columns = [GridItem(.adaptive(minimum: Metrics.cardWidth), spacing: Self.gap, alignment: .top)]
    private let cardWidth = Metrics.cardWidth
    #else
    /// As many columns as cards of the usual width fit; each card fills its
    /// column, so that both page margins match the headers'.
    private var columnCount: Int {
        guard let gridWidth else { return 2 }
        return max(1, Int(((gridWidth + Self.gap) / (Metrics.cardWidth + Self.gap)).rounded(.down)))
    }
    private var cardWidth: CGFloat {
        guard let gridWidth else { return Metrics.cardWidth }
        return ((gridWidth - Self.gap * CGFloat(columnCount - 1)) / CGFloat(columnCount)).rounded(.down)
    }
    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: Self.gap, alignment: .topLeading), count: columnCount)
    }
    #endif

    /// A release whose title another one shown shares, but for an edition
    /// in brackets (« Random Access Memories (Drumless Edition) »): the card
    /// cuts the title, so its line says the edition instead of the kind.
    @ViewBuilder
    private func card(_ release: Release, shared: Set<String>) -> some View {
        #if os(tvOS)
        ReleaseCard(release: release, showsArtist: false)
        #else
        if let edition = Self.edition(of: release.title),
           shared.contains(Self.baseTitle(release.title)) {
            PosterCard(artworkURL: release.artworkURL, title: release.title,
                       subtitle: [edition, release.year.map(String.init)].compactMap { $0 }.joined(separator: " · "),
                       width: cardWidth)
        } else {
            ReleaseCard(release: release, showsArtist: false, width: cardWidth)
        }
        #endif
    }

    private static func baseTitle(_ title: String) -> String {
        TextNormalizer.normalize(TextNormalizer.strippingEditionNoise(title))
    }

    /// The base titles held by more than one of the releases. None on tvOS,
    /// whose cards do not use them.
    private static func sharedTitles(_ releases: [Release]) -> Set<String> {
        #if os(tvOS)
        return []
        #else
        var seen = Set<String>(), shared = Set<String>()
        for r in releases {
            let base = baseTitle(r.title)
            if !seen.insert(base).inserted { shared.insert(base) }
        }
        return shared
        #endif
    }

    /// "Drumless Edition": the last part in brackets, when the title has one.
    private static func edition(of title: String) -> String? {
        guard let range = title.range(of: #"[\(\[]([^\)\]]+)[\)\]]\s*$"#, options: .regularExpression) else { return nil }
        let inside = title[range].trimmingCharacters(in: CharacterSet(charactersIn: "()[] "))
        return inside.isEmpty ? nil : inside
    }

    private var controls: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8 * Metrics.scale) {
                let filters = Discography.availableFilters(releases)
                if filters.count > 1 {
                    ForEach(filters) { f in
                        Button(f.rawValue) { withAnimation(.easeInOut(duration: 0.2)) { filter = f } }
                            .buttonStyle(MonoPillButtonStyle(selected: filter == f))
                            .accessibilityAddTraits(filter == f ? .isSelected : [])
                    }
                }
                Menu {
                    Picker("Trier", selection: $sortRaw) {
                        ForEach(Discography.Sort.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }
                } label: {
                    Label(sort.rawValue, systemImage: "arrow.up.arrow.down")
                }
                .buttonStyle(MonoPillButtonStyle(selected: false))
                .accessibilityLabel("Trier : \(sort.rawValue)")
                let missing = notDownloaded
                if !missing.isEmpty {
                    Button { confirmDownload = true } label: {
                        Label("Tout télécharger", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(MonoPillButtonStyle(selected: false))
                    .confirmationDialog(downloadQuestion(missing.count), isPresented: $confirmDownload, titleVisibility: .visible) {
                        Button("Télécharger") { for r in missing { downloads.download(r) } }
                    } message: {
                        Text("Un album à la fois, dans l'ordre affiché. Chaque album prend de la place sur l'appareil.")
                    }
                }
            }
            .padding(.horizontal, Metrics.pagePadding)
            .padding(.vertical, 8 * Metrics.scale)
        }
        #if os(tvOS)
        .scrollClipDisabled()
        #endif
    }

    private func sectionHeader(_ section: Discography.Section) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(section.title)
                .font(MonoFont.sectionTitle)
                .foregroundStyle(Mono.foreground)
                .accessibilityAddTraits(.isHeader)
            Text("\(section.releases.count)")
                .font(MonoFont.secondary)
                .monospacedDigit()
                .foregroundStyle(Mono.mutedForeground)
            Spacer()
        }
        .padding(.vertical, 8 * Metrics.scale)
    }
}
