import Foundation

/// Makes the mixes, in three steps the app runs one after the other: `plan`
/// the catalog calls, load them (`MixPoolLoader`), then `make` the mix from
/// the listener's own tracks and that pool. `make` is pure: the same context,
/// pool and seed give the same mix, whatever order the pool comes in.
public enum MixEngine {
    /// No mix may plan more catalog requests than this, lookups included.
    public static let requestBudget = 25
    /// Release genres looked up after a load, at most: what the budget
    /// leaves after the largest plan (7). Learned for good, so the mood
    /// radios' fixed lists are all known within a few days.
    public static let genreLookupLimit = 18

    /// Requests of the largest plan.
    static let maxSources = 7

    static let day: TimeInterval = 24 * 3600

    // MARK: Plans

    public static func plan(_ kind: PersonalMix.Kind, _ c: MixContext, newReleases: [Release], seed: UInt64) -> MixFetchPlan {
        switch kind {
        case .onRepeat, .favorites:
            return MixFetchPlan()
        case .discover:
            // Artists close to their favourites, none known yet, and the
            // radios of three favourites, others each day. Each favourite's
            // list counts as much as they like the favourite: a name every
            // list holds is no closer to them for it.
            let known = Recommender.known(c.library, stats: c.stats)
            let affinity = Affinity(c)
            let seeds = c.profile.topArtists(8).filter { c.related[$0.id] != nil }
            let recommended = Recommender.artists(related: seeds.compactMap { c.related[$0.id] }, known: known,
                                                  weights: seeds.map { affinity.of($0.id) })
            return plan(MixRequest(familiarity: .discover), c, recommended: recommended, seed: seed)
        case .energy, .chill:
            guard let request = kind.request, let mood = request.mood else { return MixFetchPlan() }
            return plan(request, c, recommended: [], seed: seed, ownStyles: ownStyles(mood, styled(c).profile))
        case .fresh:
            return MixFetchPlan(sources: freshReleases(c, newReleases, seed: seed).map { .release($0.id) })
        }
    }

    /// `ownStyles`: the listener's styles a mood mix is made from instead
    /// of the mood radios and the genre chart (`ownStyles(_:_:)`), when
    /// nothing else is asked; nil: those of the request (`ownStyles(for:_:)`).
    public static func plan(_ r: MixRequest, _ c: MixContext, recommended: [ArtistSummary], seed: UInt64,
                            ownStyles: [SubStyle]? = nil) -> MixFetchPlan {
        var sources: [MixFetchPlan.Source] = []
        let asked = r.genres.prefix(3).compactMap(SubStyle.of)
        let own = r.genres.isEmpty && r.artist == nil ? Array((ownStyles ?? Self.ownStyles(for: r, c)).prefix(3)) : []
        let styles = asked + own
        if let mood = r.mood, styles.isEmpty {
            // Two radios a day, a different pair when the seed changes.
            let radios = MoodSources.radios(for: mood)
            let first = Int(seed % UInt64(radios.count))
            for i in 0..<min(2, radios.count) {
                let radio = radios[(first + i) % radios.count]
                sources.append(.moodRadio(id: radio.id, energy: radio.energy))
            }
        }
        var genres: [String] = []
        for g in r.genres where !g.isEmpty && !genres.contains(g) && genres.count < 3 { genres.append(g) }
        let styled = !styles.isEmpty
        genres.removeAll { SubStyle.of($0) != nil }
        sources += genres.map { .genreChart($0) }
        // No style chosen means the listener's usual ones: mood radios are
        // the same for everyone, so their top genre's chart brings tracks
        // closer to them.
        if r.mood != nil && genres.isEmpty && !styled && r.artist == nil, let top = c.profile.genres.first?.item, !top.isEmpty {
            sources.append(.genreChart(top))
        }

        let hidden = Set(c.settings.hiddenArtists.map(\.id))
        var artists: [ArtistRef] = []
        if let x = r.artist {
            artists.append(x)
            // Three similar artists, those the listener likes first: one
            // alone left an hour half full.
            let affinity = Affinity(c)
            let related = (c.related[x.id] ?? []).filter { $0.id != x.id && !hidden.contains($0.id) }
            let liked = related.filter { affinity.of($0.id) > 0 }, others = related.filter { affinity.of($0.id) <= 0 }
            let room = max(1, maxSources - sources.count - 1 - styles.count)
            artists += (liked + others).prefix(min(3, room)).map { ArtistRef(id: $0.id, name: $0.name) }
        } else {
            // Without a mood's radios, the budget goes to more artists.
            let wide = r.familiarity == .discover && r.mood == nil
            if r.familiarity == .discover && genres.isEmpty && !styled {
                artists += recommended.filter { !hidden.contains($0.id) }.prefix(wide ? 4 : 2).map { ArtistRef(id: $0.id, name: $0.name) }
            }
            if !own.isEmpty {
                // Their own styles: the radios of two favourites who play
                // them (other ones from one day to the next); for a calm
                // mood, only of favourites who play calm.
                let upbeat = r.mood.map { MoodShape($0).upbeat } ?? true
                let index = MixEngine.styled(c).index
                artists += c.profile.topArtists(upbeat ? 5 : 15)
                    .filter { a in upbeat || (index.styles(of: a).map { $0.energy <= calmStyle } ?? false) }
                    .sorted { unitDraw(seed: seed, key: $0.id) < unitDraw(seed: seed, key: $1.id) }.prefix(2)
            }
            // Their top artists' radios: similar artists, the closest to
            // their taste the catalog offers (with a mood, whatever the mix
            // of known and new: Énergie must sound like them too).
            if genres.isEmpty && !styled && (r.mood != nil || r.familiarity != .known) {
                if wide {
                    // Other favourites from one draw to the next: the same
                    // two radios would bring the same artists every day.
                    artists += c.profile.topArtists(8)
                        .sorted { unitDraw(seed: seed, key: $0.id) < unitDraw(seed: seed, key: $1.id) }.prefix(3)
                } else {
                    artists += c.profile.topArtists(6)
                        .sorted { unitDraw(seed: seed, key: $0.id) < unitDraw(seed: seed, key: $1.id) }.prefix(2)
                }
            }
        }
        var seen = Set<String>()
        for a in artists where !a.id.isEmpty && !a.id.contains(":") && !hidden.contains(a.id) && seen.insert(a.id).inserted {
            sources.append(.artistRadio(a))
        }
        // The sub-styles share what is left of the seven requests (the first
        // ones what does not divide evenly): tracks of their artists, and the
        // radio of one in three for who is around them.
        let left = max(0, maxSources - sources.count)
        for (k, style) in styles.enumerated() {
            let share = max(1, left / styles.count + (k < left % styles.count ? 1 : 0))
            let drawn = style.artists.filter { !hidden.contains($0.id) }
                .sorted { unitDraw(seed: seed, key: $0.id) < unitDraw(seed: seed, key: $1.id) }.prefix(share)
            for (i, artist) in drawn.enumerated() {
                sources.append(i % 3 == 1 ? .styleRadio(artist, style: style.id) : .styleArtist(artist, style: style.id))
            }
        }
        return MixFetchPlan(sources: sources)
    }

    // MARK: The listener's styles

    /// The part of the listener's artists their styles must account for
    /// before mixes are made from them.
    static let clearStyles = 0.25
    /// A style in their profile below this share is a passing one.
    static let ownStyleShare = 0.1
    /// Styles this intense or more make Énergie…
    static let intenseStyle = 0.7
    /// …and this calm or less Détente (melodic techno, a calm favourite).
    static let calmStyle = 0.62

    /// The profile with the styles similar artists tell too (the home
    /// page's lists), and the index that told them.
    static func styled(_ c: MixContext) -> (profile: TasteProfile, index: StyleIndex) {
        var names: [String: String] = [:]
        for a in c.profile.artists where names[a.item.id] == nil { names[a.item.id] = a.item.name }
        let index = StyleIndex(related: c.related, names: names)
        return (c.profile.restyled(index), index)
    }

    /// The styles a « J'ai envie de… » with only a mood is made from, as
    /// Énergie and Détente are: the mood radios are the same for everyone.
    public static func ownStyles(for r: MixRequest, _ c: MixContext) -> [SubStyle] {
        guard let mood = r.mood, r.genres.isEmpty, r.artist == nil else { return [] }
        return ownStyles(mood, styled(c).profile)
    }

    /// The sub-styles Énergie or Détente is made from instead of the mood
    /// radios and the Electro chart, which are the same for everyone: their
    /// intense styles for Énergie; for Détente their calm ones, then the calm
    /// side of their main style (hypnotic or dub techno for a hard techno
    /// listener, never acoustic pop). Up to 3; none when their styles are
    /// not clear, and the mix is made the usual way.
    public static func ownStyles(_ mood: MixRequest.Mood, _ profile: TasteProfile) -> [SubStyle] {
        guard profile.styleCoverage >= clearStyles else { return [] }
        let mine = profile.styles.filter { $0.share >= ownStyleShare }.compactMap { SubStyle.of($0.item) }
        switch mood {
        case .energy, .party:
            return Array(mine.filter { $0.energy >= intenseStyle }.prefix(3))
        case .goodMood:
            return Array(mine.filter { $0.energy > calmStyle }.prefix(3))
        case .chill, .focus, .melancholy:
            guard let main = mine.first else { return [] }
            var out = mine.filter { $0.energy <= calmStyle }
            for style in SubStyle.calmSide(of: main.family) where !out.contains(style) { out.append(style) }
            return Array(out.prefix(3))
        }
    }

