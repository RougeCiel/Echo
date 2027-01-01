import EchoKit
import SwiftUI

/// Releases kept on the device, and the ones downloading. A downloaded
/// release plays from its files, without network.
struct DownloadsView: View {
    @Environment(PlayerController.self) private var player
    @State private var downloads = DownloadManager.shared
    @State private var confirmRemoveAll = false
    /// The album whose « Supprimer » waits for a yes: its files cannot come
    /// back without network.
    @State private var pendingRemoval: OfflineRelease?
    #if !os(tvOS)
    @State private var exportFolder: ExportFolder?
    @State private var showExporter = false
    @State private var exporting: String?
    @State private var exportError: String?
    #endif

    #if os(tvOS)
    private static let emptyMessage = "Aucun album sur l'appareil. Sur la page d'un album, sélectionnez Télécharger pour l'écouter sans réseau."
    #elseif os(macOS)
    private static let emptyMessage = "Sur la page d'un album, cliquez sur Télécharger pour l'écouter sans réseau."
    #else
    private static let emptyMessage = "Sur la page d'un album, touchez Télécharger pour l'écouter sans réseau."
    #endif

    var body: some View {
            List {
                #if os(tvOS)
                // The page's title in the page: the bar's floats, faded, over it.
                TVPageTitle("Téléchargés")
                    .accessibilityAddTraits(.isHeader)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                #endif
                if !downloads.jobs.isEmpty {
                    Section {
                        ForEach(downloads.jobs) { job in
                            JobRow(job: job) { downloads.cancel(job.id) } retry: { downloads.download(job.release, only: job.only) }
                                .pageRowInsets()
                                .monoRow()
                        }
                    } header: { header("En cours") }
                }
                #if os(tvOS)
                onDevice
                #else
                // Nothing kept: no section, a message over the page instead.
                if !downloads.library.releases.isEmpty { onDevice }
                #endif
                if !downloads.library.releases.isEmpty {
                    Section {
                        Button("Tout supprimer", role: .destructive) { confirmRemoveAll = true }
                            .pageRowInsets()
                            .monoRow()
                    }
                }
            }
            #if !os(tvOS)
            .scrollContentBackground(.hidden)
            #endif
            .background(Mono.background.ignoresSafeArea())
            #if !os(tvOS)
            .overlay {
                if downloads.jobs.isEmpty && downloads.library.releases.isEmpty {
                    MonoMessage(symbol: "arrow.down.circle", title: "Rien hors ligne", message: Self.emptyMessage)
                }
            }
            #endif
            .monoNavigationTitle("Téléchargés")
            .inlineTitleOnPad()
            .settingsTitleEdge()
            .confirmationDialog("Supprimer tous les téléchargements ?", isPresented: $confirmRemoveAll, titleVisibility: .visible) {
                Button("Tout supprimer", role: .destructive) { downloads.removeAll() }
            } message: {
                Text("Les albums ne seront plus disponibles sans réseau.")
            }
            #if !os(tvOS)
            .fileExporter(isPresented: $showExporter, document: exportFolder, contentType: .folder,
                          defaultFilename: exportFolder?.url.lastPathComponent) { result in
                if case .failure(let error) = result { exportError = error.localizedDescription }
                finishExport()
            }
            .alert("Export impossible", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(exportError ?? "")
            }
            #endif
    }

