import Foundation
import MediaPlayer
#if canImport(UIKit)
import UIKit
typealias PlatformImage = UIImage
#else
import AppKit
typealias PlatformImage = NSImage
#endif

/// Loads cover art for the Now Playing center (SwiftUI views use AsyncImage).
@MainActor
final class ArtworkLoader {
    static let shared = ArtworkLoader()
    private var cache: [URL: MPMediaItemArtwork] = [:]

    func nowPlayingArtwork(for url: URL?, completion: @escaping @MainActor (MPMediaItemArtwork?) -> Void) {
        guard let url else { return completion(nil) }
        if let hit = cache[url] { return completion(hit) }
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = PlatformImage(data: data) else { return completion(nil) }
            let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            cache[url] = artwork
            completion(artwork)
        }
    }
}
