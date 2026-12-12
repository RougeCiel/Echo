import Foundation

/// Cover art at the size it is shown: Deezer's CDN serves any square size
/// (a 120 px cover is about 4 KB, the 1000 px one the API gives 76 KB).
public enum ArtworkSizing {
    /// The sizes requested, so that views of close sizes share one image.
    public static let buckets = [120, 250, 500, 1000]

    /// The smallest bucket holding `pixels`.
    public static func bucket(for pixels: CGFloat) -> Int {
        buckets.first { CGFloat($0) >= pixels } ?? buckets[buckets.count - 1]
    }

    /// `url` at `size` pixels when its host resizes on request; else `url`.
    public static func url(_ url: URL, size: Int) -> URL {
        guard url.host?.hasSuffix("dzcdn.net") == true else { return url }
        let last = url.lastPathComponent
        // "1000x1000-000000-80-0-0.jpg"
        guard let x = last.firstIndex(of: "x"), let dash = last.firstIndex(of: "-"), x < dash,
              Int(last[..<x]) != nil, Int(last[last.index(after: x)..<dash]) != nil else { return url }
        return url.deletingLastPathComponent().appendingPathComponent("\(size)x\(size)" + last[dash...])
    }
}