    /// The albums kept, and what they weigh.
    private var onDevice: some View {
        Section {
            #if os(tvOS)
            if downloads.library.releases.isEmpty {
                Text(Self.emptyMessage)
                    .foregroundStyle(Mono.mutedForeground)
                    // Something to focus on the page: with the focus
                    // on the tab bar, BACK left the app.
                    .monoReadableBlock()
                    // Room for the focus ring, which would cover the header.
                    .pageRowInsets(vertical: 28)
                    .monoRow()
            }
            #endif
            ForEach(downloads.library.releases) { offline in
                Button { player.play(offline.playableTracks) } label: { OfflineRow(offline: offline).libraryRowLabel() }
                    #if os(tvOS)
                    .libraryListRow()
                    #else
                    .buttonStyle(.plain)
                    .pageRowInsets()
                    #endif
                    .contextMenu {
                        Button { player.playShuffled(offline.playableTracks) } label: { Label("Aléatoire", systemImage: "shuffle") }
                        FlowMenuItem(tracks: offline.playableTracks)
                        #if !os(tvOS)
                        Button { export(offline) } label: { Label("Exporter…", systemImage: "square.and.arrow.up") }
                            .disabled(exporting != nil)
                        #endif
                        #if os(tvOS)
                        Button(role: .destructive) { downloads.remove(offline.id) } label: { Label("Supprimer", systemImage: "trash") }
                        #else
                        Button(role: .destructive) { pendingRemoval = offline } label: { Label("Supprimer", systemImage: "trash") }
                        #endif
                    }
                    #if !os(tvOS)
                    // No full swipe: asked first, as « Tout supprimer ».
                    .swipeActions(allowsFullSwipe: false) {
                        Button(role: .destructive) { pendingRemoval = offline } label: { Label("Supprimer", systemImage: "trash") }
                            // The app's tint, white, hid the symbol.
                            .tint(.red)
                    }
                    // On the row: on iPad its popover points at the album.
                    .confirmationDialog("Supprimer « \(offline.release.title) » de l'appareil ?",
                                        isPresented: Binding(get: { pendingRemoval?.id == offline.id },
                                                             set: { if !$0 { pendingRemoval = nil } }),
                                        titleVisibility: .visible) {
                        Button("Supprimer", role: .destructive) { downloads.remove(offline.id) }
                    } message: {
                        Text("L'album ne sera plus disponible sans réseau.")
                    }
                    #endif
                    .monoRow()
            }
        } header: {
            header("Sur l'appareil")
        } footer: {
            #if !os(tvOS)
            if let exporting {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Préparation de « \(exporting) »…") }
                    .foregroundStyle(Mono.mutedForeground)
            }
            #endif
            if !downloads.library.releases.isEmpty {
                Text("\(Format.number(downloads.library.releases.count)) album\(downloads.library.releases.count > 1 ? "s" : "") · \(Format.bytes(downloads.library.totalBytes))")
                    .foregroundStyle(Mono.mutedForeground)
            }
        }
    }

    #if !os(tvOS)
    /// Tags copies of the release's files, then asks where to put the folder.
    private func export(_ offline: OfflineRelease) {
        exporting = offline.release.title
        Task {
            do {
                let url = try await DownloadExporter.prepare(offline)
                exportFolder = ExportFolder(url: url)
                showExporter = true
            } catch {
                exportError = error.localizedDescription
            }
            exporting = nil
        }
    }

    private func finishExport() {
        if let url = exportFolder?.url { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        exportFolder = nil
    }
    #endif

    private func header(_ text: String) -> some View {
        Text(text).font(MonoFont.eyebrow).textCase(.uppercase).foregroundStyle(Mono.mutedForeground)
            .libraryHeaderInsets()
    }
}

private extension View {
    /// tvOS: a row's content at the page's margins (the List keeps to the
    /// safe area). Mac: the same, less what its List already adds. Nothing
    /// on iOS.
    @ViewBuilder
    func pageRowInsets(vertical: CGFloat = 8) -> some View {
        #if os(tvOS)
        listRowInsets(EdgeInsets(top: vertical, leading: Metrics.pagePadding, bottom: vertical, trailing: Metrics.pagePadding))
        #elseif os(macOS)
        listRowInsets(EdgeInsets(top: vertical, leading: 16, bottom: vertical, trailing: 16))
        #else
        self
        #endif
    }
}

private struct OfflineRow: View {
    let offline: OfflineRelease

