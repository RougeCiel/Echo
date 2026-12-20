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
        ScrollView {
            VStack(alignment: .leading, spacing: 8 * Metrics.scale) {
                TVPageTitle("Discographie")
                controls
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Metrics.cardWidth), spacing: 16 * Metrics.scale, alignment: .top)],
                          alignment: .leading, spacing: 20 * Metrics.scale, pinnedViews: pinned) {
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.releases) { r in
                                NavigationLink(value: r) { ReleaseCard(release: r, showsArtist: false) }
                                    .buttonStyle(MonoCardButtonStyle())
                            }
                        } header: {
                            sectionHeader(section)
                        }
                    }
                }
                .padding(.horizontal, Metrics.pagePadding)
            }
            .padding(.vertical, 16 * Metrics.scale)
        }
        .scrollIndicators(.hidden)
        .background(Mono.background.ignoresSafeArea())
        .monoNavigationTitle("Discographie")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var pinned: PinnedScrollableViews {
        #if os(tvOS)
        []
        #else
        .sectionHeaders
        #endif
    }

    private var controls: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8 * Metrics.scale) {
                let filters = Discography.availableFilters(releases)
                if filters.count > 1 {
                    ForEach(filters) { f in
                        Button(f.rawValue) { withAnimation(.easeInOut(duration: 0.2)) { filter = f } }
                            .buttonStyle(MonoPillButtonStyle(selected: filter == f))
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
        .background(Mono.background.opacity(0.92))
    }
}
