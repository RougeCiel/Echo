import MonochromeKit
import SwiftUI

struct ArtistView: View {
    @Environment(PlayerController.self) private var player
    let artistId: String
    @State private var artist: Artist?
    @State private var error: String?

    var body: some View {
        List {
            if let a = artist {
                Section {
                    HStack(spacing: 16) {
                        ArtworkView(url: a.avatarURL, cornerRadius: 60).frame(width: 120)
                        VStack(alignment: .leading) {
                            Text(a.name).font(.title.bold())
                            if let bio = a.bio, !bio.isEmpty { Text(bio).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                        }
                    }
                }
                if !a.topTracks.isEmpty {
                    Section("Populaires") {
                        ForEach(Array(a.topTracks.enumerated()), id: \.element.id) { i, track in
                            Button { player.play(a.topTracks, startAt: i) } label: { TrackRow(track: track) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                shelf("Albums", a.albums)
                shelf("Singles et EP", a.singles)
                shelf("Compilations", a.compilations)
            }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .navigationTitle(artist?.name ?? "")
        .task {
            do { artist = try await CatalogClient.shared.artist(id: artistId) }
            catch { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder
    private func shelf(_ title: String, _ releases: [Release]) -> some View {
        if !releases.isEmpty {
            Section(title) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(releases) { r in
                            NavigationLink(value: r) { ReleaseCard(release: r) }.buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}
