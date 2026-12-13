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
    private var inFlight: [String: Task<CGImage?, Never>] = [:]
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
        if let running = inFlight[key] { return await running.value }
        let source = ArtworkSizing.url(url, size: size)
        let session = self.session
        let task = Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let (data, _) = try? await session.data(from: source) else { return nil }
            return Self.decode(data, maxPixels: size)
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image { memory.setObject(Box(image), forKey: key as NSString, cost: image.bytesPerRow * image.height) }
        return image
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
            // Shown even when the task was cancelled meanwhile (a re-layout):
            // the body only uses it while the key still matches.
            guard let image else { return }
            withAnimation(.easeInOut(duration: fade)) { loaded = (key, image) }
        }
    }
}