    /// Release ids of mood-radio and artist-radio tracks whose genre is not
    /// known yet, the likeliest to be picked first: one `album/{id}` each
    /// tells the style filter and the mood estimate what they are.
    public static func genreLookups(_ pool: [MixCandidate], _ c: MixContext, limit: Int = genreLookupLimit) -> [String] {
        let index = GenreIndex(c.library, c.settings, now: c.now)
        let affinity = Affinity(c)
        let hidden = Set(c.settings.hiddenArtists.map(\.id))
        var best: [String: (score: Double, count: Int)] = [:]
        for candidate in pool where candidate.mood != nil || candidate.radioOf != nil {
            let t = candidate.track
            guard candidate.genre == nil, let release = t.releaseId, !release.isEmpty, !release.contains(":"),
                  c.settings.releaseGenres[release] == nil, index.genre(of: t) == nil,
                  !t.artists.contains(where: { hidden.contains($0.id) }) else { continue }
            let score = max(affinity.of(t.artists.first?.id ?? ""), radioTaste(candidate.radioOf.map { [$0] } ?? [], affinity))
            let old = best[release]
            best[release] = (max(old?.score ?? 0, score), (old?.count ?? 0) + 1)
        }
        return best.sorted { a, b in
            if a.value.score != b.value.score { return a.value.score > b.value.score }
            if a.value.count != b.value.count { return a.value.count > b.value.count }
            return a.key < b.key
        }.prefix(max(0, limit)).map(\.key)
    }

    // MARK: Making

    public static func make(_ kind: PersonalMix.Kind, _ c: MixContext, pool: [MixCandidate], seed: UInt64) -> GeneratedMix? {
        switch kind {
        case .onRepeat: return makeOnRepeat(c, seed: seed)
        case .favorites: return makeFavorites(c, seed: seed)
        case .fresh: return makeFresh(c, pool: pool, seed: seed)
        case .discover:
            guard let request = kind.request else { return nil }
            // One track each: as many new artists as the mix can hold, and a
            // quarter of it at most from one radio (the favourite's would
            // take it all).
            var recipe = Recipe(maxTracks: 30, target: 100 * 60, minimum: kind.minimumTracks, perArtist: 1, perRelease: 1,
                                tau: 0.15, quota: nil)
            recipe.perRadio = 8
            recipe.maxRepeated = 3
            return makeRequest(request, c, pool: pool, seed: seed, avoid: [], recipe: recipe, kind: kind)
        case .energy, .chill:
            guard let request = kind.request, let mood = request.mood else { return nil }
            var recipe = Recipe(maxTracks: 35, target: 100 * 60, minimum: kind.minimumTracks, perArtist: 2, perRelease: 2,
                                tau: 0.12, quota: request.familiarity.familiarQuota)
            recipe.maxRepeated = 6
            return makeRequest(request, c, pool: pool, seed: seed, avoid: [], recipe: recipe, kind: kind,
                               own: ownStyles(mood, styled(c).profile))
        }
    }

    /// « J'ai envie de… ». nil when fewer than 6 tracks fit, even relaxed:
    /// never padded with tracks that miss the brief. `avoid`: the song keys
    /// of the previous draw (« Régénérer »).
    public static func make(_ r: MixRequest, _ c: MixContext, pool: [MixCandidate], seed: UInt64,
                            avoid: Set<String> = []) -> GeneratedMix? {
        let minutes = max(1, r.minutes)
        let recipe = Recipe(maxTracks: max(1, minutes / 2), target: Double(minutes) * 60, minimum: 6,
                            perArtist: minutes >= 120 ? 3 : 2, perRelease: 2, tau: 0.30,
                            quota: r.familiarity.familiarQuota)
        return makeRequest(r, c, pool: pool, seed: seed, avoid: avoid, recipe: recipe, kind: nil, own: ownStyles(for: r, c))
    }

    // MARK: En boucle

    /// What is played these days: an estimate of the last 30 days' plays
    /// (this month, plus last month's prorated), lifted by recency. A few
    /// songs of the last draw stay at most: playing the mix would otherwise keep
    /// the same songs in it for good. What rotates in when too few songs are
    /// on repeat: those heard through once lately, and the ones the listener
    /// keeps of the artists they play.
    static func makeOnRepeat(_ c: MixContext, seed: UInt64) -> GeneratedMix? {
        let (songs, keyOf) = gather(c, pool: [])
        let filters = Filters(c, keyOf: keyOf)
        let dayOfMonth = Double(c.calendar.component(.day, from: c.now))
        let previous = c.calendar.date(byAdding: .month, value: -1, to: c.now) ?? c.now
        let previousLength = Double(c.calendar.range(of: .day, in: .month, for: previous)?.count ?? 30)
        var picks: [Pick] = []
        var others: [(song: Song, bonus: Double)] = []
        for s in songs where s.personal && filters.allows(s, s.track, allowLong: true, noExplicit: false) {
            let ages = s.heard.map { max(0, c.now.timeIntervalSince($0)) / day }
            guard s.playsThisMonth > 0 || s.playsLastMonth > 0 || ages.contains(where: { $0 <= 30 }) else {
                if !c.shown.isEmpty && s.trust >= 0.5 && (s.liked || s.playlists > 0) { others.append((s, 0)) }
                continue
            }
            // The history knows the dates: on the 1st, last month's plays still count.
            let recentPlays = max(Double(ages.count { $0 <= 30 }),
                                  Double(s.playsThisMonth) + Double(s.playsLastMonth) * max(0, 30 - dayOfMonth) / previousLength)
            let lastWeek = ages.filter { $0 <= 7 }.count
            guard recentPlays >= 2 || lastWeek >= 2 else {
                if !c.shown.isEmpty { others.append((s, 0.15)) }
                continue
            }
            let recency = exp(-(ages.min() ?? 15) / 7)
            let score = log1p(recentPlays) * (0.5 + 0.5 * recency) + (s.liked ? 0.25 : 0) + 0.1 * Double(min(lastWeek, 3)) - s.dropCost
            picks.append(Pick(song: s, track: s.track, score: score))
        }
        normalize(&picks)
        guard picks.count >= PersonalMix.Kind.onRepeat.minimumTracks else { return nil }
        let affinity = Affinity(c)
        let sound = SoundTaste(c)
        for (s, bonus) in others {
            let taste = affinity.of(s.track.artists.first?.id ?? "")
            guard bonus > 0 || taste >= 0.3 else { continue }
            picks.append(Pick(song: s, track: s.track, score: bonus + 0.35 * taste
                - max(sound?.cost(s.level(c)) ?? 0, sound?.cost(pace: s.pace(c)) ?? 0)))
        }
        var recipe = Recipe(maxTracks: 30, target: 110 * 60, minimum: PersonalMix.Kind.onRepeat.minimumTracks,
                            perArtist: 4, perRelease: 3, tau: 0.08, quota: nil, maxLong: maxSets)
        recipe.maxRepeated = 8
        let chosen = rotated(picks, recipe, c, seed: seed)
        guard chosen.count >= recipe.minimum else { return nil }
        return mix(byScore(chosen), kind: .onRepeat, request: nil, title: PersonalMix.Kind.onRepeat.title, notes: [],
                   inputKey: "", c)
    }

    // MARK: Favoris

    /// The listener's favourites, those of these months first: liked, played
    /// a lot, kept in their playlists, in the playlist of the year. Heard this week counts against, to stay apart from En boucle.
    /// What only an import says they loved needs its artist played in Echo
    /// (`Song.trust`): a song of another service's « Replay » by an artist
    /// never played here is no favourite of these months.
    static func makeFavorites(_ c: MixContext, seed: UInt64) -> GeneratedMix? {
        let (songs, keyOf) = gather(c, pool: [])
        let filters = Filters(c, keyOf: keyOf)
        let eligible = songs.filter { s in
            s.personal && s.trust >= 0.5
                && (s.liked || s.plays >= 3 || (s.playlists > 0 && s.plays >= 1) || s.recency(of: s.loved, c.now) >= 0.5)
                && filters.allows(s, s.track, allowLong: true, noExplicit: false)
        }
        let mostPlays = eligible.map(\.plays).max() ?? 0
        let picks = eligible.map { s -> Pick in
            let heardThisWeek = s.heard.contains { c.now.timeIntervalSince($0) <= 7 * day }
            let plays = mostPlays > 0 ? log1p(Double(s.plays)) / log1p(Double(mostPlays)) : 0
            let score = (s.liked ? 0.20 : 0) + 0.20 * plays + 0.10 * min(1, Double(s.months) / 6)
                + 0.10 * min(1, Double(s.playlists) / 2) + 0.45 * s.recency(c.now) - (heardThisWeek ? 0.15 : 0) - s.dropCost
            return Pick(song: s, track: s.track, score: score * s.trust)
        }
        let artists = Set(eligible.map { mainArtist($0.track) }).count
        var recipe = Recipe(maxTracks: 50, target: 180 * 60, minimum: PersonalMix.Kind.favorites.minimumTracks,
                            perArtist: artists < 10 ? 4 : 3, perRelease: 2, tau: 0.12, quota: nil, maxLong: maxSets)
        recipe.maxRepeated = 15
        let chosen = rotated(picks, recipe, c, seed: seed)
        guard chosen.count >= recipe.minimum else { return nil }
        return mix(spaced(chosen, first: nil), kind: .favorites, request: nil, title: PersonalMix.Kind.favorites.title,
                   notes: [], inputKey: "", c)
    }

