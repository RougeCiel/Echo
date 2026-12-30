import Foundation

/// What was heard, month by month, for the listening recap: time heard (in
/// total, per track, per hour of the day, per day), and the listens that
/// count (past half the track or 30 seconds). Kept on the device.
public struct ListeningStats: Codable, Equatable, Sendable {
    public struct Month: Codable, Equatable, Sendable {
        /// Seconds heard.
        public var seconds: TimeInterval = 0
        /// Listens per track id.
        public var plays: [String: Int] = [:]
        /// Seconds heard per track id.
        public var trackSeconds: [String: TimeInterval] = [:]
        /// Seconds heard per hour of the day (0–23).
        public var hours: [TimeInterval] = Array(repeating: 0, count: 24)
        /// The days of the month something was heard.
        public var days: Set<Int> = []
        /// Seconds per track id that a DJ transition left out: the listener
        /// did not skip them. Never part of the time heard.
        public var mixedOut: [String: TimeInterval]?

        public init() {}
    }

    /// By month, "2026-12".
    public private(set) var months: [String: Month] = [:]
    /// The tracks heard, by id: what the recap shows of them.
    public private(set) var tracks: [String: Track] = [:]
    /// When counting started; earlier months come from the history.
    public private(set) var since: Date?
    /// The history was added once, at the first start.
    public private(set) var seeded = false

    public init() {}

    /// A listen counts past this much of `duration` heard.
    public static func threshold(for duration: TimeInterval) -> TimeInterval {
        duration > 0 ? min(30, duration / 2) : 30
    }

    // MARK: Recording

    /// Time heard of `track`, at `date`.
    public mutating func heard(_ track: Track, seconds: TimeInterval, at date: Date, calendar: Calendar = .current) {
        guard seconds > 0 else { return }
        if since == nil { since = date }
        remember(track)
        let key = Self.monthKey(date, calendar: calendar)
        var month = months[key] ?? Month()
        month.seconds += seconds
        month.trackSeconds[track.id, default: 0] += seconds
        month.hours[calendar.component(.hour, from: date)] += seconds
        month.days.insert(calendar.component(.day, from: date))
        months[key] = month
    }

    /// One listen of `track`, at `date`.
    public mutating func countPlay(_ track: Track, at date: Date, calendar: Calendar = .current) {
        remember(track)
        let key = Self.monthKey(date, calendar: calendar)
        var month = months[key] ?? Month()
        month.plays[track.id, default: 0] += 1
        month.days.insert(calendar.component(.day, from: date))
        months[key] = month
    }

    /// What a DJ transition left out of `track` (its start, or its end).
    public mutating func mixedOut(_ track: Track, seconds: TimeInterval, at date: Date, calendar: Calendar = .current) {
        guard seconds > 0 else { return }
        remember(track)
        let key = Self.monthKey(date, calendar: calendar)
        var month = months[key] ?? Month()
        month.mixedOut = (month.mixedOut ?? [:]).merging([track.id: seconds], uniquingKeysWith: +)
        months[key] = month
    }

    /// The history says when a track started, not how long it was heard:
    /// a long DJ set counts this much at most.
    public static let seededListenLimit: TimeInterval = 10 * 60

    /// The plays of the library's history from before counting started, once:
    /// each a listen of the whole track, or of 10 minutes of a longer one.
    public mutating func seed(from history: [HistoryEntry], calendar: Calendar = .current) {
        guard !seeded else { return }
        seeded = true
        for entry in history where since.map({ entry.playedAt < $0 }) ?? true {
            let date = entry.playedAt
            let track = entry.track
            let seconds = min(track.duration, Self.seededListenLimit)
            remember(track)
            let key = Self.monthKey(date, calendar: calendar)
            var month = months[key] ?? Month()
            month.plays[track.id, default: 0] += 1
            month.seconds += seconds
            month.trackSeconds[track.id, default: 0] += seconds
            month.hours[calendar.component(.hour, from: date)] += seconds
            month.days.insert(calendar.component(.day, from: date))
            months[key] = month
        }
    }

    /// Forgets everything, the history included (it is not added again).
    public mutating func reset() {
        self = ListeningStats()
        seeded = true
    }

    private mutating func remember(_ track: Track) {
        // The latest copy: it may have gained a cover since.
        if tracks[track.id] == nil || (tracks[track.id]?.artworkURL == nil && track.artworkURL != nil) {
            tracks[track.id] = track
        }
    }

    // MARK: Reading

    public enum Period: Hashable, Sendable {
        case month(year: Int, month: Int)
        case year(Int)
        case all
    }

    /// The periods with something heard: months newest first, then years.
    public var monthsHeard: [(year: Int, month: Int)] {
        months.keys.compactMap(Self.parse).sorted { ($0.year, $0.month) > ($1.year, $1.month) }
    }

    public var yearsHeard: [Int] {
        Array(Set(monthsHeard.map(\.year))).sorted(by: >)
    }

