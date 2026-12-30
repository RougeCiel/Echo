import XCTest
@testable import EchoKit

/// Replays the mixes on a real listener's files, to judge them by ear:
/// skipped unless `ECHO_REPLAY_DIR` names a folder holding
/// `user-library.json`, `listening-stats.json` and `taste.json` (as copied
/// from a device's Application Support/Monochrome). Prints the profile and
/// the mixes; asserts nothing about taste. The mixes the catalog feeds are
/// loaded live from Deezer (a few dozen requests at the app's pace) unless
/// `ECHO_REPLAY_OFFLINE` is set. Run it from xcodebuild with
/// `TEST_RUNNER_ECHO_REPLAY_DIR=/path`.
final class MixReplayTests: XCTestCase {
    private static let genreNames = [
        "106": "Electro", "113": "Dance", "132": "Pop", "85": "Alternative", "116": "Rap", "152": "Rock",
        "165": "R&B", "173": "Films/Jeux", "197": "Latino", "52": "Chanson", "98": "Classique", "129": "Jazz",
    ]

    func testReplayListenerMixes() async throws {
        guard let path = ProcessInfo.processInfo.environment["ECHO_REPLAY_DIR"], !path.isEmpty else {
            throw XCTSkip("ECHO_REPLAY_DIR is not set")
        }
        let dir = URL(fileURLWithPath: path)
        let library = UserLibrary.load(from: dir.appendingPathComponent("user-library.json"))
        let stats = ListeningStats.load(from: dir.appendingPathComponent("listening-stats.json"))
        let settings = TasteSettings.load(from: dir.appendingPathComponent("taste.json"))
        XCTAssertFalse(library.history.isEmpty, "no history in \(path)")
        // An hour after the last play: the mixes as they would be made next.
        let now = (library.history.map(\.playedAt).max() ?? Date()).addingTimeInterval(3600)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        let profile = TasteEngine.profile(library, settings, stats: stats, now: now)

        var out = "\n===== Profile at \(now) =====\n"
        out += "Top artists: " + profile.artists.prefix(20)
            .map { "\($0.item.name) \(String(format: "%.2f", $0.score))" }.joined(separator: ", ") + "\n"
        out += "Genres: " + profile.genres.prefix(8)
            .map { "\(Self.genreNames[$0.item] ?? $0.item) \(Int(($0.share * 100).rounded()))%" }.joined(separator: ", ") + "\n"
        out += "Styles (\(Int((profile.styleCoverage * 100).rounded()))% of the artists): " + profile.styles.prefix(8)
            .map { "\(SubStyle.of($0.item)?.name ?? $0.item) \(Int(($0.share * 100).rounded()))%" }.joined(separator: ", ") + "\n"

        var c = MixContext(library: library, stats: stats, settings: settings, profile: profile,
                           genreNames: Self.genreNames.merging(SubStyle.all.map { ($0.id, $0.name) }) { a, _ in a },
                           now: now, calendar: calendar)
        c.tempos = TempoCache.load(from: dir.appendingPathComponent("track-tempo.json")).tracks
        // What the app showed last, then four mornings in a row without a listen.
        var cache = MixCache()
        for mix in MixCache.load(from: dir.appendingPathComponent("personal-mixes-2.json")).mixes {
            cache.note(mix.tracks.map(MixEngine.songKey), for: mix.id)
        }
        for kind in [PersonalMix.Kind.onRepeat, .favorites] {
            for morning in 0..<4 {
                c.now = now.addingTimeInterval(Double(morning) * 24 * 3600)
                c.shown = cache.shownAgo(kind.rawValue)
                let seed = PersonalMix.seed(kind, period: PersonalMix.period(kind, now: c.now, calendar: calendar), reroll: 0)
                let mix = MixEngine.make(kind, c, pool: [], seed: seed)
                out += Self.describe(mix, kind: kind, pool: [], names: [:])
                let keys = mix?.tracks.map(MixEngine.songKey) ?? []
                out += "   -> day \(morning + 1): \(keys.filter { MixEngine.wasShown($0, c) }.count) of \(keys.count) were in the draw before\n"
                cache.note(keys, for: kind.rawValue)
            }
        }
        c.now = now
        out += "Sound floor: \(SoundTaste(c)?.floor.description ?? "unknown") dB\n"

        if ProcessInfo.processInfo.environment["ECHO_REPLAY_OFFLINE"] == nil {
            let catalog = DeezerCatalog()
            let loader = MixPoolLoader(catalog: catalog)
            // The home page's similar artists, for the profile's top artists.
            for artist in profile.topArtists(8) where !artist.id.contains(":") {
                c.related[artist.id] = try? await catalog.relatedArtists(of: artist.id)
            }
            let styled = MixEngine.styled(c).profile
            out += "\nStyles with similar artists (\(Int((styled.styleCoverage * 100).rounded()))%): " + styled.styles.prefix(8)
                .map { "\(SubStyle.of($0.item)?.name ?? $0.item) \(Int(($0.share * 100).rounded()))%" }.joined(separator: ", ") + "\n"
            // Nouveautés, as Home feeds it.
            var named: [String: NamedArtists.Entry] = [:]
            for name in NamedArtists.toFind(library, known: [:], limit: 40, now: now) {
                named[NamedArtists.key(name)] = try? await NamedArtists.find(name, circle: NamedArtists.circle(profile), catalog: catalog, now: now)
                out += "By name: \(name) -> \(named[NamedArtists.key(name)]?.artist.map { "\($0.name) \($0.id)" } ?? "none")\n"
            }
            for e in named.values { if let a = e.artist { c.related[a.id] = e.related.map { ArtistSummary(id: $0.id, name: $0.name) } } }
            c.profile = profile.adding(named, from: library, settings: settings, now: now)
            out += "Top artists with them: " + c.profile.artists.prefix(20).map { "\($0.item.name) \(String(format: "%.2f", $0.score))" }.joined(separator: ", ") + "\n"
            let artists = ReleaseArtists.pick(library, stats: stats, settings: settings, profile: c.profile, related: c.related,
                                              named: named, now: now, calendar: calendar)
            out += "\nReleases looked for (\(artists.count)): " + artists.map(\.name).joined(separator: ", ") + "\n"
            var releases: [Release] = []
            for a in artists {
                let latest = (try? await catalog.latestReleases(of: a)) ?? []
                releases += latest.filter { ($0.releaseDate ?? .distantPast) >= now.addingTimeInterval(-90 * 24 * 3600) }.prefix(3)
            }
            let freshSeed = PersonalMix.seed(.fresh, period: PersonalMix.period(.fresh, now: now, calendar: calendar), reroll: 0)
            if let pool = await loader.load(MixEngine.plan(.fresh, c, newReleases: releases, seed: freshSeed)) {
                out += Self.describe(MixEngine.make(.fresh, c, pool: pool.candidates, seed: freshSeed), kind: .fresh,
                                     pool: pool.candidates, names: [:])
            }
            if ProcessInfo.processInfo.environment["ECHO_REPLAY_FRESH_ONLY"] != nil { return print(out) }
            // « J'ai envie de… », as asked with only a mood, a style, or nothing.
            for r in [MixRequest(mood: .energy), MixRequest(), MixRequest(mood: .goodMood),
                      MixRequest(mood: .energy, genres: ["106.hard-techno"], minutes: 120)] {
                c.shown = [:]
                let seed = r.seed(reroll: 0)
                let recommended = Recommender.artists(related: profile.topArtists(8).compactMap { c.related[$0.id] },
                                                      known: Recommender.known(library, stats: stats))
                let plan = MixEngine.plan(r, c, recommended: recommended, seed: seed)
                out += "\n-- wish \(r.title { c.genreNames[$0] }) plan: " + plan.sources.map(Self.describe).joined(separator: ", ") + "\n"
                guard let pool = await loader.load(plan) else { continue }
                if let genres = await loader.genres(ofReleases: MixEngine.genreLookups(pool.candidates, c)) {
                    for (release, genre) in genres { c.settings.learn(release: release, genre: genre) }
                }
                let mix = await Self.settled(r, &c, loader) { MixEngine.make(r, $0, pool: pool.candidates, seed: seed) }
                out += Self.describe(mix, kind: .energy, pool: pool.candidates, names: [:], levels: c.tempos)
            }
            for kind in [PersonalMix.Kind.discover, .energy, .chill] {
                c.shown = cache.shownAgo(kind.rawValue)
                let seed = PersonalMix.seed(kind, period: PersonalMix.period(kind, now: now, calendar: calendar), reroll: 0)
                let plan = MixEngine.plan(kind, c, newReleases: [], seed: seed)
                out += "\n-- \(kind.title) plan (\(plan.requestCount) requests): " + plan.sources.map(Self.describe).joined(separator: ", ") + "\n"
                guard let pool = await loader.load(plan) else { continue }
                var made = c
                let lookups = MixEngine.genreLookups(pool.candidates, c)
                if let genres = await loader.genres(ofReleases: lookups) {
                    for (release, genre) in genres { made.settings.learn(release: release, genre: genre) }
                }
                made.profile = TasteEngine.profile(library, made.settings, stats: stats, now: now)
                out += "   pool: \(pool.candidates.count) tracks, \(pool.failed) failed, \(lookups.count) genres looked up\n"
                var names: [String: String] = [:]
                for source in plan.sources { if case .artistRadio(let a) = source { names[a.id] = a.name } }
                let mix = await Self.settled(kind.request ?? MixRequest(), &made, loader) {
                    MixEngine.make(kind, $0, pool: pool.candidates, seed: seed)
                }
                c.tempos = made.tempos
                out += Self.describe(mix, kind: kind, pool: pool.candidates, names: names, levels: made.tempos)
            }
        }
        print(out)
    }

