import CoreGraphics
import EchoKit
import SwiftUI

/// The colour of a cover, for the washes drawn behind it (the tinted cards and
/// backgrounds of Apple Music): its vivid pixels averaged, then brought to a
/// brightness where white type stays readable on it.
struct ArtworkColor: Equatable, Sendable {
    let hue: Double
    let saturation: Double
    let brightness: Double

    var color: Color { Color(hue: hue, saturation: saturation, brightness: brightness) }

    /// The same hue, darker (the far end of a gradient).
    func shade(_ factor: Double) -> Color {
        Color(hue: hue, saturation: min(1, saturation * 1.08), brightness: brightness * factor)
    }

    /// Neutral, for a cover still loading or with no colour at all.
    static let neutral = ArtworkColor(hue: 0, saturation: 0, brightness: 0.2)
}

/// Covers' colours, computed once per cover from the image pipeline's copy.
@MainActor
final class ArtworkPalette {
    static let shared = ArtworkPalette()

    private var cache: [URL: ArtworkColor] = [:]
    private var inFlight: [URL: Task<ArtworkColor?, Never>] = [:]
    /// Small: only the colour matters, and this size is often already cached.
    private static let sampleSize = 120

    func cached(_ url: URL) -> ArtworkColor? { cache[url] }

    func color(for url: URL) async -> ArtworkColor? {
        if let hit = cache[url] { return hit }
        if let running = inFlight[url] { return await running.value }
        let task = Task<ArtworkColor?, Never> {
            guard let image = await ImagePipeline.shared.image(url, size: Self.sampleSize) else { return nil }
            return await Task.detached(priority: .utility) { Self.dominant(in: image) }.value
        }
        inFlight[url] = task
        let color = await task.value
        inFlight[url] = nil
        if let color {
            if cache.count > 600 { cache.removeAll(keepingCapacity: true) }
            cache[url] = color
        }
        return color
    }

    /// The cover drawn at 16 × 16, each pixel weighted by how vivid it is
    /// (saturated and lit), so a red title on a grey photo still gives red.
    nonisolated static func dominant(in image: CGImage) -> ArtworkColor? {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }

        var r = 0.0, g = 0.0, b = 0.0, weight = 0.0
        var plainR = 0.0, plainG = 0.0, plainB = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let pr = Double(pixels[i]) / 255, pg = Double(pixels[i + 1]) / 255, pb = Double(pixels[i + 2]) / 255
            plainR += pr; plainG += pg; plainB += pb
            let hsb = hsb(pr, pg, pb)
            let w = hsb.s * hsb.s * hsb.b
            r += pr * w; g += pg * w; b += pb * w; weight += w
        }
        let count = Double(side * side)
        // Almost no colour (black and white photo, grey sleeve): a neutral tone.
        guard weight > count * 0.02 else {
            let lum = (plainR + plainG + plainB) / (3 * count)
            return ArtworkColor(hue: 0, saturation: 0, brightness: min(max(lum, 0.16), 0.3))
        }
        let mean = hsb(r / weight, g / weight, b / weight)
        return ArtworkColor(hue: mean.h,
                            saturation: min(max(mean.s, 0.35), 0.8),
                            brightness: min(max(mean.b, 0.38), 0.55))
    }

    nonisolated static func hsb(_ r: Double, _ g: Double, _ b: Double) -> (h: Double, s: Double, b: Double) {
        let maxC = max(r, g, b), minC = min(r, g, b), delta = maxC - minC
        var h = 0.0
        if delta > 0 {
            if maxC == r { h = (g - b) / delta + (g < b ? 6 : 0) }
            else if maxC == g { h = (b - r) / delta + 2 }
            else { h = (r - g) / delta + 4 }
            h /= 6
        }
        return (h, maxC == 0 ? 0 : delta / maxC, maxC)
    }
}

/// Hands `content` the colour of the cover at `url`, animated in once known
/// (neutral until then).
struct ArtworkTinted<Content: View>: View {
    let url: URL?
    @ViewBuilder var content: (ArtworkColor) -> Content
    @State private var loaded: (url: URL, color: ArtworkColor)?

    private var tint: ArtworkColor {
        guard let url else { return .neutral }
        if let loaded, loaded.url == url { return loaded.color }
        return ArtworkPalette.shared.cached(url) ?? .neutral
    }

    var body: some View {
        content(tint)
            .animation(.easeInOut(duration: 0.45), value: tint)
            .task(id: url) {
                guard let url, ArtworkPalette.shared.cached(url) == nil,
                      let color = await ArtworkPalette.shared.color(for: url) else { return }
                loaded = (url, color)
            }
    }
}
