import EchoKit
import Foundation

/// The shared folder's side of the synchronisation: a folder the listener
/// picked in Files or the Finder (iCloud Drive, Dropbox, Google Drive…),
/// where each device keeps one file (`SyncSnapshot.fileName`) and reads the
/// others'. No entitlement needed: the folder is the listener's choice.
enum FolderSync {
    struct Read {
        /// Files new or changed since `known`.
        var snapshots: [SyncSnapshot] = []
        /// Each file's date, to skip it next time while it has not changed.
        var dates: [String: Date] = [:]
        var error: String?
    }

    /// The other devices' files changed since `known` (by device id).
    static func read(folder: URL, ownId: String, known: [String: Date]) -> Read {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        var out = Read()
        var coordinationError: NSError?
        var listing: [URL] = []
        NSFileCoordinator().coordinate(readingItemAt: folder, options: [], error: &coordinationError) { url in
            listing = (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.contentModificationDateKey], options: [])) ?? []
        }
        if coordinationError != nil, listing.isEmpty {
            out.error = "Le dossier partagé est inaccessible. Choisissez-le à nouveau."
            return out
        }
        for url in listing {
            var name = url.lastPathComponent
            // Not on this device yet (iCloud Drive): asked for, read next time.
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                name = String(name.dropFirst().dropLast(".icloud".count))
                if SyncSnapshot.deviceId(fromFileName: name) != nil {
                    try? FileManager.default.startDownloadingUbiquitousItem(at: url.deletingLastPathComponent().appendingPathComponent(name))
                }
                continue
            }
            guard let id = SyncSnapshot.deviceId(fromFileName: name), id != ownId else { continue }
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            out.dates[id] = date
            if known[id] == date { continue }
            var data: Data?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: nil) { data = try? Data(contentsOf: $0) }
            if let data, let snapshot = SyncSnapshot.decode(data) {
                out.snapshots.append(snapshot)
            } else {
                // Half written, or from a newer version: tried again next time.
                out.dates[id] = nil
            }
        }
        return out
    }

    /// Writes this device's file.
    static func write(_ data: Data, deviceId: String, to folder: URL) -> String? {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let target = folder.appendingPathComponent(SyncSnapshot.fileName(deviceId: deviceId))
        var failure: String?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { url in
            do { try data.write(to: url, options: .atomic) } catch { failure = "Écriture impossible dans le dossier partagé." }
        }
        if coordinationError != nil { return "Écriture impossible dans le dossier partagé." }
        return failure
    }

    // MARK: Bookmark

    /// What keeps access to the folder across launches.
    static func bookmark(for folder: URL) -> Data? {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        return try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// The folder again, and a fresh bookmark when the old one went stale.
    static func resolve(_ bookmark: Data) -> (url: URL, refreshed: Data?)? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        return (url, stale ? Self.bookmark(for: url) : nil)
    }

    /// « iCloud Drive › Echo »: where the folder is, as the listener knows it.
    static func displayName(of folder: URL) -> String {
        let parts = folder.standardizedFileURL.pathComponents
        if let i = parts.firstIndex(of: "com~apple~CloudDocs") {
            return (["iCloud Drive"] + parts[(i + 1)...]).joined(separator: " › ")
        }
        if let i = parts.firstIndex(of: "CloudStorage"), parts.count > i + 1 {
            // ~/Library/CloudStorage/Dropbox, GoogleDrive-…, OneDrive-…
            let provider = parts[i + 1].components(separatedBy: "-").first ?? parts[i + 1]
            return ([provider] + parts[(i + 2)...]).joined(separator: " › ")
        }
        return parts.suffix(2).joined(separator: " › ")
    }
}
