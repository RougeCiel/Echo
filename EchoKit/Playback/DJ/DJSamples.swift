import Accelerate
import Foundation

/// An array of samples whose memory goes back to the system the moment it is
/// let go. The heap keeps large freed blocks for later: a few transitions of
/// a minute of audio each held 300 MB that nothing used any more.
/// A value like `[Float]`, copied only when shared and written to.
struct DJSamples: RandomAccessCollection, MutableCollection, AccelerateMutableBuffer, ExpressibleByArrayLiteral {
    private final class Pages {
        let base: UnsafeMutablePointer<Float>
        /// Samples that fit. Pages never written to cost nothing.
        let capacity: Int
        private let bytes: Int

        /// Zeros.
        init(_ wanted: Int) {
            let page = Int(getpagesize())
            bytes = Swift.max(1, (wanted * MemoryLayout<Float>.stride + page - 1) / page) * page
            capacity = bytes / MemoryLayout<Float>.stride
            guard let raw = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0), raw != MAP_FAILED else {
                fatalError("no memory for \(bytes) bytes")
            }
            base = raw.bindMemory(to: Float.self, capacity: capacity)
        }

        deinit { munmap(base, bytes) }
    }

    /// Whether the system would give `bytes` more: asked before a transition,
    /// for a refusal then can only stop the app. Not written to, they cost nothing.
    static func hasRoom(_ bytes: Int) -> Bool {
        guard let raw = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0), raw != MAP_FAILED else { return false }
        munmap(raw, bytes)
        return true
    }

    private var pages: Pages?
    private(set) var count = 0

    init() {}
    init(arrayLiteral elements: Float...) { self.init(elements) }

    init(zeros count: Int) {
        guard count > 0 else { return }
        pages = Pages(count)
        self.count = count
    }

    init(_ x: some AccelerateBuffer<Float>) {
        self.init()
        append(x)
    }

    var startIndex: Int { 0 }
    var endIndex: Int { count }

    subscript(i: Int) -> Float {
        get {
            precondition(i >= 0 && i < count)
            return pages!.base[i]
        }
        set {
            precondition(i >= 0 && i < count)
            own(count)
            pages!.base[i] = newValue
        }
    }

    func withUnsafeBufferPointer<R>(_ body: (UnsafeBufferPointer<Float>) throws -> R) rethrows -> R {
        try withExtendedLifetime(pages) { try body(UnsafeBufferPointer(start: $0?.base, count: count)) }
    }

    mutating func withUnsafeMutableBufferPointer<R>(_ body: (inout UnsafeMutableBufferPointer<Float>) throws -> R) rethrows -> R {
        if count > 0 { own(count) }
        return try withExtendedLifetime(pages) {
            var all = UnsafeMutableBufferPointer(start: $0?.base, count: count)
            return try body(&all)
        }
    }

    func withContiguousStorageIfAvailable<R>(_ body: (UnsafeBufferPointer<Float>) throws -> R) rethrows -> R? {
        try withUnsafeBufferPointer(body)
    }

    /// What a slice of it is written through: without it, vDSP stops the app.
    mutating func withContiguousMutableStorageIfAvailable<R>(_ body: (inout UnsafeMutableBufferPointer<Float>) throws -> R) rethrows -> R? {
        try withUnsafeMutableBufferPointer(body)
    }

    /// Room for that many, so that appending does not move what is there.
    mutating func reserve(_ capacity: Int) { own(capacity) }

    mutating func append(_ x: some AccelerateBuffer<Float>) {
        guard x.count > 0 else { return }
        let old = count
        // Half as much again at least: appended piece by piece, it moves seldom.
        if old + x.count > pages?.capacity ?? 0 { own(Swift.max(old + x.count, old * 3 / 2)) } else { own(old) }
        x.withUnsafeBufferPointer { pages!.base.advanced(by: old).update(from: $0.baseAddress!, count: $0.count) }
        count = old + x.count
    }

    /// Forgets what comes after the first `most`.
    mutating func keep(_ most: Int) { count = Swift.min(count, Swift.max(0, most)) }

    /// Alone on pages with room for `capacity`.
    private mutating func own(_ capacity: Int) {
        if pages != nil, isKnownUniquelyReferenced(&pages), pages!.capacity >= capacity { return }
        let new = Pages(Swift.max(capacity, count))
        if let pages, count > 0 { new.base.update(from: pages.base, count: count) }
        pages = new
    }
}
