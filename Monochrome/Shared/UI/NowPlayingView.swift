import MonochromeKit
import SwiftUI

/// Compact player docked at the bottom (iOS / macOS).
struct NowPlayingBar: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        if let track = player.current {
            HStack(spacing: 12) {
                ArtworkView(url: track.artworkURL, cornerRadius: 4).frame(width: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).font(.subheadline).lineLimit(1)
                    Text(player.phase == .playing || player.phase == .paused ? track.artistLine : player.phase.label)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if player.phase.isLoading { ProgressView().controlSize(.small) }
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title3)
                }
                .buttonStyle(.plain)
                .disabled(player.phase.isLoading)
                Button { player.next() } label: { Image(systemName: "forward.fill").font(.title3) }
                    .buttonStyle(.plain)
                    .disabled(!player.hasNext)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            #if os(tvOS)
            .background(.regularMaterial)
            #else
            .background(.bar)
            #endif
        }
    }
}

/// Full player: cover, progress, controls, torrent health, queue.
struct NowPlayingView: View {
    @Environment(PlayerController.self) private var player
    @State private var scrubbing: Double?

    var body: some View {
        if let track = player.current {
            ScrollView {
                VStack(spacing: 20) {
                    ArtworkView(url: track.artworkURL, cornerRadius: 12)
                        .frame(maxWidth: 420)
                        .shadow(radius: 12)
                    VStack(spacing: 4) {
                        Text(track.title).font(.title2.bold()).multilineTextAlignment(.center)
                        Text(track.artistLine).foregroundStyle(.secondary)
                    }
                    progress
                    controls
                    sourceInfo
                    queueList
                }
                .padding()
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
        } else {
            ContentUnavailableView("Rien en lecture", systemImage: "music.note",
                                   description: Text("Lance un album depuis la recherche."))
        }
    }

    private var progress: some View {
        VStack(spacing: 4) {
            #if os(tvOS)
            ProgressView(value: min(player.elapsed, max(player.duration, 1)), total: max(player.duration, 1))
            #else
            Slider(value: Binding(get: { scrubbing ?? player.elapsed },
                                  set: { scrubbing = $0 }),
                   in: 0...max(player.duration, 1)) { editing in
                if !editing, let s = scrubbing { player.seek(to: s); scrubbing = nil }
            }
            .disabled(player.phase != .playing && player.phase != .paused)
            #endif
            HStack {
                Text(Format.duration(scrubbing ?? player.elapsed))
                Spacer()
                Text(player.phase.isLoading || isFailed ? player.phase.label : "")
                Spacer()
                Text(Format.duration(player.duration))
            }
            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private var isFailed: Bool { if case .failed = player.phase { return true } else { return false } }

    private var controls: some View {
        HStack(spacing: 40) {
            Button { player.previous() } label: { Image(systemName: "backward.fill") }
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 56))
            }
            .disabled(player.phase.isLoading)
            Button { player.next() } label: { Image(systemName: "forward.fill") }
                .disabled(!player.hasNext)
        }
        .font(.title)
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var sourceInfo: some View {
        if let source = player.sourceName {
            let s = player.streamStatus
            VStack(spacing: 2) {
                Label(source, systemImage: "antenna.radiowaves.left.and.right").lineLimit(1)
                Text("\(s.seeds) seeds · \(s.peers) pairs · \(Format.speed(s.downloadSpeed)) · \(Int(s.totalProgress * 100)) %")
                    .monospacedDigit()
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var queueList: some View {
        if player.queue.count > 1 {
            VStack(alignment: .leading, spacing: 8) {
                Text("File d'attente").font(.headline)
                ForEach(Array(player.queue.enumerated()), id: \.offset) { i, t in
                    Button { player.playAt(i) } label: { TrackRow(track: t, showsArtwork: false, number: i + 1) }
                        .buttonStyle(.plain)
                }
            }
        }
    }
}
