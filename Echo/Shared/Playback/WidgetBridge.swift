#if os(iOS)
import EchoKit
import UIKit
import WidgetKit

/// Keeps the Now Playing widget in step with the player.
@MainActor
enum WidgetBridge {
    private static var last: (id: String?, playing: Bool)?
    private static var thumbs: [URL: Data] = [:]

    static func update(track: Track?, isPlaying: Bool) {
        if let last, last.id == track?.id, last.playing == isPlaying { return }
        last = (track?.id, isPlaying)
        guard let track else {
            if NowPlayingSnapshot.save(nil) { reload() }
            return
        }
        func write(_ artwork: Data?) {
            guard last?.id == track.id else { return }
            let snapshot = NowPlayingSnapshot(title: track.title, artist: track.artistLine, album: track.releaseTitle,
                                              isPlaying: isPlaying, artwork: artwork)
            if NowPlayingSnapshot.save(snapshot) { reload() }
        }
        guard let url = track.artworkURL else { return write(nil) }
        if let hit = thumbs[url] { return write(hit) }
        Task {
            var data: Data?
            if let (raw, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: raw) {
                // Widgets have a small memory budget: a 300 pt cover is plenty.
                let size = CGSize(width: 300, height: 300)
                data = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
                    .jpegData(compressionQuality: 0.8)
                thumbs[url] = data
            }
            write(data)
        }
    }

    /// At launch: controls the system failed to draw (after an update) get
    /// another chance.
    static func refreshControls() {
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadAllControls()
        }
    }

    private static func reload() {
        WidgetCenter.shared.reloadTimelines(ofKind: NowPlayingSnapshot.widgetKind)
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadControls(ofKind: ControlKinds.playPause)
        }
    }
}
#endif
