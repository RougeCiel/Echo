import MonochromeKit
import SwiftUI

struct SearchView: View {
    @Environment(PlayerController.self) private var player
    @State private var query = ""
    @State private var results = SearchResults.empty
    @State private var error: String?
    @State private var isSearching = false

    var body: some View {
        List {
            if let error {
                Text(error).foregroundStyle(.secondary)
            }
            if !results.releases.isEmpty {
                Section("Albums") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 16) {
                            ForEach(results.releases) { release in
                                NavigationLink(value: release) { ReleaseCard(release: release) }
                                    .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            if !results.tracks.isEmpty {
                Section("Titres") {
                    ForEach(Array(results.tracks.enumerated()), id: \.element.id) { i, track in
                        Button { player.play(results.tracks, startAt: i) } label: { TrackRow(track: track) }
                            .buttonStyle(.plain)
                    }
                }
            }
            if !results.artists.isEmpty {
                Section("Artistes") {
                    ForEach(results.artists) { artist in
                        NavigationLink(value: ArtistLink(id: artist.id)) {
                            HStack {
                                ArtworkView(url: artist.avatarURL, cornerRadius: 40).frame(width: 44)
                                Text(artist.name)
                            }
                        }
                    }
                }
            }
        }
        .overlay {
            if isSearching { ProgressView() }
            else if query.isEmpty && results.tracks.isEmpty {
                ContentUnavailableView("Monochrome", systemImage: "waveform",
                                       description: Text("Cherche un artiste, un album ou un titre."))
            }
        }
        .navigationTitle("Rechercher")
        .searchable(text: $query, prompt: "Artistes, albums, titres")
        .task(id: query) { await search() }
        .navigationDestination(for: Release.self) { ReleaseView(releaseId: $0.id, preview: $0) }
        .navigationDestination(for: ArtistLink.self) { ArtistView(artistId: $0.id) }
    }

    private func search() async {
        let q = query
        guard q.trimmingCharacters(in: .whitespaces).count >= 2 else { results = .empty; return }
        try? await Task.sleep(nanoseconds: 350_000_000) // debounce
        guard !Task.isCancelled else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            let r = try await CatalogClient.shared.search(q)
            guard !Task.isCancelled else { return }
            results = r
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

struct ArtistLink: Hashable { let id: String }

struct ReleaseCard: View {
    let release: Release
    #if os(tvOS)
    private let width: CGFloat = 250
    #else
    private let width: CGFloat = 140
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ArtworkView(url: release.artworkURL)
            Text(release.title).font(.subheadline).lineLimit(1)
            Text([release.artistLine, release.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: width)
    }
}

struct TrackRow: View {
    @Environment(PlayerController.self) private var player
    let track: Track
    var showsArtwork = true
    var number: Int?

    var body: some View {
        HStack(spacing: 12) {
            if let number {
                Text("\(number)").monospacedDigit().foregroundStyle(.secondary).frame(width: 28, alignment: .trailing)
            } else if showsArtwork {
                ArtworkView(url: track.artworkURL, cornerRadius: 4).frame(width: 44)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(track.title).lineLimit(1)
                        .foregroundStyle(player.current?.id == track.id ? Color.accentColor : .primary)
                    if track.explicit { Image(systemName: "e.square.fill").font(.caption).foregroundStyle(.secondary) }
                }
                Text(track.artistLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if player.unavailable.contains(track.id) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
                    .help("Aucune source torrent")
            }
            Text(Format.duration(track.duration)).monospacedDigit().font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .opacity(player.unavailable.contains(track.id) ? 0.5 : 1)
    }
}