    public func summary(_ period: Period) -> ListeningSummary {
        let keys = months.keys.filter { key in
            guard let (year, month) = Self.parse(key) else { return false }
            switch period {
            case .month(let y, let m): return y == year && m == month
            case .year(let y): return y == year
            case .all: return true
            }
        }
        var summary = ListeningSummary()
        var plays: [String: Int] = [:]
        var trackSeconds: [String: TimeInterval] = [:]
        for key in keys.sorted() {
            guard let month = months[key] else { continue }
            summary.seconds += month.seconds
            summary.days += month.days.count
            summary.byMonth.append((key, month.seconds))
            for h in 0..<24 { summary.hours[h] += month.hours[h] }
            for (id, n) in month.plays { plays[id, default: 0] += n }
            for (id, s) in month.trackSeconds { trackSeconds[id, default: 0] += s }
        }
        summary.plays = plays.values.reduce(0, +)

        let ids = Set(plays.keys).union(trackSeconds.keys)
        summary.topTracks = ids.compactMap { id in
            tracks[id].map { ListeningSummary.Ranked(item: $0, plays: plays[id] ?? 0, seconds: trackSeconds[id] ?? 0) }
        }
        .filter { $0.plays > 0 }
        .sorted { ($0.plays, $0.seconds) > ($1.plays, $1.seconds) }

        // Artists by time heard, credited to the first artist of each track.
        var artists: [String: ListeningSummary.Ranked<ArtistRef>] = [:]
        for id in ids {
            guard let track = tracks[id], let artist = track.artists.first, !artist.name.isEmpty else { continue }
            let key = artist.id.isEmpty ? "name:" + TextNormalizer.normalize(artist.name) : artist.id
            var ranked = artists[key] ?? ListeningSummary.Ranked(item: artist, plays: 0, seconds: 0)
            ranked.plays += plays[id] ?? 0
            ranked.seconds += trackSeconds[id] ?? 0
            artists[key] = ranked
        }
        summary.topArtists = artists.values
            .filter { $0.seconds > 0 || $0.plays > 0 }
            .sorted { ($0.seconds, $0.plays) > ($1.seconds, $1.plays) }
        return summary
    }

    // MARK: Keys

    static func monthKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    static func parse(_ key: String) -> (year: Int, month: Int)? {
        let parts = key.split(separator: "-")
        guard parts.count == 2, let y = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        return (y, m)
    }

    // MARK: Disk

    public static func load(from url: URL) -> ListeningStats {
        guard let data = try? Data(contentsOf: url),
              let stats = try? JSONDecoder().decode(ListeningStats.self, from: data) else { return ListeningStats() }
        return stats
    }

    public func save(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

/// A period of the recap, added up.
public struct ListeningSummary: Sendable {
    public struct Ranked<Item: Sendable>: Sendable {
        public var item: Item
        public var plays: Int
        public var seconds: TimeInterval
    }

    public var seconds: TimeInterval = 0
    public var plays = 0
    /// Days with something heard.
    public var days = 0
    public var topTracks: [Ranked<Track>] = []
    public var topArtists: [Ranked<ArtistRef>] = []
    /// Seconds heard per hour of the day.
    public var hours: [TimeInterval] = Array(repeating: 0, count: 24)
    /// Seconds heard per month ("2026-12"), oldest first.
    public var byMonth: [(month: String, seconds: TimeInterval)] = []

    public init() {}

    public var minutes: Int { Int((seconds / 60).rounded()) }
    public var isEmpty: Bool { seconds < 60 && plays == 0 }

    /// The part of the day heard the most.
    public enum DayPart: String, CaseIterable, Sendable {
        case night = "La nuit", morning = "Le matin", afternoon = "L'après-midi", evening = "Le soir"
        public var hours: Range<Int> {
            switch self {
            case .night: return 0..<6
            case .morning: return 6..<12
            case .afternoon: return 12..<18
            case .evening: return 18..<24
            }
        }
    }

    public func seconds(in part: DayPart) -> TimeInterval { part.hours.reduce(0) { $0 + hours[$1] } }

    public var favouriteDayPart: DayPart? {
        guard seconds > 0 else { return nil }
        return DayPart.allCases.max { self.seconds(in: $0) < self.seconds(in: $1) }
    }
}

extension ListeningStats {
    /// Below this, a song was given up on rather than heard.
    static let droppedShare = 0.4

    /// How much of a song is heard on average, 0…1, over all its ids; nil
    /// when nothing tells. A song left before its listen counted is one try.
    /// What a DJ transition left out was not on offer: not counted against it.
    func heardShare(of ids: [String]) -> Double? {
        var seconds = 0.0, whole = 0.0
        for id in ids {
            guard let track = tracks[id], track.duration > 0 else { continue }
            var plays = 0, heard = 0.0, mixedOut = 0.0
            for month in months.values {
                plays += month.plays[id] ?? 0
                heard += month.trackSeconds[id] ?? 0
                mixedOut += month.mixedOut?[id] ?? 0
            }
            // A few seconds: queued past, not listened to.
            guard heard >= 5 else { continue }
            seconds += heard
            whole += max(heard, Double(max(1, plays)) * track.duration - mixedOut)
        }
        return whole > 0 ? min(1, seconds / whole) : nil
    }

    /// These numbers with another device's added: what both heard.
    public func adding(_ other: ListeningStats) -> ListeningStats {
        var out = self
        for (key, theirs) in other.months {
            var month = out.months[key] ?? Month()
            month.seconds += theirs.seconds
            month.plays.merge(theirs.plays, uniquingKeysWith: +)
            month.trackSeconds.merge(theirs.trackSeconds, uniquingKeysWith: +)
            for h in month.hours.indices where theirs.hours.indices.contains(h) { month.hours[h] += theirs.hours[h] }
            month.days.formUnion(theirs.days)
            if let left = theirs.mixedOut { month.mixedOut = (month.mixedOut ?? [:]).merging(left, uniquingKeysWith: +) }
            out.months[key] = month
        }
        for (id, track) in other.tracks where out.tracks[id] == nil || (out.tracks[id]?.artworkURL == nil && track.artworkURL != nil) {
            out.tracks[id] = track
        }
        if let since = other.since { out.since = min(out.since ?? since, since) }
        return out
    }
}