    // MARK: Nouveautés

    /// The latest releases worth a look: of the last 45 days (90 when fewer
    /// than 4), by an artist the listener likes or one similar
    /// (`ReleaseArtists`), newest higher; past the week's, not the same ones
    /// each day when there are many. The listener's own artists lead, up to
    /// four similar ones keep a place.
    static func freshReleases(_ c: MixContext, _ releases: [Release], seed: UInt64) -> [Release] {
        let hidden = Set(c.settings.hiddenArtists.map(\.id))
        var seen = Set<String>()
        let distinct = releases.sorted { $0.id < $1.id }.filter { seen.insert($0.id).inserted }
        func recent(within days: Double) -> [Release] {
            distinct.filter { r in
                guard let date = r.releaseDate, !r.id.isEmpty, !r.id.contains(":"),
                      !r.artists.contains(where: { hidden.contains($0.id) }) else { return false }
                let age = c.now.timeIntervalSince(date) / day
                return age >= -1 && age <= days
            }
        }
        var pool = recent(within: 45)
        if pool.count < 4 { pool = recent(within: 90) }
        let affinity = Affinity(c)
        let trust = ImportTrust(c.library, stats: c.stats)
        let priority = Dictionary(uniqueKeysWithValues: pool.map { r in
            let isNew = r.releaseDate.map { c.now.timeIntervalSince($0) <= 7 * day } ?? false
            return (r.id, freshPriority(artists: r.artists, date: r.releaseDate, c, affinity, trust)
                + 0.2 * (isNew ? 1 : unitDraw(seed: seed, key: r.id)))
        })
        let sorted = pool.sorted { a, b in
            let (pa, pb) = (priority[a.id] ?? 0, priority[b.id] ?? 0)
            return pa != pb ? pa > pb : a.id < b.id
        }
        let mine = Set(c.profile.artists.filter { $0.score > 0 }.map(\.item.id) + c.library.followedArtists.map(\.item.id))
        let own = sorted.filter { r in r.artists.contains { mine.contains($0.id) } }
        let similar = sorted.filter { r in !r.artists.contains { mine.contains($0.id) } }
        let places = min(freshReleaseCount - min(similar.count, similarReleases), own.count)
        return Array((own.prefix(places) + similar).prefix(freshReleaseCount))
    }

    static let freshReleaseCount = 12
    /// The similar artists' share of them.
    static let similarReleases = 4

    static func freshPriority(artists: [ArtistRef], date: Date?, _ c: MixContext, _ affinity: Affinity, _ trust: ImportTrust) -> Double {
        let age = date.map { max(0, c.now.timeIntervalSince($0)) / day } ?? 90
        // A follow only an import brought counts as much as the artist is played here.
        let follow = artists.compactMap { a in
            c.library.followedArtists.first { $0.item.id == a.id }.map { trust.isImported($0.addedAt) ? trust.scale(a) : 1 }
        }.max() ?? 0
        return 0.45 * affinity.of(artists.first?.id ?? "") + 0.30 * exp(-age / 21) + 0.25 * follow
    }

    /// A few tracks of each new release (1 of a single, 2 of an EP or an
    /// album), newest release first, a release's tracks together. Songs
    /// already heard 3 times are not news.
    static func makeFresh(_ c: MixContext, pool: [MixCandidate], seed: UInt64) -> GeneratedMix? {
        let (songs, keyOf) = gather(c, pool: pool)
        let filters = Filters(c, keyOf: keyOf)
        let affinity = Affinity(c)
        let trust = ImportTrust(c.library, stats: c.stats)
        var byRelease: [String: [(song: Song, release: ReleaseTag)]] = [:]
        for s in songs {
            guard let tag = s.release, let rid = tag.track.releaseId, !rid.isEmpty, s.plays < 3,
                  filters.allows(s, tag.track, allowLong: false, noExplicit: false) else { continue }
            byRelease[rid, default: []].append((s, tag))
        }
        var picks: [Pick] = []
        for (_, entries) in byRelease {
            let ordered = entries.sorted { trackOrder($0.release.track, $1.release.track) }
            let count = ordered.first?.release.kind == .single ? 1 : 2
            for entry in ordered.prefix(count) {
                let t = entry.release.track
                let priority = freshPriority(artists: t.artists, date: entry.release.date, c, affinity, trust)
                var pick = Pick(song: entry.song, track: t, score: priority - ((1...2).contains(entry.song.plays) ? 0.2 : 0))
                pick.releaseDate = entry.release.date
                picks.append(pick)
            }
        }
        let recipe = Recipe(maxTracks: 30, target: 110 * 60, minimum: PersonalMix.Kind.fresh.minimumTracks,
                            perArtist: 3, perRelease: 2, tau: 0.08, quota: nil)
        let chosen = select(picks, recipe, seed: seed).chosen
        guard chosen.count >= recipe.minimum else { return nil }
        let ordered = chosen.sorted { a, b in
            let (da, db) = (a.releaseDate ?? .distantPast, b.releaseDate ?? .distantPast)
            if da != db { return da > db }
            let (ra, rb) = (a.track.releaseId ?? "", b.track.releaseId ?? "")
            return ra != rb ? ra < rb : trackOrder(a.track, b.track)
        }
        var seen = Set<String>()
        let inputKey = pool.compactMap { $0.releaseDate == nil ? nil : $0.track.releaseId }
            .filter { seen.insert($0).inserted }.sorted().joined(separator: ",")
        return mix(ordered, kind: .fresh, request: nil, title: PersonalMix.Kind.fresh.title, notes: [],
                   inputKey: inputKey, c)
    }

    static func trackOrder(_ a: Track, _ b: Track) -> Bool {
        let (da, db) = (a.discNumber ?? 1, b.discNumber ?? 1)
        if da != db { return da < db }
        let (ta, tb) = (a.trackNumber ?? .max, b.trackNumber ?? .max)
        return ta != tb ? ta < tb : a.id < b.id
    }

    // MARK: Requests (the generator, Énergie, Détente)

    struct MoodShape {
        let center: Double
        let halfWidth: Double
        /// An upbeat mood: calm vetoes apply (else intense ones do).
        let upbeat: Bool
        /// nil: best first with artist spacing. Focus and melancholy stay
        /// level: as ranks, a flat curve has no shape to follow.
        let arc: (@Sendable (Double) -> Double)?

        init(_ mood: MixRequest.Mood) {
            switch mood {
            case .energy: self.init(0.80, 0.22, upbeat: true, arc: MoodShape.rise)
            case .party: self.init(0.75, 0.22, upbeat: true, arc: MoodShape.rise)
            case .goodMood: self.init(0.65, 0.22, upbeat: true, arc: nil)
            case .chill: self.init(0.25, 0.20, upbeat: false, arc: { 0.75 - 0.65 * $0 })
            case .focus: self.init(0.32, 0.17, upbeat: false, arc: nil)
            case .melancholy: self.init(0.30, 0.18, upbeat: false, arc: nil)
            }
        }

        private init(_ center: Double, _ halfWidth: Double, upbeat: Bool, arc: (@Sendable (Double) -> Double)?) {
            self.center = center
            self.halfWidth = halfWidth
            self.upbeat = upbeat
            self.arc = arc
        }

        /// Starts mid-energy and climbs over the first third.
        @Sendable static func rise(_ x: Double) -> Double {
            let t = min(1, max(0, x / 0.35))
            return 0.35 + 0.55 * t * t * (3 - 2 * t)
        }
    }

    /// One song, scored for a request before the mood, style and
    /// relaxation of an attempt apply.
    struct Prepared {
        let song: Song
        let estimate: TrackMood.Estimate
        let genres: Set<String>
        let likeness: Double
        let taste: Double
        let focusBonus: Bool
        /// What an own track loses for not being of these months.
        let staleness: Double
        /// The fit a track of the listener's own styles gets at least: the
        /// mix was made from them.
        let styleFit: Double
        /// What a sped-up or slowed copy loses.
        let editPenalty: Double
        /// What a track softer or slower than what they hear through loses, and a song
        /// given up on.
        let soundCost: Double
        /// New to the listener and far softer, or slower, than what they hear through.
        let tooSoft: Bool
    }