    /// As `MixStore.settled`.
    private static func settled(_ r: MixRequest, _ c: inout MixContext, _ loader: MixPoolLoader,
                                _ make: (MixContext) -> GeneratedMix?) async -> GeneratedMix? {
        var mix = make(c)
        for _ in 0..<3 {
            guard let made = mix else { break }
            let ids = SoundTaste.lookups(of: made, r, c)
            guard !ids.isEmpty, let facts = await loader.audioFacts(ofTracks: ids), !facts.isEmpty else { break }
            var tempos = TempoCache(tracks: c.tempos)
            for (id, f) in facts { tempos.record(deezerBPM: f.bpm, gain: f.gain, for: id, at: c.now) }
            c.tempos = tempos.tracks
            mix = make(c)
        }
        return mix
    }

    private static func describe(_ source: MixFetchPlan.Source) -> String {
        switch source {
        case .moodRadio(let id, _): return "mood radio \(id)"
        case .genreChart(let id): return "chart \(genreNames[id] ?? id)"
        case .artistRadio(let a): return "radio \(a.name)"
        case .styleArtist(let a, let style): return "top \(a.name) [\(SubStyle.of(style)?.name ?? style)]"
        case .styleRadio(let a, let style): return "radio \(a.name) [\(SubStyle.of(style)?.name ?? style)]"
        case .release(let id): return "release \(id)"
        }
    }

