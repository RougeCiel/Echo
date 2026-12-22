import CoreGraphics
import Foundation
import Vision

/// Where the faces are in an artist's photo, for the band at the top of their
/// page to show them. Found on the device (Vision), once per photo.
@MainActor
enum PhotoFaces {
    /// Fractions of the photo's height, from its top.
    struct Span: Equatable {
        /// Around every face, hair included.
        let top, bottom: CGFloat
        /// The eyes of the largest one.
        let eyes: CGFloat
    }

    /// nil: looked for, none found.
    private static var known: [URL: Span?] = [:]

    static func find(in url: URL) async -> Span? {
        if let span = known[url] { return span }
        guard let image = await ImagePipeline.shared.image(url, size: 250) else { return nil }
        let span = await Task.detached(priority: .userInitiated) { detect(in: image) }.value
        known[url] = .some(span)
        return span
    }

    private nonisolated static func detect(in image: CGImage) -> Span? {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        do {
            try handler.perform([request])
        } catch {
            // The newest detector does not always start (the simulator); the
            // one before it does.
            request.revision = VNDetectFaceRectanglesRequestRevision2
            try? handler.perform([request])
        }
        // Vision counts from the bottom.
        let faces = (request.results ?? []).map(\.boundingBox).map { (top: 1 - $0.maxY, bottom: 1 - $0.minY) }
        guard let largest = faces.max(by: { $0.bottom - $0.top < $1.bottom - $1.top }),
              let first = faces.min(by: { $0.top < $1.top }),
              let bottom = faces.map(\.bottom).max() else { return nil }
        return Span(top: max(0, first.top - (first.bottom - first.top) * 0.25), bottom: bottom,
                    eyes: largest.top + (largest.bottom - largest.top) * 0.28)
    }

    /// Whether every face fits the clear part of a band `shown` high.
    nonisolated static func fits(_ span: Span?, side: CGFloat, shown: CGFloat) -> Bool {
        guard let span else { return false }
        return (span.bottom - span.top) * side <= shown * 0.7
    }

    /// How much of the photo's top a band `shown` high leaves out, for a
    /// square photo of `side`: every face within its clear part, or the eyes
    /// when they are too large. Without a face, the upper part.
    /// `fitting`: whether every face fits, decided at rest: pulled down, the
    /// band grows and the photo would jump from one framing to the other.
    nonisolated static func offset(_ span: Span?, side: CGFloat, shown: CGFloat, fitting: Bool) -> CGFloat {
        let hidden = max(0, side - shown)
        guard let span else { return hidden * 0.08 }
        let middle = fitting ? (span.top + span.bottom) / 2 : span.eyes
        // A little of the edge always goes: some photos have a frame.
        let edge = min(side * 0.02, hidden / 2)
        return min(max(middle * side - shown * 0.42, edge), hidden - edge)
    }
}