    /// `own`: the listener's styles the mix was made from (`ownStyles`).
    static func makeRequest(_ r: MixRequest, _ c: MixContext, pool: [MixCandidate], seed: UInt64, avoid: Set<String>,
                            recipe: Recipe, kind: PersonalMix.Kind?, own: [SubStyle] = []) -> GeneratedMix? {
        let asked = r.genres.prefix(3).compactMap(SubStyle.of)
        let allowLong = r.mood == .focus || r.genres.contains("98") || r.genres.contains("106") || !asked.isEmpty
        let ownIds = Set(own.map(\.id))
        let styles = asked + own.filter { s in !asked.contains(s) }
        let (styledProfile, styleIndex) = styled(c)
        let styleMax = styledProfile.styles.map(\.share).max() ?? 0
        let clearStyles = styledProfile.styleCoverage >= Self.clearStyles
        let playsEdits = TrackMood.playsEdits(c.library)
        let (songs, keyOf) = gather(c, pool: pool)
        let filters = Filters(c, keyOf: keyOf)
        let index = GenreIndex(c.library, c.settings, now: c.now)
        let affinity = Affinity(c)
        let hints = TrackMood.playlistHints(c.library)
        let shareMax = c.profile.genres.map(\.share).max() ?? 0
        let wanted = Set(r.genres.prefix(3))
        // Nothing chosen but a mood: the mix must still sound like the
        // listener, not like the mood radios alone.
        let open = wanted.isEmpty && r.artist == nil
        let sound = SoundTaste.applies(to: r) ? SoundTaste(c) : nil
        let knownArtists = r.familiarity == .known ? [] : Recommender.known(c.library, stats: c.stats)
        let related = Set((r.artist.flatMap { c.related[$0.id] } ?? []).map(\.id))
        // An artist a mood radio plays lends that mood to their other
        // tracks, less surely: often the only clue about the listener's own.
        var radioEnergy: [String: [Double]] = [:]
        for s in songs {
            guard let m = s.mood, let id = s.track.artists.first?.id, !id.isEmpty else { continue }
            radioEnergy[id, default: []].append(m.energy)
        }

        var prepared: [Prepared] = []
        for s in songs where filters.allows(s, s.track, allowLong: allowLong, noExplicit: r.noExplicit) {
            let t = s.track
            let isNewArtist = !knownArtists.contains(t.artists.first?.id ?? "")
            // Découvertes holds only songs and artists new to the listener.
            if kind == .discover && (s.familiar || !isNewArtist) { continue }
            // The made-for-you mixes leave out what only an import says they
            // love, by an artist never played here: it is not theirs now,
            // and it would fill the known half (pop in a techno Détente).
            // Nor does « J'ai envie de… » with only a mood, unless asked for them.
            if (kind != nil || (open && r.familiarity != .known)) && s.familiar && s.trust < 0.5 { continue }
            let known = index.genre(of: t)
            let genre = known ?? s.genres.first.map { SubStyle.of($0) == nil ? $0 : SubStyle.parentId }
            // Découvertes stays within the listener's genres: a Pop or Rap
            // track a techno artist's radio drifted to is no discovery for them.
            if kind == .discover, let genre, SubStyle.of(genre) == nil, !c.profile.genres.isEmpty,
               c.profile.share(ofGenre: genre) < discoverGenreShare { continue }
            var genres = Set(s.genres)
            let artistStyles = t.artists.first.flatMap(styleIndex.styles)
            // The styles of the artists whose radio brought it, less surely.
            let radioStyles = s.radioOf.sorted().compactMap { styleIndex.styles(of: ArtistRef(id: $0, name: "")) }
            // Their own tracks by an artist of the style count as the style.
            for style in styles where (artistStyles?.parts[style.id] ?? 0) > 0 { genres.insert(style.id) }
            if let known { genres.insert(known) }
            let hint = s.ids.compactMap { hints[$0] }.max { $0.c < $1.c }
            var evidence = TrackMood.evidence(for: t, genre: genre, mood: s.mood, playlistHint: hint)
            if s.mood == nil, let energies = radioEnergy[t.artists.first?.id ?? ""] {
                evidence.append(TrackMood.Evidence(e: energies.reduce(0, +) / Double(energies.count), c: 0.3))
            }
            if s.mood == nil, let found = artistStyles {
                evidence.append(TrackMood.Evidence(e: found.energy, c: 0.4 * found.trust))
            } else if s.mood == nil, let radio = radioStyles.max(by: { $0.trust < $1.trust }) {
                // An artist the lists do not name, met on the radio of one
                // they do: Deezer's radio stays close to its artist's style.
                evidence.append(TrackMood.Evidence(e: radio.energy, c: 0.3 * radio.trust))
            } else if s.familiar && genre == nil && evidence.isEmpty && clearStyles, let energy = styledProfile.styleEnergy {
                // Their own track with nothing known of it (another source's)
                // sounds like the rest of what they play.
                evidence.append(TrackMood.Evidence(e: energy, c: 0.2))
            }
            let estimate = TrackMood.estimate(evidence)
            var likeness = 0.0
            if let x = r.artist {
                if t.artists.contains(where: { $0.id == x.id }) { likeness = 1 }
                else if s.radioOf.contains(x.id) { likeness = 0.8 }
                else if related.contains(t.artists.first?.id ?? "") || !s.radioOf.isDisjoint(with: related) { likeness = 0.6 }
                // « Autour de X » holds nothing unrelated to X.
                guard likeness > 0 else { continue }
            }
            let genreShare = genre.map { shareMax > 0 ? 0.5 * c.profile.share(ofGenre: $0) / shareMax : 0 } ?? 0
            // The styles they play: the catalog files them all as Electro.
            var styleShare = 0.0
            for id in s.genres where SubStyle.of(id) != nil { styleShare = max(styleShare, styledProfile.share(ofStyle: id)) }
            if let found = artistStyles {
                let share = found.parts.reduce(0) { $0 + $1.value * styledProfile.share(ofStyle: $1.key) }
                styleShare = max(styleShare, share * found.trust)
            }
            for radio in radioStyles {
                let share = radio.parts.reduce(0) { $0 + $1.value * styledProfile.share(ofStyle: $1.key) }
                styleShare = max(styleShare, 0.5 * share * radio.trust)
            }
            let styleTaste = styleMax > 0 ? 0.6 * min(1, styleShare / styleMax) : 0
            var taste = 1 - (1 - affinity.of(t.artists.first?.id ?? "")) * (1 - genreShare)
                * (1 - radioTaste(s.radioOf, affinity)) * (1 - styleTaste)
            // A song loved years ago says little of today's taste; « Valeurs
            // sûres » asks for the classics too.
            let staleness = s.familiar ? (r.familiarity == .known ? 0.12 : 0.3) * (1 - s.recency(c.now)) : 0
            if s.familiar {
                // What only an import says they loved counts less.
                taste *= (0.35 + 0.65 * s.recency(c.now)) * s.trust
            } else if !isNewArtist && r.artist == nil && r.familiarity != .known {
                // A new song by an artist they know is half a discovery.
                taste *= r.familiarity == .discover ? 0.4 : 0.7
            }
            let words = " " + TextNormalizer.normalize(t.title) + " "
            let focusBonus = genre == "98" || genre == "129" || words.contains(" instrumental ") || words.contains(" piano ")
            // Of the styles the mix was made from: their own, or its
            // artist's; less surely met on the radio of an artist of them,
            // and only if nothing says it is of another genre.
            var styleFit = 0.0
            if !ownIds.isEmpty {
                if !genres.isDisjoint(with: ownIds) {
                    styleFit = nearFit
                } else if genre == nil || genre == SubStyle.parentId || genre == "113",
                          radioStyles.contains(where: { r in r.parts.keys.contains(where: ownIds.contains) }) {
                    styleFit = radioStyleFit
                }
            }
            let editPenalty = !s.familiar && !playsEdits && TrackMood.isEdit(t) ? Self.editPenalty : 0
            let soft = s.liked || s.plays >= 2 ? 0 : max(sound?.cost(s.level(c)) ?? 0, sound?.cost(pace: s.pace(c)) ?? 0)
            prepared.append(Prepared(song: s, estimate: estimate, genres: genres, likeness: likeness, taste: taste,
                                     focusBonus: focusBonus, staleness: staleness, styleFit: styleFit,
                                     editPenalty: editPenalty,
                                     // Their own favourites are theirs, however soft.
                                     soundCost: s.dropCost + soft, tooSoft: soft >= 0.25))
        }

        // Relaxed one step at a time until the minimum is reached: a looser
        // artist cap, a wider mood, then unknown-genre mood-radio tracks.
        var attempts: [(artistBonus: Int, widen: Double, styles: Bool)] = [(0, 0, false), (1, 0, false)]
        // A radio's cap goes first: one radio alone still makes the mix.
        if recipe.perRadio < .max || recipe.maxRepeated < .max { attempts.insert((0, 0, false), at: 1) }
        if r.mood != nil { attempts.append((1, 0.05, false)) }
        if r.mood != nil && !wanted.isEmpty { attempts.append((1, 0.05, true)) }

        // Around an artist, their radio only says « Electro »: taken for the
        // sub-style asked when nothing closer fills the mix.
        let nearStyles = r.artist != nil && !styles.isEmpty
        if nearStyles { attempts.append((1, r.mood == nil ? 0 : 0.05, true)) }

        // First without the tracks too soft for them, if the rest makes most
        // of the length asked.
        let strict = prepared.contains(where: \.tooSoft) ? 1 : 0
        if strict == 1 { attempts.insert((0, 0, false), at: 0) }

        let shape = r.mood.map(MoodShape.init)
        var artistCaps: [String: Int] = [:]
        if let x = r.artist { artistCaps[x.id] = max(2, Int(0.15 * Double(recipe.maxTracks))) }
        // Known tracks asked for: the listener's own are also judged
        // against each other. Most say little more than their genre, which
        // alone fits no mood's window (Pop, Rap, Rock all sit near neutral),
        // yet the more intense half of what they play (or the calmer) is
        // what they would pick for it.
        let ranks = shape.map { r.familiarity != .discover ? familiarRanks(prepared, $0) : [:] } ?? [:]

        var short: (mix: GeneratedMix, length: TimeInterval)?
        for (step, attempt) in attempts.enumerated() {
            var picks: [Pick] = []
            for p in prepared where step >= strict || !p.tooSoft {
                // Only a mood chosen: their taste is what makes it theirs.
                let tasteWeight = open && shape != nil ? 0.45 : 0.30
                var weighted = tasteWeight * p.taste, weights = tasteWeight
                if let shape {
                    if (shape.upbeat ? p.estimate.vetoUp : p.estimate.vetoDown) { continue }
                    var fit = 1 - abs(p.estimate.energy - shape.center) / (shape.halfWidth + attempt.widen)
                    let lean = (shape.upbeat ? 1 : -1) * (p.estimate.energy - 0.5)
                    // Nothing known of a track is no sign that it is calm.
                    if let rank = ranks[p.song.key], shape.upbeat || !p.genres.isEmpty, lean >= (shape.upbeat ? -familiarLean : -clearLean) {
                        fit = max(fit, 2 * rank - 1)
                    }
                    if open && p.song.familiar && lean >= clearLean {
                        // Their own, of a genre that leans the mood's way:
                        // half a fit, so an Electro listener's Énergie holds
                        // their Electro even when all they play is Electro.
                        // A new track needs more than its genre (Deezer files
                        // trip-hop under Electro): a mood radio, its artist's
                        // place on one, its title.
                        fit = max(fit, nearFit)
                    }
                    // All that is known of a new track of a sub-style is the
                    // style's own energy: the mood ranks them, it does not
                    // turn the whole style away.
                    if !styles.isEmpty, styles.contains(where: { p.genres.contains($0.id) }) { fit = max(fit, 0.1) }
                    fit = max(fit, p.styleFit)
                    guard fit > 0 else { continue }
                    weighted += 0.35 * (fit + (r.mood == .focus && p.focusBonus ? 0.2 : 0))
                    weights += 0.35
                }
                var widened = false
                if !wanted.isEmpty {
                    if !p.genres.isDisjoint(with: wanted) {
                        weighted += 0.20
                    } else if attempt.styles, (p.genres.isEmpty && p.song.mood != nil)
                                || (nearStyles && p.genres.contains(SubStyle.parentId)) {
                        weighted += 0.20 * 0.5
                        widened = true
                    } else {
                        continue
                    }
                    weights += 0.20
                }
                if r.artist != nil {
                    weighted += 0.25 * p.likeness
                    weights += 0.25
                }
                let score = weighted / weights - p.staleness - p.editPenalty - p.soundCost
                    - max(avoid.contains(p.song.key) ? 0.3 : 0, shownCost(p.song.key, c))
                var pick = Pick(song: p.song, track: p.song.track, score: score)
                pick.energy = p.estimate.energy
                pick.setTempo(c.tempos, ids: p.song.ids)
                pick.widened = widened
                pick.repeated = wasShown(p.song.key, c)
                picks.append(pick)
            }
            var relaxed = recipe
            relaxed.perArtist += attempt.artistBonus
            relaxed.artistCaps = artistCaps.mapValues { $0 + attempt.artistBonus }
            if step > strict { (relaxed.perRadio, relaxed.maxRepeated) = (.max, .max) }
            let selection = select(picks, relaxed, seed: seed)
            let chosen = selection.chosen
            guard chosen.count >= recipe.minimum else { continue }
            if step < strict {
                let length = chosen.reduce(0) { $0 + ($1.track.duration > 0 ? $1.track.duration : 210) }
                guard length >= 0.7 * recipe.target else { continue }
            }

            let hook = r.familiarity == .discover ? nil : self.hook(chosen)
            let ordered = shape?.arc.map { arcOrder(chosen, curve: $0, hook: hook) } ?? spaced(chosen, first: hook)
            var notes: [GeneratedMix.Note] = []
            if chosen.contains(where: \.widened) { notes.append(.widenedStyles) }
            if selection.shortOfFamiliar && r.familiarity != .discover { notes.append(.fewerKnown) }
            if selection.shortOfNew && r.familiarity != .known { notes.append(.fewerNew) }
            let title = kind?.title ?? r.title { c.genreNames[$0] }
            let length = chosen.reduce(0) { $0 + ($1.track.duration > 0 ? $1.track.duration : 210) }
            // Around an artist, a length asked for is worth the next step;
            // else the longest found, which says so.
            let isShort = kind == nil && r.artist != nil && length < 0.75 * recipe.target
            if isShort { notes.append(.shorter) }
            let made = mix(ordered, kind: kind, request: r, title: title, notes: notes, inputKey: "", c)
            if !isShort { return made }
            if length > (short?.length ?? 0) { short = (made, length) }
        }
        return short?.mix
    }

