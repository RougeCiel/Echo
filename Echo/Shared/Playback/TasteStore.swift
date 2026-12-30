import EchoKit
import Foundation
import Observation

/// The listener's tastes: the settings (picks, hidden artists, skips, genres
/// learned), saved next to the library, and the profile worked out from them
/// and the library by `TasteEngine`. Everything stays on the device; the
/// catalog is only asked for the genre of a release or an artist.
@MainActor
@Observable
final class TasteStore {
    static let shared = TasteStore()

    private(set) var settings: TasteSettings
    /// Artists played from SoundCloud or YouTube sets, found in the catalog
    /// by name (`NamedArtists`), kept in named-artists.json.
    private(set) var named: [String: NamedArtists.Entry]

    @ObservationIgnored private let url: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var cached: (key: Key, profile: TasteProfile)?
    @ObservationIgnored private var learning = false
    @ObservationIgnored private var naming = false

    init(url: URL = TasteStore.defaultURL) {
        self.url = url
        settings = TasteSettings.load(from: url)
        named = (try? Data(contentsOf: Self.namedURL(url)))
            .flatMap { try? JSONDecoder().decode([String: NamedArtists.Entry].self, from: $0) } ?? [:]
    }

    private nonisolated static func namedURL(_ url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("named-artists.json")
    }

    nonisolated static let defaultURL: URL =
        LibraryStore.defaultURL.deletingLastPathComponent().appendingPathComponent("taste.json")

    // MARK: Profile

    /// What the profile depends on. The time is in it, by quarters of a day:
    /// this morning's plays fade by tonight.
    private struct Key: Equatable {
        let history: Int, lastPlay: Date?
        let liked: Int, lastLike: Date?
        let saved: Int, followed: Int
        let playlists: Int, lastPlaylist: Date?
        /// An import may only bring its songs' dates.
        let dated: Int
        let day: Int
        let settings: TasteSettings
        let named: [String: NamedArtists.Entry]
    }

    /// Worked out again only when the library, the settings or the day changed.
    var profile: TasteProfile {
        let library = LibraryStore.shared.library
        let now = Date()
        let key = Key(history: library.history.count, lastPlay: library.history.first?.playedAt,
                      liked: library.likedTracks.count, lastLike: library.likedTracks.first?.addedAt,
                      saved: library.savedReleases.count, followed: library.followedArtists.count,
                      playlists: library.playlists.count, lastPlaylist: library.playlists.map(\.updatedAt).max(),
                      dated: library.playlists.reduce(0) { $0 + ($1.addedDates?.count ?? 0) },
                      day: Int(now.timeIntervalSince1970 / 21_600), settings: settings, named: named)
        if let cached, cached.key == key { return cached.profile }
        // What was played in Echo says how far to trust what an import brought.
        let profile = TasteEngine.profile(library, settings, stats: StatsStore.shared.stats, now: now)
            .adding(named, from: library, settings: settings, now: now)
        cached = (key, profile)
        return profile
    }

    /// Too little to go on: the home page invites the listener to pick tastes.
    var invitesSetup: Bool {
        !settings.setupDone && settings.genres.isEmpty && profile.artists.count < 3
    }

    /// Looks for the artists known by name only, the most played first: 12 at
    /// most each time, up to 4 requests each. What fails is asked again.
    func learnNames() async {
        guard !naming else { return }
        naming = true
        defer { naming = false }
        let names = NamedArtists.toFind(LibraryStore.shared.library, known: named)
        guard !names.isEmpty else { return }
        let circle = NamedArtists.circle(profile)
        var found: [String: NamedArtists.Entry] = [:]
        for name in names {
            guard !Task.isCancelled else { break }
            if let entry = try? await NamedArtists.find(name, circle: circle, catalog: Catalog.shared) {
                found[NamedArtists.key(name)] = entry
            }
        }
        guard !found.isEmpty else { return }
        // At once: each change works the profile out again.
        named.merge(found) { _, new in new }
        if let data = try? JSONEncoder().encode(named) { try? data.write(to: Self.namedURL(url), options: .atomic) }
    }

    /// The artists similar to those found by name, by artist id.
    var namedRelated: [String: [ArtistSummary]] {
        Dictionary(named.values.compactMap { e in
            e.artist.map { ($0.id, e.related.map { ArtistSummary(id: $0.id, name: $0.name) }) }
        }) { a, _ in a }
    }

    // MARK: Changes