    private static func describe(_ mix: GeneratedMix?, kind: PersonalMix.Kind, pool: [MixCandidate],
                                 names: [String: String], levels: [String: TrackTempo] = [:]) -> String {
        guard let mix else { return "\n== \(kind.title): none\n" }
        var from: [String: String] = [:]
        for candidate in pool where from[candidate.track.id] == nil {
            if let style = candidate.genre.flatMap(SubStyle.of) { from[candidate.track.id] = style.name }
            else if let radio = candidate.radioOf { from[candidate.track.id] = "radio " + (names[radio] ?? radio) }
            else if candidate.mood != nil { from[candidate.track.id] = "mood radio" }
        }
        var out = "\n== \(mix.title): \(mix.tracks.count) tracks, \(Int(mix.duration / 60)) min, notes \(mix.notes.map(\.rawValue))\n"
        for t in mix.tracks {
            let length = String(format: "%d:%02d", Int(t.duration) / 60, Int(t.duration) % 60)
            out += "   \(t.artists.map(\.name).joined(separator: ", ")) — \(t.title) (\(length))"
            out += from[t.id].map { "  [\($0)]" } ?? "  [own]"
            if let level = levels[t.id]?.level { out += " \(level) dB" }
            out += "\n"
        }
        return out
    }
}