    /// How far a known track may lean against an upbeat mood (from neutral,
    /// 0.5) and still come in on its rank among the listener's own: Pop,
    /// R&B or Chanson may make Énergie for someone who mostly plays them,
    /// Jazz never. A calm mood is stricter (`clearLean`): one loud track
    /// breaks Détente, so Pop may make it, never Electro, Rap or Rock, even
    /// for someone whose Electro is the calmest of what they play.
    static let familiarLean = 0.05

    /// The fit a listener's own track gets in a mood mix on its genre's lean
    /// alone, and the lean (from neutral, toward the mood) that takes:
    /// Electro, Rap or Rock for Énergie, Jazz, Folk or Chanson for Détente;
    /// never Pop or R&B, which say nothing either way.
    static let nearFit = 0.5
    static let clearLean = 0.015
    /// The fit of a track met on the radio of an artist of the mix's styles.
    static let radioStyleFit = 0.25

    /// Below this share of the listener's genres, a genre has no place in
    /// Découvertes (when the track's genre is known).
    static let discoverGenreShare = 0.05
    /// What a sped-up, nightcore or slowed copy loses, for a listener who
    /// does not play them: they come up on radios, rarely by choice.
    static let editPenalty = 0.4

    /// A track from the radio of an artist the listener likes: most of what
    /// such a radio plays is near their taste, less surely than the artist.
    static func radioTaste<S: Sequence>(_ seeds: S, _ affinity: Affinity) -> Double where S.Element == String {
        seeds.map { 0.6 * affinity.of($0) }.max() ?? 0
    }

    /// Each known track's rank by energy among the listener's own (those
    /// the mood does not veto), toward the mood: 1 the most intense for an
    /// upbeat mood, the calmest for a calm one. Ties share their middle
    /// rank, so a library with nothing to tell its tracks apart ranks them
    /// all 0.5: none leans either way.
    static func familiarRanks(_ prepared: [Prepared], _ shape: MoodShape) -> [String: Double] {
        let known = prepared.filter { $0.song.familiar && !(shape.upbeat ? $0.estimate.vetoUp : $0.estimate.vetoDown) }
        guard known.count > 1 else { return [:] }
        // Rounded: the same clues must give exactly the same level.
        func level(_ p: Prepared) -> Double { ((shape.upbeat ? 1 : -1) * p.estimate.energy * 1e6).rounded() }
        let levels = known.map(level).sorted()
        var rankOf: [Double: Double] = [:]
        var i = 0
        while i < levels.count {
            var j = i
            while j + 1 < levels.count && levels[j + 1] == levels[i] { j += 1 }
            rankOf[levels[i]] = Double(i + j) / 2 / Double(levels.count - 1)
            i = j + 1
        }
        var out: [String: Double] = [:]
        for p in known { out[p.song.key] = rankOf[level(p)] }
        return out
    }

    // MARK: Selection

    struct Recipe {
        var maxTracks: Int
        /// Seconds.
        var target: TimeInterval
        var minimum: Int
        var perArtist: Int
        var perRelease: Int
        /// How much chance reshuffles the scores.
        var tau: Double
        /// The share of familiar tracks; nil: no quota.
        var quota: Double?
        /// Caps for given artists instead of `perArtist`.
        var artistCaps: [String: Int] = [:]
        /// Long pieces (DJ sets, past 15 minutes) at most.
        var maxLong = Int.max
        /// Tracks brought by one artist's radio at most.
        var perRadio = Int.max
        /// Songs of the draw before at most.
        var maxRepeated = Int.max
    }

