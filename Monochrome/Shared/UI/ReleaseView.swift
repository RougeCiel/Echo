import MonochromeKit
import SwiftUI

struct ReleaseView: View {
    @Environment(PlayerController.self) private var player
    let releaseId: String
    var preview: Release?
    @State private var release: Release?
    @State private var error: String?
    @State private var sources: [ReleaseMatching.Ranked]?

    private var shown: Release? { release ?? preview }

    var body: some View {
        List {
            if let r = shown {
                header(r)
                Section {
                    ForEach(Array(r.tracks.enumerated()), id: \.element.id) { i, track in
                        Button { player.play(r.tracks, startAt: i) } label: {
                            TrackRow(track: track, number: track.trackNumber ?? i + 1)
                        }
                        .buttonStyle(.plain)
                    }
                } footer: {
                    if let label = r.label { Text(label).font(.caption) }
                }
            }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .navigationTitle(shown?.title ?? "")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await load() }
    }

    @ViewBuilder
    private func header(_ r: Release) -> some View {
        Section {
            HStack(alignment: .bottom, spacing: 20) {
                ArtworkView(url: r.artworkURL, cornerRadius: 10).frame(maxWidth: 220)
                VStack(alignment: .leading, spacing: 8) {
                    Text(r.title).font(.title2.bold())
                    Text(r.artistLine).font(.headline).foregroundStyle(.secondary)
                    Text([r.year.map(String.init), r.trackCount.map { "\($0) titres" }].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                    sourceBadge
                    Button {
                        if let tracks = release?.tracks, !tracks.isEmpty { player.play(tracks) }
                    } label: { Label("Lire", systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent)
                        .disabled(release?.tracks.isEmpty ?? true)
                }
            }
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private var sourceBadge: some View {
        if let sources {
            if let best = sources.first {
                let p = best.candidate.parsed
                Label("\(sources.count) source\(sources.count > 1 ? "s" : "") · \(p.format.rawValue.uppercased())\(p.bitDepth.map { " \($0) bits" } ?? "") · \(best.candidate.seeders) seeders",
                      systemImage: "antenna.radiowaves.left.and.right")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Label("Aucune source torrent", systemImage: "antenna.radiowaves.left.and.right.slash")
                    .font(.caption).foregroundStyle(.orange)
            }
        } else if release != nil {
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Recherche de sources…") }
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func load() async {
        do {
            let r = try await CatalogClient.shared.release(id: releaseId)
            release = r
            sources = await SourceResolver.shared.candidates(for: r)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