    func toggle(genre id: String) { choose { $0.toggle(genre: id) } }
    func toggle(artist: ArtistRef, genre: String? = nil) { choose { $0.toggle(artist: artist, genre: genre) } }
    func hide(_ artist: ArtistRef) { choose { $0.hide(artist) } }
    func unhide(_ id: String) { choose { $0.unhide(id) } }
    func finishSetup() { choose { $0.setupDone = true } }
    func reset() { choose { $0.reset() } }

    /// When the listener last changed a choice (picks, hidden artists): the
    /// latest choices win a synchronisation. What is learned does not count.
    private(set) var choicesChangedAt: Date? = UserDefaults.standard.object(forKey: "taste.choicesChangedAt") as? Date

    /// Another device's choices, newer than these.
    func adoptChoices(of other: TasteSettings, changedAt: Date) {
        update { $0.adoptChoices(of: other) }
        setChoicesChanged(changedAt)
    }

    private func choose(_ change: (inout TasteSettings) -> Void) {
        update(change)
        setChoicesChanged(Date())
        SyncCenter.shared.localChanged()
    }

    private func setChoicesChanged(_ date: Date) {
        choicesChangedAt = date
        UserDefaults.standard.set(date, forKey: "taste.choicesChangedAt")
    }

    /// A track left in its first seconds by the listener (next pressed).
    func recordSkip(_ track: Track) {
        // Direct sources (DJ sets…) say nothing about a catalog artist.
        guard !track.id.contains(":") else { return }
        update { $0.recordSkip(track) }
    }

    private func update(_ change: (inout TasteSettings) -> Void) {
        change(&settings)
        scheduleSave()
    }

    // MARK: Genres

    /// Asks the catalog the genre of the releases and artists that weigh
    /// most and are not placed yet: 24 releases and 8 artists at most per
    /// call, a few requests at a time (Deezer allows 50 per 5 s). What fails
    /// is asked again next time.
    func learnGenres() async {
        guard !learning else { return }
        learning = true
        defer { learning = false }
        let library = LibraryStore.shared.library
        let releases = TasteEngine.releasesToClassify(library, settings, limit: 24)
        var learned: [(String, String?)] = []
        for chunk in releases.chunks(of: 4) {
            learned += await Self.lookUp(chunk) { try await Catalog.shared.genreId(ofRelease: $0) }
            if Task.isCancelled { break }
        }
        if !learned.isEmpty { update { s in for (id, g) in learned { s.learn(release: id, genre: g) } } }
        guard !Task.isCancelled else { return }

        let artists = TasteEngine.artistsToClassify(library, settings, limit: 8)
        var placed: [(String, String?)] = []
        for chunk in artists.chunks(of: 2) {
            placed += await Self.lookUp(chunk) { try await Catalog.shared.genreId(ofArtist: $0) }
            if Task.isCancelled { break }
        }
        if !placed.isEmpty { update { s in for (id, g) in placed { s.learn(artist: id, genre: g) } } }
    }

    /// Release genres the catalog gave on the way (a release loaded to play,
    /// Home's new releases, a mix's lookups), kept for good. A nil genre (the
    /// catalog gives none) never replaces a known one.
    func learn(releaseGenres: [String: String?]) {
        let changes = releaseGenres.filter { id, genre in
            guard !id.isEmpty, !id.contains(":") else { return false }
            let known = settings.releaseGenres[id]
            if let genre, !genre.isEmpty { return known != genre }
            return known == nil
        }
        guard !changes.isEmpty else { return }
        update { s in for (id, g) in changes { s.learn(release: id, genre: g) } }
    }

    /// The answers that came (nil genre included); failures are left out.
    private nonisolated static func lookUp(_ ids: [String],
                                           _ fetch: @escaping @Sendable (String) async throws -> String?) async -> [(String, String?)] {
        await withTaskGroup(of: (String, String?, Bool).self) { group in
            for id in ids {
                group.addTask {
                    do { return (id, try await fetch(id), true) } catch { return (id, nil, false) }
                }
            }
            var out: [(String, String?)] = []
            for await (id, genre, ok) in group where ok { out.append((id, genre)) }
            return out
        }
    }

    // MARK: Storage

    private func scheduleSave() {
        saveTask?.cancel()
        let snapshot = settings
        let url = url
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            try? snapshot.save(to: url)
        }
    }

    /// Writes now (the app going to the background).
    func flush() {
        saveTask?.cancel()
        try? settings.save(to: url)
    }
}

extension Array {
    /// Consecutive slices of `size` elements (the last one shorter).
    func chunks(of size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