    /// What a song loses for being in the last draws of the mix; in each of
    /// them, it leaves for a while however much it is played.
    static func shownCost(_ key: String, _ c: MixContext) -> Double {
        (c.shown[key] ?? []).reduce(0) { $0 + ([1: 0.35, 2: 0.25, 3: 0.15][$1] ?? 0) }
    }

    static func wasShown(_ key: String, _ c: MixContext) -> Bool { c.shown[key]?.contains(1) ?? false }

    /// `select` with other songs than the draw before; its own come back
    /// only as needed to fill two thirds of what the mix could hold.
    static func rotated(_ picks: [Pick], _ recipe: Recipe, _ c: MixContext, seed: UInt64) -> [Pick] {
        let marked = picks.map { p in
            var q = Pick(song: p.song, track: p.track, score: p.score - shownCost(p.key, c))
            q.repeated = wasShown(p.key, c)
            return q
        }
        var free = recipe
        free.maxRepeated = .max
        let full = select(marked, free, seed: seed).chosen
        let wanted = max(recipe.minimum, full.count * 2 / 3)
        var tight = recipe
        while tight.maxRepeated < full.count {
            let chosen = select(marked, tight, seed: seed).chosen
            if chosen.count >= wanted { return chosen }
            tight.maxRepeated += 3
        }
        return full
    }

    /// The long pieces (over 15 min: extended mixes, SoundCloud mixes) En boucle
    /// and Favoris may hold; three would fill the mix. DJ sets (hearthis, YouTube)
    /// never get there: `gather` leaves them out.
    static let maxSets = 2
    /// A set counts this long toward a mix's length: two sets of an hour
    /// still leave room for tracks.
    static let setLength: TimeInterval = 10 * 60

    /// A song as one mix sees it.
    struct Pick {
        let song: Song
        let track: Track
        let score: Double
        /// The estimated energy (mood mixes).
        var energy = 0.5
        /// Let in by the widened styles.
        var widened = false
        /// In the draw before.
        var repeated = false
        var releaseDate: Date?
        /// The tempo, if known, and how far it is trusted (`TrackTempo.bpm`).
        var bpm: Double?
        var tempoTrust = 0.0
        /// The key, if clear, and how far it is trusted (`TrackTempo.knownKey`).
        var musicKey: DJKey?
        var keyTrust = 0.0

        init(song: Song, track: Track, score: Double) {
            self.song = song
            self.track = track
            self.score = score.isFinite ? score : 0
        }

        var key: String { song.key }
        var artist: String { mainArtist(track) }

        /// The best-trusted tempo and key of any of the song's copies.
        mutating func setTempo(_ tempos: [String: TrackTempo], ids: [String]) {
            guard !tempos.isEmpty else { return }
            let best = ids.compactMap { tempos[$0]?.bpm }.max { $0.trust < $1.trust }
            (bpm, tempoTrust) = (best?.value, best?.trust ?? 0)
            let clearest = ids.compactMap { tempos[$0]?.knownKey }.max { $0.trust < $1.trust }
            (musicKey, keyTrust) = (clearest?.key, clearest?.trust ?? 0)
        }
    }

    struct Selection {
        var chosen: [Pick] = []
        var shortOfFamiliar = false
        var shortOfNew = false
    }

    /// Sorts by score plus Gumbel noise (`tau` × a draw per song, the same
    /// whatever else is in the pool), then walks down the list keeping what
    /// fits the caps, until the target length or the track cap. With a
    /// quota, takes from the familiar list while it is under its share, and
    /// from the other list when one runs out.
    static func select(_ picks: [Pick], _ recipe: Recipe, seed: UInt64) -> Selection {
        let ranked = picks.map { p in (p, p.score + recipe.tau * -log(-log(unitDraw(seed: seed, key: p.key)))) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.key < $1.0.key }
            .map(\.0)
        var out = Selection()
        var perArtist: [String: Int] = [:], perRelease: [String: Int] = [:]
        var total: TimeInterval = 0
        var long = 0
        var repeated = 0
        var perRadio: [String: Int] = [:]
        func isLong(_ p: Pick) -> Bool { p.track.duration > TrackMood.longPiece }
        func fits(_ p: Pick) -> Bool {
            if (perArtist[p.artist] ?? 0) >= (recipe.artistCaps[p.track.artists.first?.id ?? ""] ?? recipe.perArtist) { return false }
            if let r = p.track.releaseId, !r.isEmpty, (perRelease[r] ?? 0) >= recipe.perRelease { return false }
            if isLong(p) && long >= recipe.maxLong { return false }
            if p.repeated && repeated >= recipe.maxRepeated { return false }
            if let radio = p.song.radioOf.min(), (perRadio[radio] ?? 0) >= recipe.perRadio { return false }
            return true
        }
        func take(_ p: Pick) {
            out.chosen.append(p)
            perArtist[p.artist, default: 0] += 1
            if let r = p.track.releaseId, !r.isEmpty { perRelease[r, default: 0] += 1 }
            // A length of 0 is unknown: count a usual track. A set counts
            // little where sets are capped.
            if isLong(p) { long += 1 }
            if p.repeated { repeated += 1 }
            if let radio = p.song.radioOf.min() { perRadio[radio, default: 0] += 1 }
            let length = p.track.duration > 0 ? p.track.duration : 210
            total += isLong(p) && recipe.maxLong < .max ? min(length, setLength) : length
        }
        // Caps only tighten: a track that does not fit now never will.
        func next(_ list: [Pick], _ i: inout Int) -> Pick? {
            while i < list.count {
                let p = list[i]
                i += 1
                if fits(p) { return p }
            }
            return nil
        }
        let familiar = recipe.quota == nil ? ranked : ranked.filter(\.song.familiar)
        let fresh = recipe.quota == nil ? [] : ranked.filter { !$0.song.familiar }
        var i = 0, j = 0, familiarTaken = 0
        while out.chosen.count < recipe.maxTracks && total < recipe.target - 120 {
            let pick: Pick?
            if let quota = recipe.quota {
                if Double(familiarTaken) < quota * Double(out.chosen.count + 1) {
                    if let p = next(familiar, &i) { pick = p } else {
                        pick = next(fresh, &j)
                        if pick != nil { out.shortOfFamiliar = true }
                    }
                } else if let p = next(fresh, &j) {
                    pick = p
                } else {
                    pick = next(familiar, &i)
                    if pick != nil { out.shortOfNew = true }
                }
            } else {
                pick = next(familiar, &i)
            }
            guard let pick else { break }
            if pick.song.familiar { familiarTaken += 1 }
            take(pick)
        }
        return out
    }

    // MARK: Order

    static func byScore(_ picks: [Pick]) -> [Pick] {
        picks.sorted { $0.score != $1.score ? $0.score > $1.score : $0.key < $1.key }
    }

    /// Best first, but never the same main artist as one of the 2 before
    /// when another track is left.
    static func spaced(_ picks: [Pick], first: Pick?) -> [Pick] {
        var remaining = byScore(picks).filter { $0.key != first?.key }
        var out = first.map { [$0] } ?? []
        while !remaining.isEmpty {
            let recent = Set(out.suffix(2).map(\.artist))
            let i = remaining.firstIndex { !recent.contains($0.artist) } ?? 0
            out.append(remaining.remove(at: i))
        }
        return out
    }

    /// The opening track: the best known of the 5 best.
    static func hook(_ picks: [Pick]) -> Pick? {
        byScore(picks).prefix(5).max { a, b in
            if a.song.familiarity != b.song.familiarity { return a.song.familiarity < b.song.familiarity }
            if a.score != b.score { return a.score < b.score }
            return a.key > b.key
        }
    }

    /// Follows an energy curve: each slot, in turn, takes the track whose
    /// energy rank is closest to the curve's rank there, avoiding the artists
    /// of the 2 slots before. Ranks against ranks: the tracks' energy ranks
    /// are evenly spread, so the curve's values are too (a curve that stays
    /// at 0.9 for two thirds of the mix would otherwise spend the most
    /// intense tracks early and end on the calmest). The hook opens the mix
    /// outside the curve. A track far in tempo from the one before costs
    /// more (`tempoCost`), and one whose key clashes a little more; with
    /// neither known, every step costs the same.
    static func arcOrder(_ picks: [Pick], curve: (Double) -> Double, hook: Pick?) -> [Pick] {
        let n = picks.count
        var remaining = byScore(picks).filter { $0.key != hook?.key }
        let m = remaining.count
        let spread = { (i: Int) -> Double in m > 1 ? Double(i) / Double(m - 1) : 0.5 }
        var percentile: [String: Double] = [:]
        let byEnergy = remaining.sorted { $0.energy != $1.energy ? $0.energy < $1.energy : $0.key < $1.key }
        for (i, p) in byEnergy.enumerated() { percentile[p.key] = spread(i) }
        let first = n - m
        let values = (0..<m).map { k in curve(n > 1 ? Double(first + k) / Double(n - 1) : 0) }
        var target = [Double](repeating: 0.5, count: m)
        let slots = (0..<m).sorted { values[$0] != values[$1] ? values[$0] < values[$1] : $0 < $1 }
        for (rank, k) in slots.enumerated() { target[k] = spread(rank) }

        var out = hook.map { [$0] } ?? []
        for k in 0..<m {
            let recent = Set(out.suffix(2).map(\.artist))
            let previous = out.last
            func cost(_ p: Pick) -> Double {
                abs((percentile[p.key] ?? 0.5) - target[k]) + (recent.contains(p.artist) ? 1 : 0) + tempoCost(previous, p) + keyCost(previous, p)
            }
            // `remaining` is best first: the first of equal cost wins.
            var best = 0
            for i in remaining.indices.dropFirst() where cost(remaining[i]) < cost(remaining[best]) { best = i }
            out.append(remaining.remove(at: best))
        }
        return out
    }

