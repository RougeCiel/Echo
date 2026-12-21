import Foundation

/// Changes the listener makes to the play queue: play next, add to the
/// queue, reorder and remove what is to come. The current track never moves,
/// so the track loading or playing keeps its place.
public enum QueueEdit {
    /// Where "play next" inserts: right after the current track, at the start
    /// when nothing plays.
    public static func nextSlot(current: Int?) -> Int { (current ?? -1) + 1 }

    /// Where "add to queue" inserts: after the tracks to come, but before
    /// those autoplay appended (they follow whatever the listener queued).
    public static func laterSlot<T>(in queue: [T], current: Int?, isAutoplay: (T) -> Bool) -> Int {
        let start = max(nextSlot(current: current), 0)
        guard start < queue.count else { return queue.count }
        return (start..<queue.count).first { isAutoplay(queue[$0]) } ?? queue.count
    }

    /// Where tracks inserted at `slot` of a shuffled queue go in the order
    /// shuffle restores: right after the track that precedes them.
    public static func originalSlot<T, ID: Hashable>(for slot: Int, in queue: [T], original: [T],
                                                     id: (T) -> ID) -> Int {
        guard slot > 0, queue.indices.contains(slot - 1) else { return 0 }
        let before = id(queue[slot - 1])
        return original.firstIndex { id($0) == before }.map { $0 + 1 } ?? original.count
    }

    /// The queue without the copies still to come (after `current`) of the
    /// items `matches` picks: "play next" or "add to queue" on a track
    /// already queued moves it instead of queueing it twice. The current one
    /// and those played stay.
    public static func removingUpcoming<T>(_ queue: [T], current: Int?, where matches: (T) -> Bool) -> [T] {
        let first = nextSlot(current: current)
        return queue.enumerated().filter { !($0.offset >= first && matches($0.element)) }.map(\.element)
    }

    /// Moves `source` to before `destination` (List's onMove offsets), only
    /// among the tracks after `current`; nil when that would touch the
    /// current track or those before it.
    public static func move<T>(_ queue: [T], from source: IndexSet, to destination: Int, current: Int?) -> [T]? {
        let first = nextSlot(current: current)
        guard !source.isEmpty, source.allSatisfy({ $0 >= first && $0 < queue.count }),
              destination >= first, destination <= queue.count else { return nil }
        let moved = source.map { queue[$0] }
        var rest: [T] = []
        var target = destination
        for (i, item) in queue.enumerated() {
            if source.contains(i) {
                if i < destination { target -= 1 }
            } else {
                rest.append(item)
            }
        }
        rest.insert(contentsOf: moved, at: target)
        return rest
    }

    /// Removes the tracks at `offsets` that come after `current`.
    public static func remove<T>(_ queue: [T], at offsets: IndexSet, current: Int?) -> [T] {
        let first = nextSlot(current: current)
        return queue.enumerated().filter { !(offsets.contains($0.offset) && $0.offset >= first) }.map(\.element)
    }

    /// The order to restore after shuffle, with as many of each track as the
    /// queue still has: a removed track goes from it too.
    public static func trimmed<T, ID: Hashable>(_ original: [T], toMatch queue: [T], id: (T) -> ID) -> [T] {
        var left: [ID: Int] = [:]
        for item in queue { left[id(item), default: 0] += 1 }
        var out: [T] = []
        for item in original.reversed() {
            let key = id(item)
            guard let n = left[key], n > 0 else { continue }
            left[key] = n - 1
            out.append(item)
        }
        return out.reversed()
    }
}
