import MonochromeKit
import SwiftUI

/// Releases kept on the device, and the ones downloading. A downloaded
/// release plays from its files, without network.
struct DownloadsView: View {
    @Environment(PlayerController.self) private var player
    @State private var downloads = DownloadManager.shared
    @State private var confirmRemoveAll = false

    var body: some View {
        NavigationStack {
            List {
                if !downloads.jobs.isEmpty {
                    Section {
                        ForEach(downloads.jobs) { job in
                            JobRow(job: job) { downloads.cancel(job.id) } retry: { downloads.download(job.release) }
                                .monoRow()
                        }
                    } header: { header("En cours") }
                }
                Section {
                    if downloads.library.releases.isEmpty {
                        Text("Ta bibliothèque est vide. Sur la page d'un album, touche Télécharger pour l'écouter sans réseau.")
                            .foregroundStyle(Mono.mutedForeground)
                            .monoRow()
                    }
                    ForEach(downloads.library.releases) { offline in
                        Button { player.play(offline.playableTracks) } label: { OfflineRow(offline: offline) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button { player.playShuffled(offline.playableTracks) } label: { Label("Aléatoire", systemImage: "shuffle") }
                                Button(role: .destructive) { downloads.remove(offline.id) } label: { Label("Supprimer", systemImage: "trash") }
                            }
                            #if !os(tvOS)
                            .swipeActions {
                                Button(role: .destructive) { downloads.remove(offline.id) } label: { Label("Supprimer", systemImage: "trash") }
                            }
                            #endif
                            .monoRow()
                    }
                } header: {
                    header("Sur l'appareil")
                } footer: {
                    if !downloads.library.releases.isEmpty {
                        Text("\(downloads.library.releases.count) album\(downloads.library.releases.count > 1 ? "s" : "") · \(ByteCountFormatter.string(fromByteCount: downloads.library.totalBytes, countStyle: .file))")
                            .foregroundStyle(Mono.mutedForeground)
                    }
                }
                if !downloads.library.releases.isEmpty {
                    Section {
                        Button("Tout supprimer", role: .destructive) { confirmRemoveAll = true }
                            .monoRow()
                    }
                }
            }
            #if !os(tvOS)
            .scrollContentBackground(.hidden)
            #endif
            .background(Mono.background.ignoresSafeArea())
            .navigationTitle("Bibliothèque")
            .confirmationDialog("Supprimer tous les téléchargements ?", isPresented: $confirmRemoveAll, titleVisibility: .visible) {
                Button("Tout supprimer", role: .destructive) { downloads.removeAll() }
            } message: {
                Text("Les albums ne seront plus disponibles sans réseau.")
            }
        }
    }

    private func header(_ text: String) -> some View {
        Text(text).font(MonoFont.eyebrow).textCase(.uppercase).foregroundStyle(Mono.mutedForeground)
    }
}

private struct OfflineRow: View {
    let offline: OfflineRelease

    var body: some View {
        HStack(spacing: 12 * Metrics.scale) {
            ArtworkView(url: offline.release.artworkURL, cornerRadius: 4)
                .frame(width: 48 * Metrics.scale, height: 48 * Metrics.scale)
            VStack(alignment: .leading, spacing: 2) {
                Text(offline.release.title).foregroundStyle(Mono.foreground).lineLimit(1)
                Text("\(offline.release.artistLine) · \(Format.titles(offline.tracks.count)) · \(ByteCountFormatter.string(fromByteCount: offline.bytes, countStyle: .file))")
                    .font(MonoFont.secondary)
                    .foregroundStyle(Mono.mutedForeground)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(Mono.mutedForeground)
        }
        .contentShape(Rectangle())
    }
}

private struct JobRow: View {
    let job: DownloadManager.Job
    let cancel: () -> Void
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 12 * Metrics.scale) {
            ArtworkView(url: job.release.artworkURL, cornerRadius: 4)
                .frame(width: 48 * Metrics.scale, height: 48 * Metrics.scale)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.release.title).foregroundStyle(Mono.foreground).lineLimit(1)
                Text(DownloadButton.label(for: job))
                    .font(MonoFont.secondary)
                    .foregroundStyle(failed ? Mono.warning : Mono.mutedForeground)
                    .lineLimit(2)
                if job.state == .downloading {
                    ProgressView(value: job.progress).tint(Mono.foreground)
                }
            }
            Spacer(minLength: 0)
            if failed {
                Button(action: retry) { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Réessayer")
            }
            Button(action: cancel) { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .accessibilityLabel(failed ? "Retirer" : "Annuler")
        }
    }

    private var failed: Bool {
        if case .failed = job.state { return true }
        return false
    }
}

/// The album page's button: download, progress, or downloaded (removable).
struct DownloadButton: View {
    let release: Release
    /// Icon only (a phone's album page), except the percentage while downloading.
    var iconOnly = false
    @State private var downloads = DownloadManager.shared
    @State private var confirmRemove = false

    var body: some View {
        let status = downloads.status(of: release.id)
        Button {
            switch status {
            case .none: downloads.download(release)
            case .pending(.failed, _): downloads.download(release)
            case .pending: downloads.cancel(release.id)
            case .done: confirmRemove = true
            }
        } label: {
            label(status)
                .labelStyle(DownloadLabelStyle(iconOnly: iconOnly && !isDownloading(status)))
        }
        .monoSecondaryButtonStyle()
        .accessibilityLabel(accessibility(status))
        .confirmationDialog("Supprimer « \(release.title) » de l'appareil ?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Supprimer", role: .destructive) { downloads.remove(release.id) }
        }
    }

    private func isDownloading(_ status: DownloadManager.Status) -> Bool {
        if case .pending(.downloading, _) = status { return true }
        return false
    }

    private func accessibility(_ status: DownloadManager.Status) -> String {
        switch status {
        case .none: return "Télécharger"
        case .pending(.failed, _): return "Réessayer le téléchargement"
        case .pending(_, let p): return "Téléchargement \(Int(p * 100)) %, annuler"
        case .done: return "Téléchargé, supprimer"
        }
    }

    @ViewBuilder
    private func label(_ status: DownloadManager.Status) -> some View {
            switch status {
            case .none:
                Label("Télécharger", systemImage: "arrow.down.circle")
            case .pending(.failed, _):
                Label("Réessayer", systemImage: "exclamationmark.arrow.circlepath")
            case .pending(.downloading, let progress):
                Label("\(Int(progress * 100)) %", systemImage: "stop.circle")
                    .monospacedDigit()
            case .pending:
                Label("En attente", systemImage: "stop.circle")
            case .done:
                Label("Téléchargé", systemImage: "checkmark.circle.fill")
            }
    }

    private struct DownloadLabelStyle: LabelStyle {
        let iconOnly: Bool
        func makeBody(configuration: Configuration) -> some View {
            if iconOnly { Label(configuration).labelStyle(.iconOnly) } else { Label(configuration) }
        }
    }

    static func label(for job: DownloadManager.Job) -> String {
        switch job.state {
        case .queued: return "En file d'attente"
        case .waitingForPlayback: return "Reprend après la lecture de cet album"
        case .searching: return "Recherche d'une source…"
        case .connecting(let peers): return peers > 0 ? "Connexion · \(peers) pairs" : "Connexion aux pairs…"
        case .downloading: return "\(Int(job.progress * 100)) % · \(Format.speed(job.speed))"
        case .failed(let message): return message
        }
    }
}
