import Foundation

/// Repeat and shuffle for the play queue: which track comes next, and how
/// shuffling reorders the queue around the current track.
public enum RepeatMode: String, CaseIterable, Sendable {
    case off, all, one

    /// Off → all → one → off, like the web app's button.
    public var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

public enum QueueOrder {
    /// The index that follows `index` when a track ends by itself. Repeat one
    /// replays it; repeat all wraps around to the start. nil: the queue ends.
    public static func next(after index: Int, count: Int, repeat mode: RepeatMode) -> Int? {
        guard count > 0, index >= 0, index < count else { return nil }
        if mode == .one { return index }
        if index + 1 < count { return index + 1 }
        return mode == .all ? 0 : nil
    }

    /// The indices that will play after `index`, in order, at most `limit`
    /// (each once; none for repeat one, which replays the same track).
    public static func upcoming(after index: Int, count: Int, repeat mode: RepeatMode, limit: Int) -> [Int] {
        guard mode != .one else { return [] }
        var out: [Int] = []
        var i = index
        while out.count < limit, let n = next(after: i, count: count, repeat: mode), n != index, !out.contains(n) {
            out.append(n)
            i = n
        }
        return out
    }

    /// The index the "next" button goes to: repeat one does not hold it on the
    /// same track, only repeat all wraps around.
    public static func skip(after index: Int, count: Int, repeat mode: RepeatMode) -> Int? {
        next(after: index, count: count, repeat: mode == .one ? .all : mode)
    }

    /// Shuffles `items` and keeps the one at `current` first, so playback goes on
    /// where it is. Returns the new order and the current item's new index (0).
    public static func shuffled<T>(_ items: [T], keeping current: Int?,
                                   using generator: inout some RandomNumberGenerator) -> (items: [T], current: Int?) {
        guard let current, items.indices.contains(current) else {
            return (items.shuffled(using: &generator), nil)
        }
        var rest = items
        let kept = rest.remove(at: current)
        rest.shuffle(using: &generator)
        return ([kept] + rest, 0)
    }

    /// Shuffles only the items after `current`, as shuffle turned on while
    /// a queue plays: those already played stay behind the current one, so
    /// "previous" still goes back to them and they do not come round again.
    public static func shuffledUpcoming<T>(_ items: [T], after current: Int?,
                                           using generator: inout some RandomNumberGenerator) -> [T] {
        guard let current, items.indices.contains(current) else { return items.shuffled(using: &generator) }
        return Array(items[...current]) + items[(current + 1)...].shuffled(using: &generator)
    }

    /// Puts back the order from before shuffling, keeping only the items still
    /// queued and appending any added since. Returns the current item's index
    /// in the restored order.
    public static func unshuffled<T, ID: Hashable>(_ items: [T], original: [T], current: Int?,
                                                   id: (T) -> ID) -> (items: [T], current: Int?) {
        let present = Set(items.map(id))
        var restored = original.filter { present.contains(id($0)) }
        let restoredIDs = Set(restored.map(id))
        restored += items.filter { !restoredIDs.contains(id($0)) }
        guard let current, items.indices.contains(current) else { return (restored, nil) }
        let currentID = id(items[current])
        return (restored, restored.firstIndex { id($0) == currentID })
    }
}
