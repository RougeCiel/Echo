import XCTest
@testable import EchoKit

/// The inputs of a mix, built by hand: a library, stats and settings at a
/// fixed date, in a fixed time zone.
struct MixWorld {
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Paris")!
        return c
    }()

    static func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    var now: Date
    var library = UserLibrary()
    var stats = ListeningStats()
    var settings = TasteSettings()
    var related: [String: [ArtistSummary]] = [:]
    var genreNames: [String: String] = [:]
    var unavailable: Set<String> = []
    var removed: Set<String> = []
    var tempos: [String: TrackTempo] = [:]
    var shown: [String: [Int]] = [:]

    init(now: Date = MixWorld.date(2026, 12, 13)) { self.now = now }

    /// `times` listens, an hour apart (each its own history entry), the
    /// last `ago` seconds before now. Oldest first: the history merges a
    /// replay recorded within 30 minutes after an entry.
    mutating func play(_ t: Track, times: Int = 1, ago: TimeInterval = 3600, history: Bool = true) {
        for i in (0..<times).reversed() {
            let at = now.addingTimeInterval(-ago - Double(i) * 3600)
            stats.countPlay(t, at: at, calendar: Self.calendar)
            if history { library.recordPlay(t, at: at) }
        }
    }

    var context: MixContext {
        MixContext(library: library, stats: stats, settings: settings,
                   profile: TasteEngine.profile(library, settings, stats: stats, now: now), related: related, genreNames: genreNames,
                   unavailable: unavailable, removed: removed, now: now, calendar: Self.calendar,
                   tempos: tempos, shown: shown)
    }
}

func mixTrack(_ id: String, artist: String = "a", title: String? = nil, release: String? = nil,
              duration: TimeInterval = 200, explicit: Bool = false, number: Int? = nil,
              guests: [String] = []) -> Track {
    Track(id: id, title: title ?? "Song \(id)", artists: ([artist] + guests).map { ArtistRef(id: $0, name: "Artist \($0)") },
          releaseId: release ?? "r-\(id)", duration: duration, explicit: explicit, trackNumber: number,
          releaseTitle: "Release \(release ?? id)")
}

func songKey(_ t: Track) -> String { TextNormalizer.songKey(title: t.title, artist: t.primaryArtist) }
