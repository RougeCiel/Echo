#if !os(tvOS)
import Foundation
import MonochromeKit
import SwiftUI
import UniformTypeIdentifiers

/// A downloaded release copied out of the app (Files, Finder): one folder
/// "Artist - Album (Year)", tracks named "03 Title.flac", tagged from the
/// catalog with the cover (FLAC, MP3), and the cover next to them. The app's
/// own files stay as they are (they are linked to the stream cache).
enum DownloadExporter {
    /// Writes the export into a temporary folder and returns it.
    static func prepare(_ offline: OfflineRelease) async throws -> URL {
        let cover: Data? = if let url = offline.release.artworkURL {
            try? await URLSession.shared.data(from: url).0
        } else {
            nil
        }
        let source = DownloadManager.directory
        return try await Task.detached(priority: .userInitiated) {
            try write(offline, from: source, cover: cover)
        }.value
    }

    nonisolated static func write(_ offline: OfflineRelease, from source: URL, cover: Data?) throws -> URL {
        let fm = FileManager.default
        // Not in tmp: the exporter writes its own copy there under the same name.
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let root = caches.appendingPathComponent("Monochrome/Export-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent(OfflineFileNames.exportFolder(offline.release), isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let release = offline.release
        let discs = release.discCount ?? Set(offline.tracks.compactMap(\.track.discNumber)).count
        var copiedImages = Set<String>()
        for item in offline.tracks {
            let file = source.appendingPathComponent(item.path)
            if item.range != nil {
                // A disc image and its sheet, copied once as they are.
                guard copiedImages.insert(item.path).inserted else { continue }
                try? fm.copyItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
                let cue = file.deletingPathExtension().appendingPathExtension("cue")
                if fm.fileExists(atPath: cue.path) { try? fm.copyItem(at: cue, to: folder.appendingPathComponent(cue.lastPathComponent)) }
                continue
            }
            let destination = folder.appendingPathComponent(
                OfflineFileNames.exportFile(item.track, ext: file.pathExtension, discCount: max(1, discs)))
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            let tags = AudioTagWriter.Tags(track: item.track, release: release)
            try AudioTagWriter.tagged(data, tags: tags, cover: cover).write(to: destination)
        }
        if let cover {
            let ext = AudioTagWriter.coverMime(cover) == "image/png" ? "png" : "jpg"
            try? cover.write(to: folder.appendingPathComponent("cover.\(ext)"))
        }
        return folder
    }
}

/// A folder handed to `fileExporter` (read lazily from disk).
struct ExportFolder: FileDocument {
    static var readableContentTypes: [UTType] { [.folder] }
    let url: URL
    init(url: URL) { self.url = url }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { try FileWrapper(url: url) }
}
#endif
