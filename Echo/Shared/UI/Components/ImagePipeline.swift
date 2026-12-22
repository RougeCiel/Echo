import Foundation
import ImageIO
import EchoKit
import SwiftUI

/// Cover art for the views: fetched at the size shown (`ArtworkSizing`),
/// decoded and downsampled off the main thread, and kept decoded in memory,
/// so a page shown again draws its covers at once instead of loading them.
@MainActor
final class ImagePipeline {
    static let shared = ImagePipeline()

    private final class Box { let image: CGImage; init(_ image: CGImage) { self.image = image } }
    private let memory = NSCache<NSString, Box>()
    /// A download and how many views still wait for it: when the last one
    /// goes (its row scrolled away), the download is cancelled.
    private var inFlight: [String: (task: Task<CGImage?, Never>, waiters: Int)] = [:]
    private let session: URLSession

    private init() {
        memory.totalCostLimit = 96 * 1024 * 1024
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 16 * 1024 * 1024, diskCapacity: 256 * 1024 * 1024)
        config.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: config)
    }

    private static func key(_ url: URL, _ size: Int) -> String { "\(size)|\(url.absoluteString)" }

    /// Already decoded: drawn without a placeholder.
    func cached(_ url: URL, size: Int) -> CGImage? {
        memory.object(forKey: Self.key(url, size) as NSString)?.image
    }

    /// The largest smaller size already decoded: drawn, scaled up, while
    /// `size` loads (the mini player's cover under the full player's).
    func cached(_ url: URL, below size: Int) -> CGImage? {
        for bucket in ArtworkSizing.buckets.reversed() where bucket < size {
            if let image = cached(url, size: bucket) { return image }
        }
        return nil
    }

    func image(_ url: URL, size: Int) async -> CGImage? {
        let key = Self.key(url, size)
        if let hit = memory.object(forKey: key as NSString) { return hit.image }
        let task: Task<CGImage?, Never>
        if let running = inFlight[key] {
            task = running.task
            inFlight[key]?.waiters += 1
        } else {
            let source = ArtworkSizing.url(url, size: size)
            let session = self.session
            task = Task.detached(priority: .userInitiated) { () -> CGImage? in
                var data = await Self.cover(from: source, session: session)
                // Some covers exist in the larger sizes only.
                if data == nil, size < 250, !Task.isCancelled {
                    data = await Self.cover(from: ArtworkSizing.url(url, size: 250), session: session)
                }
                guard let data, !Task.isCancelled else { return nil }
                return Self.decode(data, maxPixels: size)
            }
            inFlight[key] = (task, 1)
        }
        let image = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor in self.leave(key, task) }
        }
        // Done (or cancelled): a later request starts afresh.
        if inFlight[key]?.task == task { inFlight[key] = nil }
        if let image { memory.setObject(Box(image), forKey: key as NSString, cost: image.bytesPerRow * image.height) }
        return image
    }

    /// A view stopped waiting: the download stops with the last one.
    private func leave(_ key: String, _ task: Task<CGImage?, Never>) {
        #if os(tvOS)
        // As before on Apple TV: a shelf's covers load on, focused away or not.
        return
        #else
        guard let entry = inFlight[key], entry.task == task else { return }
        if entry.waiters > 1 {
            inFlight[key]?.waiters -= 1
        } else {
            inFlight[key] = nil
            task.cancel()
        }
        #endif
    }

    /// The picture's data. A cover the catalog does not have answers with a
    /// redirect to its own light placeholder (named after the MD5 of no
    /// data): nil, for the views' dark one to show.
    nonisolated private static func cover(from url: URL, session: URLSession) async -> Data? {
        guard let (data, response) = try? await session.data(from: url),
              response.url?.absoluteString.contains("/d41d8cd98f00b204e9800998ecf8427e/") != true else { return nil }
        return data
    }

    /// Decoded now (not at first draw) and no larger than `maxPixels`.
    nonisolated private static func decode(_ data: Data, maxPixels: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }
}

/// A cover filling its frame: from memory at once when already loaded,
/// else faded in once loaded. `placeholder` until then.
struct CachedImage<Placeholder: View>: View {
    let url: URL?
    let size: Int
    var fade: Double = 0.25
    @ViewBuilder var placeholder: Placeholder
    @State private var loaded: (key: String, image: CGImage)?

    private var key: String { "\(size)|\(url?.absoluteString ?? "")" }

    var body: some View {
        let image = loaded?.key == key ? loaded?.image : url.flatMap { ImagePipeline.shared.cached($0, size: size) }
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
                    .transition(.opacity)
            } else {
                placeholder
            }
        }
        .task(id: key) {
            guard let url else { return }
            let key = self.key
            // Loaded since this body ran (by another view of the same cover): show it.
            if let hit = ImagePipeline.shared.cached(url, size: size) {
                if loaded?.key != key { loaded = (key, hit) }
                return
            }
            let image = await ImagePipeline.shared.image(url, size: size)
            // The body only uses it while the key still matches. A row
            // scrolled away cancels its download when no other view waits
            // for it (`ImagePipeline.leave`), and gets nil; on Apple TV the
            // download goes on and the image is still stored.
            guard let image else { return }
            withAnimation(.easeInOut(duration: fade)) { loaded = (key, image) }
        }
    }
}