    var body: some View {
        HStack(spacing: 12 * Metrics.scale) {
            ArtworkView(url: offline.release.artworkURL, cornerRadius: 4)
                .frame(width: 48 * Metrics.scale, height: 48 * Metrics.scale)
            VStack(alignment: .leading, spacing: 2) {
                Text(offline.release.title).monoLinkForeground(Mono.foreground).lineLimit(1)
                Text("\(offline.release.artistLine) · \(Format.titles(offline.tracks.count)) · \(Format.bytes(offline.bytes))")
                    .font(MonoFont.secondary)
                    .monoMutedLinkForeground()
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.down.circle.fill").monoMutedLinkForeground()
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
                    .monoIconLabel("Réessayer")
            }
            Button(action: cancel) { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .monoIconLabel(failed ? "Retirer" : "Annuler")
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
                .labelStyle(CompactLabelStyle(iconOnly: iconOnly && !isDownloading(status)))
        }
        .monoSecondaryButtonStyle()
        .monoIconLabel(accessibility(status))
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

    static func label(for job: DownloadManager.Job) -> String {
        switch job.state {
        case .queued: return "En file d'attente"
        case .waitingForPlayback: return "Reprend quand cet album est libre"
        case .searching where job.torrentName == YouTubeSource.sourceName: return "Recherche sur \(YouTubeSource.sourceName)…"
        case .searching: return "Recherche d'une source…"
        case .connecting(let peers): return peers > 0 ? "Connexion · \(peers) pairs" : "Connexion aux pairs…"
        case .downloading where job.torrentName == YouTubeSource.sourceName:
            // Track by track, each in a few seconds: no meaningful speed.
            return (["\(Int(job.progress * 100)) %"] + (job.bytes > 0 ? [Format.bytes(job.bytes)] : []) + [YouTubeSource.sourceName]).joined(separator: " · ")
        case .downloading:
            let size = job.totalBytes.map { " de \(Format.bytes($0))" } ?? (job.bytes > 0 ? " · \(Format.bytes(job.bytes))" : "")
            return "\(Int(job.progress * 100)) %\(size)" + (job.speed > 0 ? " · \(Format.speed(job.speed))" : "") + (job.device.map { " · \($0)" } ?? "")
        case .failed(let message): return message
        }
    }
}

/// A playlist's (or the liked tracks') button: downloads the tracks not yet
/// kept, each from its album's torrent (only its file); shows how many are
/// kept, cancels while some are queued.
struct TracksDownloadButton: View {
    let tracks: [Track]
    /// Icon only (a phone), except the count once some are kept or queued.
    var iconOnly = false
    @State private var downloads = DownloadManager.shared
    @State private var confirmCancel = false

    /// Those with an album to download from: an imported song the catalog
    /// lacks plays from YouTube or SoundCloud, and is not kept.
    private var downloadable: [Track] { tracks.filter { $0.releaseId != nil } }

    var body: some View {
        let tracks = downloadable
        let status = downloads.status(of: tracks)
        let complete = !tracks.isEmpty && status.kept == tracks.count
        Button {
            if status.pending > 0 { confirmCancel = true } else if !complete { downloads.download(tracks: tracks) }
        } label: {
            Group {
                if status.pending > 0 {
                    Label("\(status.kept)/\(tracks.count)", systemImage: "stop.circle").monospacedDigit()
                } else if complete {
                    Label("Téléchargé", systemImage: "checkmark.circle.fill")
                } else if status.failed {
                    Label("Réessayer", systemImage: "exclamationmark.arrow.circlepath")
                } else {
                    Label(status.kept > 0 ? "\(status.kept)/\(tracks.count)" : "Télécharger", systemImage: "arrow.down.circle")
                        .monospacedDigit()
                }
            }
            .labelStyle(CompactLabelStyle(iconOnly: iconOnly && status.pending == 0 && status.kept == 0))
        }
        .monoSecondaryButtonStyle()
        .disabled(tracks.isEmpty || complete)
        .monoIconLabel(accessibility(status, complete: complete))
        .confirmationDialog("Arrêter le téléchargement ?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Arrêter", role: .destructive) { downloads.cancel(tracks: tracks) }
        } message: {
            Text("Les titres déjà téléchargés restent sur l'appareil.")
        }
    }

    private func accessibility(_ status: (kept: Int, pending: Int, failed: Bool), complete: Bool) -> String {
        let tracks = downloadable
        if complete { return "Tous les titres sont téléchargés" }
        if status.pending > 0 { return "\(status.kept) titres sur \(tracks.count) téléchargés, arrêter" }
        return status.kept > 0 ? "\(status.kept) titres sur \(tracks.count) téléchargés, télécharger les autres" : "Télécharger"
    }
}