    /// A step from `a` to `b` far apart in tempo costs half a curve's width
    /// at most (`FlowOrder.tempoCost`): in a mood mix the curve comes first,
    /// the tempo only picks among tracks of about the right energy.
    static func tempoCost(_ a: Pick?, _ b: Pick) -> Double {
        guard let a else { return 0 }
        return arcTempoWeight * FlowOrder.tempoCost((a.bpm, a.tempoTrust), (b.bpm, b.tempoTrust))
    }

    static let arcTempoWeight = 0.3

    /// The same for the key, weighed against the tempo as in « Enchaîner ».
    static func keyCost(_ a: Pick?, _ b: Pick) -> Double {
        guard let a else { return 0 }
        return arcTempoWeight / FlowOrder.tempoWeight * FlowOrder.keyWeight * FlowOrder.keyCost((a.musicKey, a.keyTrust), (b.musicKey, b.keyTrust))
    }

    /// A mix in the order of « Enchaîner » (`FlowOrder`): the same tracks,
    /// each leading into the next. A mood with a curve of its own keeps it
    /// (Énergie climbs, Détente calms down); the others follow the wave of a playlist.
    public static func flowing(_ mix: GeneratedMix, tempos: [String: TrackTempo], library: UserLibrary,
                               settings: TasteSettings, now: Date = Date()) -> GeneratedMix {
        let mood = (mix.request ?? mix.kind?.request)?.mood
        let arc = mood.flatMap { MoodShape($0).arc }
        var out = mix
        out.tracks = FlowOrder.order(mix.tracks, tempos: tempos, library: library, settings: settings,
                                     shape: arc.map(FlowShape.curve) ?? .wave, now: now)
        out.leadArtists = leadArtists(out.tracks)
        return out
    }

    static func mix(_ picks: [Pick], kind: PersonalMix.Kind?, request: MixRequest?, title: String,
                    notes: [GeneratedMix.Note], inputKey: String, _ c: MixContext) -> GeneratedMix {
        let tracks = picks.map(\.track)
        return GeneratedMix(id: kind?.rawValue ?? "wish", kind: kind, request: request, title: title, tracks: tracks,
                            leadArtists: leadArtists(tracks), notes: notes,
                            period: kind.map { PersonalMix.period($0, now: c.now, calendar: c.calendar) } ?? "",
                            reroll: 0, inputKey: inputKey, generatedAt: c.now)
    }

    /// Up to 3 most frequent main artists, the first met first on a tie:
    /// who the listener will hear most. Names come trimmed (the catalog
    /// sometimes ends one with a space).
    public static func leadArtists(_ tracks: [Track]) -> [String] {
        var count: [String: Int] = [:], firstSeen: [String: Int] = [:]
        for (i, t) in tracks.enumerated() {
            guard let name = t.artists.first?.name.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { continue }
            count[name, default: 0] += 1
            if firstSeen[name] == nil { firstSeen[name] = i }
        }
        let leads = count.keys.sorted { a, b in
            count[a] != count[b] ? count[a]! > count[b]! : firstSeen[a]! < firstSeen[b]!
        }
        return Array(leads.prefix(3))
    }

    /// Scores divided by the best one, so recipes weigh alike.
    static func normalize(_ picks: inout [Pick]) {
        guard let top = picks.map(\.score).max(), top > 0 else { return }
        picks = picks.map { p in
            var q = Pick(song: p.song, track: p.track, score: p.score / top)
            q.energy = p.energy
            q.widened = p.widened
            q.repeated = p.repeated
            q.releaseDate = p.releaseDate
            q.bpm = p.bpm
            q.tempoTrust = p.tempoTrust
            q.musicKey = p.musicKey
            q.keyTrust = p.keyTrust
            return q
        }
    }

    static func mainArtist(_ t: Track) -> String {
        guard let a = t.artists.first else { return "" }
        return a.id.isEmpty ? "name:" + TextNormalizer.normalize(a.name) : a.id
    }
}

// MARK: - Songs

extension MixEngine {
    /// A new release a song came with.
    struct ReleaseTag {
        let date: Date
        let kind: Release.Kind?
        let track: Track
    }

    /// Every copy of one song (`TextNormalizer.songKey`) merged: the
    /// listener's (liked, playlists, plays, history) and the pool's.
    struct Song {
        let key: String
        /// The version to play: the listener's own first, then the most
        /// played, then the lowest id.
        var track: Track
        var ids: [String]
        /// Liked, in a playlist, played or in the history.
        var personal = false
        var liked = false
        /// Hand-made playlists holding it.
        var playlists = 0
        /// All-time plays (P) and months heard (M).
        var plays = 0
        var months = 0
        var playsThisMonth = 0
        var playsLastMonth = 0
        /// When its history entries were played.
        var heard: [Date] = []
        /// When the library last showed a liking for it (`TasteEngine.lastLoved`).
        var loved: Date?
        /// 1 when the listener played it or showed a liking for it in Echo;
        /// else what an import's word counts for its artist (`ImportTrust`).
        var trust = 1.0
        /// Given up on lately, most of it unheard (`ListeningStats.heardShare`).
        var dropped = false
        /// What the pool said about it.
        var genres: [String] = []
        var mood: MoodHint?
        var radioOf: Set<String> = []
        var release: ReleaseTag?

        init(key: String, track: Track, ids: [String]) {
            self.key = key
            self.track = track
            self.ids = ids
        }

        /// 1 heard or loved today, ½ four months ago, 0 with no date at all.
        func recency(_ now: Date) -> Double {
            recency(of: (heard + [loved].compactMap { $0 }).max(), now)
        }

        func recency(of date: Date?, _ now: Date) -> Double {
            date.map { TasteEngine.decay($0, now: now, halfLife: 120 * MixEngine.day) } ?? 0
        }

        /// What a liked song given up on loses; the others are left out.
        var dropCost: Double { dropped ? 0.2 : 0 }

        /// Its average level, by any of its ids.
        func level(_ c: MixContext) -> Double? {
            c.tempos[track.id]?.level ?? ids.lazy.compactMap { c.tempos[$0]?.level }.first
        }

        /// Its tempo, by any of its ids.
        func pace(_ c: MixContext) -> Double? {
            c.tempos[track.id]?.pace ?? ids.lazy.compactMap { c.tempos[$0]?.pace }.first
        }

        var familiar: Bool { plays >= 1 || liked || playlists > 0 }
        /// 0…1: how well the listener knows it.
        var familiarity: Double {
            let f = 1 - exp(-Double(plays) / 3)
            return liked ? max(0.85, f) : f
        }
    }

    /// The listener's songs then the pool's, one per song, sorted by key,
    /// and the song key of every track id met (stats included).
    static func gather(_ c: MixContext, pool: [MixCandidate]) -> (songs: [Song], keyOf: [String: String]) {
        // One copy of each track id: the listener's first (liked, playlists,
        // most played, history), then the pool's.
        var copies: [String: (rank: Int, track: Track)] = [:]
        func offer(_ t: Track, _ rank: Int) {
            // A DJ set is no song of a mix (its "artist" is a channel, « Boiler Room »).
            guard !t.id.isEmpty, !t.isDJSet else { return }
            if let have = copies[t.id] {
                if have.rank < rank { return }
                // The pool may come in any order: the same copy whatever it is.
                if have.rank == rank && (rank < 4 || tiebreak(have.track) <= tiebreak(t)) { return }
            }
            copies[t.id] = (rank, t)
        }
        let handMade = c.library.playlists.filter(\.isHandMade)
        var playsById: [String: Int] = [:]
        for (_, month) in c.stats.months {
            for (id, n) in month.plays where n > 0 { playsById[id, default: 0] += n }
        }
        for s in c.library.likedTracks { offer(s.item, 0) }
        for p in handMade { for t in p.tracks { offer(t, 1) } }
        let mostPlayed = c.stats.tracks.keys.sorted { a, b in
            let (pa, pb) = (playsById[a] ?? 0, playsById[b] ?? 0)
            return pa != pb ? pa > pb : a < b
        }.prefix(500)
        for id in mostPlayed { if let t = c.stats.tracks[id] { offer(t, 2) } }
        for h in c.library.history { offer(h.track, 3) }
        for candidate in pool { offer(candidate.track, 4) }

        var keyOf: [String: String] = [:]
        for (id, copy) in copies { keyOf[id] = songKey(copy.track) }
        for (id, t) in c.stats.tracks where keyOf[id] == nil && !t.isDJSet { keyOf[id] = songKey(t) }

        // Plays by song, over all its ids.
        let thisMonth = ListeningStats.monthKey(c.now, calendar: c.calendar)
        let lastMonth = ListeningStats.monthKey(c.calendar.date(byAdding: .month, value: -1, to: c.now) ?? c.now,
                                                calendar: c.calendar)
        var plays: [String: Int] = [:], months: [String: Set<String>] = [:]
        var current: [String: Int] = [:], previous: [String: Int] = [:]
        for (monthKey, month) in c.stats.months {
            for (id, n) in month.plays where n > 0 {
                guard let key = keyOf[id] else { continue }
                plays[key, default: 0] += n
                months[key, default: []].insert(monthKey)
                if monthKey == thisMonth { current[key, default: 0] += n }
                if monthKey == lastMonth { previous[key, default: 0] += n }
            }
        }

        var ids: [String: [String]] = [:]
        for id in copies.keys { ids[keyOf[id]!, default: []].append(id) }
        var songs: [String: Song] = [:]
        for (key, group) in ids {
            let personalIds = group.filter { copies[$0]!.rank < 4 }
            let choices = personalIds.isEmpty ? group : personalIds
            let available = choices.filter { !c.unavailable.contains($0) }
            let best = (available.isEmpty ? choices : available).min { a, b in
                let (pa, pb) = (playsById[a] ?? 0, playsById[b] ?? 0)
                return pa != pb ? pa > pb : a < b
            }!
            var song = Song(key: key, track: copies[best]!.track, ids: group.sorted())
            song.personal = !personalIds.isEmpty
            song.plays = plays[key] ?? 0
            song.months = months[key]?.count ?? 0
            song.playsThisMonth = current[key] ?? 0
            song.playsLastMonth = previous[key] ?? 0
            songs[key] = song
        }
        for s in c.library.likedTracks { if let key = keyOf[s.item.id] { songs[key]?.liked = true } }
        for p in handMade {
            for key in Set(p.tracks.compactMap { keyOf[$0.id] }) { songs[key]?.playlists += 1 }
        }
        for h in c.library.history { if let key = keyOf[h.track.id] { songs[key]?.heard.append(h.playedAt) } }
        // Plays cut short by the next one, for the time before the stats
        // counted seconds (they hold those plays as whole).
        var cut: [String: Int] = [:]
        for (next, entry) in zip(c.library.history, c.library.history.dropFirst()) where entry.track.duration > 0 {
            // At the same instant: written together (a sync), which tells nothing.
            let gap = next.playedAt.timeIntervalSince(entry.playedAt)
            guard gap >= 1, gap < ListeningStats.droppedShare * entry.track.duration, let key = keyOf[entry.track.id], keyOf[next.track.id] != key else { continue }
            cut[key, default: 0] += 1
        }
        for (key, song) in songs {
            // Not the one playing now, heard in part so far.
            guard let last = song.heard.max(), c.now.timeIntervalSince(last) <= 30 * day,
                  c.now.timeIntervalSince(last) > song.track.duration + 60 else { continue }
            let share = c.stats.heardShare(of: song.ids) ?? 1
            songs[key]?.dropped = share < ListeningStats.droppedShare || cut[key] == song.heard.count
        }
        for (id, date) in TasteEngine.lastLoved(c.library, now: c.now) {
            guard let key = keyOf[id] else { continue }
            let before = songs[key]?.loved ?? .distantPast
            songs[key]?.loved = max(before, date)
        }
        // Liked or put in a playlist in Echo itself, or played here: theirs
        // now. What only an import says counts as much as its artist is
        // played here.
        let trust = ImportTrust(c.library, stats: c.stats)
        var own = Set<String>()
        for s in c.library.likedTracks where !trust.isImported(s.addedAt) {
            if let key = keyOf[s.item.id] { own.insert(key) }
        }
        let imported = c.library.importedPlaylists
        for p in handMade {
            for t in p.tracks where !trust.isImported(added: p.addedDates?[t.id], playlistImported: imported.contains(p.id)) {
                if let key = keyOf[t.id] { own.insert(key) }
            }
        }
        for (key, song) in songs where song.personal && song.plays == 0 && song.heard.isEmpty && !own.contains(key) {
            songs[key]?.trust = song.track.artists.first.map(trust.scale) ?? trust.base
        }

        // What the pool said, merged so that its order does not matter.
        var genres: [String: Set<String>] = [:], moods: [String: [Double]] = [:]
        for candidate in pool {
            guard let key = keyOf[candidate.track.id], songs[key] != nil else { continue }
            if let g = candidate.genre, !g.isEmpty { genres[key, default: []].insert(g) }
            if let m = candidate.mood { moods[key, default: []].append(m.energy) }
            if let a = candidate.radioOf { songs[key]!.radioOf.insert(a) }
            if let date = candidate.releaseDate {
                let tag = ReleaseTag(date: date, kind: candidate.releaseKind, track: candidate.track)
                if let old = songs[key]!.release, !newer(tag, than: old) { continue }
                songs[key]!.release = tag
            }
        }
        for (key, set) in genres { songs[key]?.genres = set.sorted() }
        for (key, energies) in moods {
            let sorted = energies.sorted()
            songs[key]?.mood = MoodHint(energy: sorted.reduce(0, +) / Double(sorted.count), confidence: 0.5)
        }
        return (songs.values.sorted { $0.key < $1.key }, keyOf)
    }

    static func songKey(_ t: Track) -> String { TextNormalizer.listeningKey(title: t.title, artist: t.primaryArtist) }

    static func tiebreak(_ t: Track) -> String {
        "\(t.title)|\(t.releaseId ?? "")|\(t.artworkURL?.absoluteString ?? "")|\(t.duration)"
    }

    static func newer(_ a: ReleaseTag, than b: ReleaseTag) -> Bool {
        if a.date != b.date { return a.date > b.date }
        let (ra, rb) = (a.track.releaseId ?? "", b.track.releaseId ?? "")
        return ra != rb ? ra < rb : a.track.id < b.track.id
    }

    /// What no mix may hold.
    struct Filters {
        let hidden: Set<String>
        /// Song key → its latest skip of the last 90 days.
        let lastSkip: [String: Date]
        let seasonalAllowed: Bool
        let unavailable: Set<String>
        let removed: Set<String>

        init(_ c: MixContext, keyOf: [String: String]) {
            hidden = Set(c.settings.hiddenArtists.map(\.id).filter { !$0.isEmpty })
            var skips: [String: Date] = [:]
            for s in c.settings.skips where c.now.timeIntervalSince(s.at) <= 90 * MixEngine.day {
                guard let key = keyOf[s.trackId] else { continue }
                skips[key] = max(skips[key] ?? .distantPast, s.at)
            }
            lastSkip = skips
            // Christmas songs only before Christmas, and only for someone
            // already playing them.
            let day = c.calendar.dateComponents([.month, .day], from: c.now)
            let seasonalHeard = c.library.history.filter {
                c.now.timeIntervalSince($0.playedAt) <= 30 * MixEngine.day && TrackMood.isSeasonal($0.track)
            }.count
            seasonalAllowed = day.month == 12 && (1...26).contains(day.day ?? 0) && seasonalHeard >= 3
            unavailable = c.unavailable
            removed = c.removed
        }

        func allows(_ s: Song, _ t: Track, allowLong: Bool, noExplicit: Bool) -> Bool {
            if t.artists.contains(where: { hidden.contains($0.id) }) { return false }
            // The last thing the listener did with it was skip it.
            if let skip = lastSkip[s.key], !s.heard.contains(where: { $0 > skip }) { return false }
            if s.dropped && !s.liked { return false }
            if TrackMood.isFiller(t, allowLong: allowLong) { return false }
            if !seasonalAllowed && TrackMood.isSeasonal(t) { return false }
            if noExplicit && t.explicit { return false }
            return !unavailable.contains(t.id) && !removed.contains(s.key)
        }
    }

    /// How much the listener likes an artist, 0…1: √(score / best score) in
    /// the profile, or 0.35 × that of a top-10 artist it is similar to.
    struct Affinity {
        private var values: [String: Double] = [:]

        init(_ c: MixContext) {
            guard let top = c.profile.artists.first?.score, top > 0 else { return }
            for a in c.profile.artists where a.score > 0 { values[a.item.id] = min(1, (a.score / top).squareRoot()) }
            for a in c.profile.artists.prefix(10) {
                let near = 0.35 * (values[a.item.id] ?? 0)
                for r in c.related[a.item.id] ?? [] where (values[r.id] ?? 0) < near { values[r.id] = near }
            }
        }

        func of(_ id: String) -> Double { values[id] ?? 0 }
    }
}
