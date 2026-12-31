import EchoKit
import Foundation
import Observation

/// The mixes made for the listener (« Faits pour vous ») and the last
/// « J'ai envie de… », made by `MixEngine` from snapshots of the stores and
/// kept in Caches/Monochrome/personal-mixes-3.json. A mix on show stays until
/// the next one is ready. Never stored in the library: a mix worth keeping is
/// saved as a playlist.
@MainActor
@Observable
final class MixStore {
    static let shared = MixStore()

    /// Why « J'ai envie de… » gave no mix.
    enum MixError: Error, Equatable {
        /// The catalog did not answer.
        case network
        /// Nothing fits the request, even relaxed.
        case nothing
        /// The caller went away (the sheet closed, a new « Créer »): show nothing.
        case cancelled
    }

    /// What « Renouveler le mix » came to.
    enum Renewal: Equatable {
        /// A new draw is on show.
        case renewed
        /// The new draw holds the same tracks: nothing to renew.
        case unchanged
        /// Offline, or too few tracks: the mix on show stays.
        case failed
    }

    /// Why Siri or Control Center cannot play a mix; the message is shown as is.
    struct Unavailable: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private(set) var mixes: [PersonalMix.Kind: GeneratedMix]
    private(set) var lastWish: GeneratedMix?
    /// Being made now; the previous snapshot stays on show meanwhile.
    private(set) var working: Set<PersonalMix.Kind> = []
    /// « Renouveler le mix » asked and not answered yet.
    private(set) var renewing: Set<PersonalMix.Kind> = []
    /// Made for this period with too few tracks (« Pas encore assez d'écoutes »).
    private(set) var tooFew: Set<PersonalMix.Kind> = []
    /// The catalog did not answer and there is nothing to show (« Mix indisponible pour l'instant »).
    private(set) var failed: Set<PersonalMix.Kind> = []

    /// The order of a refresh: the free ones first, then the catalog's.
    static let refreshOrder: [PersonalMix.Kind] = [.onRepeat, .favorites, .fresh, .discover, .energy, .chill]
    /// `MixCache.removed`'s key for « Retirer » in a « J'ai envie de… » result.
    private static let wishId = "wish"

    @ObservationIgnored private var removed: [String: [String: Date]]
    /// The last draws of each mix (`MixCache.shown`).
    @ObservationIgnored private var shown: [String: [[String]]]
    @ObservationIgnored private let url: URL
    /// The catalog's pace for the mixes, shared with `TempoStore`'s lookups.
    @ObservationIgnored let loader: MixPoolLoader
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// The turn of the last run queued: the next one waits for it, so mixes
    /// are made one after the other and never twice at once.
    @ObservationIgnored private var tail: Turn?
    /// Builds of each kind under way. A cancelled one may linger on a slow
    /// network call (it commits nothing) while the next one works.
    @ObservationIgnored private var builds: [PersonalMix.Kind: Int] = [:]
    /// The period each catalog mix was last made for in this session, when
    /// every source answered: one that came out too short is not asked again
    /// all day.
    @ObservationIgnored private var attempted: [PersonalMix.Kind: String] = [:]
    /// Made before an import that changed the tastes: made again.
    private var outdated: Set<PersonalMix.Kind> = []

    init(url: URL = MixStore.cacheURL, catalog: any MusicCatalog = Catalog.shared) {
        self.url = url
        loader = MixPoolLoader(catalog: catalog)
        var cache = MixCache.load(from: url).pruned(now: Date())
        // The file of the earlier recipes: only what the listener did in it.
        let earlier = url.deletingLastPathComponent().appendingPathComponent("personal-mixes-2.json")
        if earlier != url, !FileManager.default.fileExists(atPath: url.path), FileManager.default.fileExists(atPath: earlier.path) {
            let kept = MixCache.load(from: earlier).pruned(now: Date())
            cache = MixCache(lastWish: kept.lastWish, removed: kept.removed)
            for mix in kept.mixes { cache.note(mix.tracks.map(Self.songKey), for: mix.id) }
            if (try? cache.save(to: url)) != nil { try? FileManager.default.removeItem(at: earlier) }
        }
        var mixes: [PersonalMix.Kind: GeneratedMix] = [:]
        for mix in cache.mixes { if let kind = mix.kind { mixes[kind] = mix } }
        self.mixes = mixes
        lastWish = cache.lastWish
        removed = cache.removed
        shown = cache.shown
    }

    /// In Caches: purgeable, a lost file only means making the mixes again.
    nonisolated static let cacheURL: URL =
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Monochrome", isDirectory: true)
            // A new name when the recipes change: yesterday's mixes are not kept.
            .appendingPathComponent("personal-mixes-3.json")

    /// The mix of a kind as it may be shown and played: without the artists
    /// hidden since it was made, as the other shelves hide them at once.
    func mix(_ kind: PersonalMix.Kind) -> GeneratedMix? { mixes[kind].map(visible) }

    /// `lastWish`, likewise.
    var wish: GeneratedMix? { lastWish.map(visible) }

    /// The mix to show, if it holds enough tracks to be one.
    func ready(_ kind: PersonalMix.Kind) -> GeneratedMix? {
        guard let mix = mix(kind), mix.tracks.count >= kind.minimumTracks else { return nil }
        return mix
    }

    private func visible(_ mix: GeneratedMix) -> GeneratedMix {
        let hidden = Set(TasteStore.shared.settings.hiddenArtists.map(\.id).filter { !$0.isEmpty })
        func isHidden(_ t: Track) -> Bool { t.artists.contains { hidden.contains($0.id) } }
        guard !hidden.isEmpty, mix.tracks.contains(where: isHidden) else { return mix }
        var shown = mix
        shown.tracks.removeAll(where: isHidden)
        shown.leadArtists = MixEngine.leadArtists(shown.tracks)
        return shown
    }

    // MARK: Making

    /// Makes again the mixes whose day has passed, one
    /// after the other, from Home's new releases (Nouveautés waits until the
    /// catalog has answered). `catalog` false: only those made without it (En
    /// boucle, Favoris), while Home's own first loads take Deezer's quota.
    /// Cancelled, it commits nothing of the mix it was making.
    func refresh(catalog: Bool = true) async {
        let releases = Self.homeReleases()
        await queued(()) { store in await store.run(releases, catalog: catalog) }
    }

    /// An import brought in what the listener loves: every mix follows.
    func tastesChanged() {
        outdated = Set(mixes.keys)
        // Written down: the app may close before Home makes them again.
        for kind in mixes.keys { mixes[kind]?.period = "" }
        persist()
        attempted = [:]
        tooFew = []
    }

    /// A mix on show no longer says what they listen to (`refresh` makes it again).
    func isOutdated(_ kind: PersonalMix.Kind) -> Bool {
        guard let mix = mixes[kind] else { return false }
        return outdated.contains(kind)
            || PersonalMix.isOutdated(kind, generatedAt: mix.generatedAt, history: LibraryStore.shared.library.history, now: Date())
    }

    var hasOutdated: Bool { mixes.keys.contains(where: isOutdated) }

    /// « Renouveler le mix »: a new draw now, after the refresh running if any.
    func renew(_ kind: PersonalMix.Kind) async -> Renewal {
        renewing.insert(kind)
        defer { renewing.remove(kind) }
        let releases = Self.homeReleases()
        if kind == .fresh, releases.list == nil {
            if releases.unreachable, mixes[kind] == nil { failed.insert(kind) }
            return .failed
        }
        return await queued(Renewal.failed) { store in await store.build(kind, releases, mode: .renew) }
    }

    /// Home's new releases, as Nouveautés is made from them.
    private struct HomeReleases {
        /// nil until the catalog answered: Nouveautés waits.
        var list: [Release]?
        /// Every lookup answered: a short Nouveautés is a real shortage.
        var complete: Bool
        /// Every lookup of the last try failed.
        var unreachable: Bool
    }

    private static func homeReleases() -> HomeReleases {
        let home = HomeModel.shared
        return HomeReleases(list: home.newReleasesLoaded ? home.newReleases : nil,
                            complete: !home.newReleasesIncomplete, unreachable: home.newReleasesFailed)
    }

    /// Marks the end of a queued run, or its abandon: cancelled, a run
    /// commits nothing, so the next one need not wait for its network calls
    /// to time out (only for the live runs before it).
    @MainActor
    private final class Turn {
        private var over = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            guard !over else { return }
            await withCheckedContinuation { waiting.append($0) }
        }

        func end() {
            guard !over else { return }
            over = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    /// `work` after the runs queued before, if any; cancelling the caller
    /// cancels it, and `fallback` is returned when it did not run.
    @discardableResult
    private func queued<T: Sendable>(_ fallback: T, _ work: @escaping @MainActor (MixStore) async -> T) async -> T {
        let previous = tail
        let turn = Turn()
        tail = turn
        let run = Task { [weak self] () -> T in
            defer { turn.end() }
            await previous?.wait()
            guard let self, !Task.isCancelled else { return fallback }
            return await work(self)
        }
        return await withTaskCancellationHandler { await run.value } onCancel: {
            run.cancel()
            Task { @MainActor in
                await previous?.wait()
                turn.end()
            }
        }
    }

    private func run(_ releases: HomeReleases, catalog: Bool) async {
        if let list = releases.list {
            // Home's new releases come with their genre: learned for nothing.
            var genres: [String: String?] = [:]
            for release in list { if let g = release.genreId { genres[release.id] = g } }
            TasteStore.shared.learn(releaseGenres: genres)
        }
        for kind in Self.refreshOrder {
            guard !Task.isCancelled else { return }
            if kind.usesCatalog && !catalog { continue }
            if kind == .fresh, releases.list == nil {
                if releases.unreachable, mixes[kind] == nil { failed.insert(kind) }
                continue
            }
            _ = await build(kind, releases, mode: .scheduled)
        }
        await reflow(learning: catalog)
    }

    /// The mixes on show in the order of « Enchaîner », again with the tempos
    /// learned since they were made. The same tempos give the same order.
    /// `learning`: En boucle and Favoris did not wait for theirs, asked now.
    private func reflow(learning: Bool) async {
        for kind in Self.refreshOrder {
            guard !Task.isCancelled else { return }
            if learning, !kind.usesCatalog, let ids = mixes[kind]?.tracks.map(\.id) {
                await TempoStore.shared.learnTempos(ids, limit: .seconds(20))
            }
            guard !Task.isCancelled, let mix = mixes[kind] else { continue }
            let ordered = await flowing(mix)
            // Changed meanwhile (« Retirer du mix »): next time.
            guard !Task.isCancelled, ordered.tracks != mix.tracks, mixes[kind] == mix else { continue }
            mixes[kind] = ordered
            persist()
        }
    }

    /// A mix in the order of « Enchaîner »; off the main actor.
    private func flowing(_ mix: GeneratedMix) async -> GeneratedMix {
        let (tempos, library, settings) = (TempoStore.shared.tempos, LibraryStore.shared.library, TasteStore.shared.settings)
        return await Task.detached(priority: .userInitiated) {
            MixEngine.flowing(mix, tempos: tempos, library: library, settings: settings)
        }.value
    }


    /// Why a mix is made.
    private enum BuildMode {
        /// Its period has passed: once a period.
        case scheduled
        /// « Renouveler le mix »: a new draw.
        case renew
        /// A removal left it short: the same draw, topped up.
        case topUp
    }

    /// Makes one kind if its period has passed (or asked to); `.renewed`
    /// when a new snapshot was committed.
    private func build(_ kind: PersonalMix.Kind, _ releases: HomeReleases, mode: BuildMode) async -> Renewal {
        let now = Date()
        let period = PersonalMix.period(kind, now: now, calendar: .current)
        let old = mixes[kind]
        if mode == .scheduled {
            let isOutdated = isOutdated(kind)
            if old?.period == period, !isOutdated { return .unchanged }
            if kind.usesCatalog, attempted[kind] == period, !isOutdated { return .unchanged }
        }
        // A new draw bumps the reroll, a top-up keeps it; a new period starts again at 0.
        let current = old.flatMap { $0.period == period || $0.period.isEmpty ? $0.reroll : nil }
        let reroll: Int
        switch mode {
        // Outdated within its period: another draw, or the same tracks could come back.
        case .scheduled: reroll = current.map { $0 + 1 } ?? 0
        case .renew: reroll = current.map { $0 + 1 } ?? 0
        case .topUp: reroll = current ?? 0
        }
        let seed = PersonalMix.seed(kind, period: period, reroll: reroll)
        working.insert(kind)
        builds[kind, default: 0] += 1
        defer {
            builds[kind, default: 1] -= 1
            if builds[kind] == 0 { working.remove(kind) }
        }

        // The level of what they play tells what is too soft for them.
        if kind.request.map(SoundTaste.applies) == true {
            let unasked = SoundTaste.lookups(context(kind: kind, now: now))
            if !unasked.isEmpty { _ = await TempoStore.shared.learn(unasked) }
            // Their tempos, the most played songs first: a few more each time.
            _ = await TempoStore.shared.listen(SoundTaste.excerpts(context(kind: kind, now: now), limit: 32), limit: .seconds(20))
            guard !Task.isCancelled else { return .failed }
        }
        func currentContext() -> MixContext { context(kind: kind, now: now, toppingUp: mode == .topUp) }
        var c = currentContext()
        let plan = MixEngine.plan(kind, c, newReleases: releases.list ?? [], seed: seed)
        if kind == .fresh, mode != .topUp, var renewed = old, !plan.inputKey.isEmpty, renewed.inputKey == plan.inputKey {
            outdated.remove(kind)
            // The same releases make the same mix: stamped for today; asked
            // for a new draw, nothing to fetch again.
            if mode == .renew { return .unchanged }
            renewed.period = period
            mixes[kind] = renewed
            persist()
            return .renewed
        }
        var pool: [MixCandidate] = []
        var degraded = false
        // Some answers are missing (a source, Home's lookups): a mix that
        // comes out short is no real shortage.
        var partial = kind == .fresh && !releases.complete
        if !plan.sources.isEmpty {
            guard let loaded = await loader.load(plan) else { return .failed }
            pool = loaded.candidates
            degraded = loaded.isDegraded
            if loaded.failed > 0 { partial = true }
            // Découvertes too: its genre filter needs the genres.
            let lookups = MixEngine.genreLookups(pool, c)
            if !lookups.isEmpty {
                guard let genres = await loader.genres(ofReleases: lookups) else { return .failed }
                TasteStore.shared.learn(releaseGenres: genres)
                c = currentContext()
            }
        }
        guard !Task.isCancelled else { return .failed }
        var made = await Self.make(kind, c, pool: pool, seed: seed)
        if let request = kind.request, !degraded {
            made = await settled(made, request, &c, patience: .seconds(60), context: currentContext) { await Self.make(kind, $0, pool: pool, seed: seed) }
        }
        // En boucle and Favoris wait for nothing (Siri asks for them): `reflow`
        // orders them again once their tempos are known.
        if let mix = made {
            if kind.usesCatalog, !degraded { await TempoStore.shared.learnTempos(mix.tracks.map(\.id), limit: .seconds(20)) }
            made = await flowing(mix)
        }
        made = made.map(withoutRemovals)
        guard !Task.isCancelled else { return .failed }

        if degraded {
            // Offline: the mix on show stays (made again next time); without
            // one, what the listener's own tracks make, if enough.
            guard old == nil else { return .failed }
            guard let made else {
                failed.insert(kind)
                return .failed
            }
            commit(made, kind: kind, reroll: reroll, toppedUp: mode == .topUp)
            return .renewed
        }
        if let made {
            if mode == .renew, let old, Set(made.tracks.map(\.id)) == Set(old.tracks.map(\.id)) { return .unchanged }
            attempted[kind] = period
            commit(made, kind: kind, reroll: reroll, toppedUp: mode == .topUp)
            return .renewed
        }
        if partial {
            // Not a real shortage: the mix on show stays, made again next time.
            if old == nil { failed.insert(kind) }
            return .failed
        }
        failed.remove(kind)
        // A new draw or a top-up that came out short leaves the mix on show alone.
        if mode != .scheduled, old != nil { return .failed }
        // Too few tracks now: the old mix would only be stale. With nothing
        // to ask the catalog yet (a new listener), tried again once there is.
        if !plan.sources.isEmpty { attempted[kind] = period }
        mixes[kind] = nil
        tooFew.insert(kind)
        persist()
        return .failed
    }

    /// A mix whose tracks' levels and tempos are known: those Deezer was never
    /// asked about are looked up, the tempos it does not know measured on its
    /// excerpts, and the mix made again, three times at most. `patience`:
    /// how long the measures may take in all.
    private func settled(_ first: GeneratedMix?, _ request: MixRequest, _ c: inout MixContext, patience: Duration, context: () -> MixContext,
                         again: (MixContext) async -> GeneratedMix?) async -> GeneratedMix? {
        var made = first
        let clock = ContinuousClock()
        let deadline = clock.now + patience
        for _ in 0..<3 {
            guard let mix = made else { break }
            let unasked = SoundTaste.lookups(of: mix, request, c)
            let learned = unasked.isEmpty ? false : await TempoStore.shared.learn(unasked)
            let listened = await TempoStore.shared.listen(SoundTaste.excerpts(of: mix, request, context()), limit: deadline - clock.now)
            guard learned || listened, !Task.isCancelled else { break }
            c = context()
            made = await again(c)
        }
        return made
    }

    private func note(_ mix: GeneratedMix, for id: String, replacing: Bool = false) {
        var cache = MixCache(shown: shown)
        cache.note(mix.tracks.map(Self.songKey), for: id, replacing: replacing)
        shown = cache.shown
    }

    private func commit(_ made: GeneratedMix, kind: PersonalMix.Kind, reroll: Int, toppedUp: Bool) {
        var made = made
        made.reroll = reroll
        note(made, for: kind.rawValue, replacing: toppedUp)
        mixes[kind] = made
        outdated.remove(kind)
        failed.remove(kind)
        tooFew.remove(kind)
        persist()
    }

    /// Without what « Retirer du mix » took out while it was being made (its
    /// context was taken before the catalog's answers).
    private func withoutRemovals(_ mix: GeneratedMix) -> GeneratedMix {
        guard let kind = mix.kind else { return mix }
        let keys = MixCache(removed: removed).removedKeys(kind.rawValue, now: Date())
        guard mix.tracks.contains(where: { keys.contains(Self.songKey($0)) }) else { return mix }
        var kept = mix
        kept.tracks.removeAll { keys.contains(Self.songKey($0)) }
        kept.leadArtists = MixEngine.leadArtists(kept.tracks)
        return kept
    }

    /// Off the main actor: a mix weighs a few thousand candidates.
    private nonisolated static func make(_ kind: PersonalMix.Kind, _ c: MixContext, pool: [MixCandidate],
                                         seed: UInt64) async -> GeneratedMix? {
        await Task.detached(priority: .utility) { MixEngine.make(kind, c, pool: pool, seed: seed) }.value
    }

    /// « J'ai envie de… ». `reroll` and `avoid` (the previous draw's song
    /// keys, `songKeys(of:)`): « Régénérer », which also leaves out what
    /// « Retirer » took out of the results before. The mix made becomes
    /// `lastWish`.
    func make(_ request: MixRequest, reroll: Int, avoid: Set<String>) async -> Result<GeneratedMix, MixError> {
        let now = Date()
        // Asked again another day, another mix.
        let seed = request.seed(day: PersonalMix.period(.onRepeat, now: now, calendar: .current), reroll: reroll)
        func wishContext() -> MixContext {
            var c = context(kind: nil, now: now)
            if reroll > 0 { c.removed = MixCache(removed: removed).removedKeys(Self.wishId, now: now) }
            return c
        }
        var c = wishContext()
        let plan = MixEngine.plan(request, c, recommended: HomeModel.shared.recommended, seed: seed)
        var pool: [MixCandidate] = []
        var failures = false
        if !plan.sources.isEmpty {
            guard let loaded = await loader.load(plan) else { return .failure(.cancelled) }
            pool = loaded.candidates
            failures = loaded.failed > 0
            let lookups = MixEngine.genreLookups(pool, c)
            if !lookups.isEmpty {
                guard let genres = await loader.genres(ofReleases: lookups) else { return .failure(.cancelled) }
                TasteStore.shared.learn(releaseGenres: genres)
                c = wishContext()
            }
        }
        guard !Task.isCancelled else { return .failure(.cancelled) }
        let candidates = pool
        func draw(_ snapshot: MixContext) async -> GeneratedMix? {
            await Task.detached(priority: .userInitiated) {
                MixEngine.make(request, snapshot, pool: candidates, seed: seed, avoid: avoid)
            }.value
        }
        let made = await settled(await draw(c), request, &c, patience: .seconds(8), context: wishContext, again: draw)
        guard !Task.isCancelled else { return .failure(.cancelled) }
        // Offline, the listener's own tracks may still make it; with a
        // source missing, nothing found is no answer.
        guard let made else { return .failure(failures ? .network : .nothing) }
        if !failures { await TempoStore.shared.learnTempos(made.tracks.map(\.id), limit: .seconds(6)) }
        var ordered = await flowing(made)
        guard !Task.isCancelled else { return .failure(.cancelled) }
        ordered.reroll = reroll
        note(ordered, for: Self.wishId)
        lastWish = ordered
        // A new « Créer » starts afresh.
        if reroll == 0 { removed[Self.wishId] = nil }
        persist()
        return .success(ordered)
    }

    /// The song keys of a mix's tracks: what « Régénérer » avoids.
    static func songKeys(of mix: GeneratedMix) -> Set<String> { Set(mix.tracks.map(songKey)) }

    // MARK: Using

    /// In the mix's order (« Enchaîner »'s), or shuffled.
    func play(_ mix: GeneratedMix, startAt: Int = 0, shuffled: Bool = false) {
        guard !mix.tracks.isEmpty else { return }
        let player = PlayerController.shared
        if shuffled { player.playShuffled(mix.tracks) } else { player.playInOrder(mix.tracks, startAt: startAt) }
    }

    /// Keeps a mix as a playlist (it will not change any more), with a toast.
    /// `tracks`: the mix's, as edited before saving (else all of them).
    @discardableResult
    func save(_ mix: GeneratedMix, id: UUID = UUID(), named name: String, notes: String? = nil,
              tracks: [Track]? = nil) -> Playlist? {
        var created: Playlist?
        LibraryStore.shared.update {
            created = $0.createPlaylist(id: id, named: name, notes: notes, tracks: tracks ?? mix.tracks, source: PlaylistSource(mix: mix.id))
        }
        if let created { ToastCenter.shared.show("Playlist « \(created.name) » créée", symbol: "checkmark") }
        return created
    }

    /// « Retirer du mix »: out of the mix on show, and out of the next ones
    /// for 30 days (every version of the song). A mix left short is topped
    /// up at once, or it would leave « Faits pour vous » until its next period.
    func remove(_ track: Track, from kind: PersonalMix.Kind) {
        let key = Self.songKey(track)
        removed[kind.rawValue, default: [:]][key] = Date()
        if var mix = mixes[kind] {
            mix.tracks.removeAll { Self.songKey($0) == key }
            mix.leadArtists = MixEngine.leadArtists(mix.tracks)
            mixes[kind] = mix
        }
        persist()
        if let mix = mix(kind), mix.tracks.count < kind.minimumTracks { topUp(kind) }
    }

    /// The same draw again, without what was removed, after the runs queued.
    private func topUp(_ kind: PersonalMix.Kind) {
        let releases = Self.homeReleases()
        guard kind != .fresh || releases.list != nil else { return }
        Task { await queued(Renewal.failed) { store in await store.build(kind, releases, mode: .topUp) } }
    }

    /// « Retirer » in a « J'ai envie de… » result: out of that result, and of
    /// its « Régénérer ».
    func removeFromWish(_ track: Track) {
        guard var wish = lastWish else { return }
        let key = Self.songKey(track)
        removed[Self.wishId, default: [:]][key] = Date()
        wish.tracks.removeAll { Self.songKey($0) == key }
        wish.leadArtists = MixEngine.leadArtists(wish.tracks)
        lastWish = wish
        persist()
    }

    /// Control Center and Siri: the latest mix, in order. En boucle and
    /// Favoris are made on the spot when the day has changed (no catalog
    /// call); the others need the app opened once.
    func playForIntent(_ kind: PersonalMix.Kind) async throws {
        if !kind.usesCatalog {
            let releases = HomeReleases(list: nil, complete: true, unreachable: false)
            _ = await queued(Renewal.failed) { store in await store.build(kind, releases, mode: .scheduled) }
        }
        guard let mix = mix(kind) else {
            if tooFew.contains(kind) { throw Self.shortfall(kind) }
            throw Unavailable(message: "Ce mix n'est pas encore prêt. Ouvrez Echo une fois pour le préparer.")
        }
        guard mix.tracks.count >= kind.minimumTracks else { throw Self.shortfall(kind) }
        play(mix)
    }

    private static func shortfall(_ kind: PersonalMix.Kind) -> Unavailable {
        Unavailable(message: kind == .fresh ? "Aucune nouveauté de vos artistes pour l'instant."
                                            : "Pas encore assez d'écoutes pour ce mix.")
    }

    // MARK: Context

    /// What a mix is made from, as it is now: the engine itself reads nothing.
    private func context(kind: PersonalMix.Kind?, now: Date, toppingUp: Bool = false) -> MixContext {
        let home = HomeModel.shared
        var names: [String: String] = [:]
        for genre in home.genres { names[genre.id] = genre.name }
        for style in SubStyle.all { names[style.id] = style.name }
        let taste = TasteStore.shared
        let removedKeys = kind.map { MixCache(removed: removed).removedKeys($0.rawValue, now: now) } ?? []
        return MixContext(library: LibraryStore.shared.library, stats: StatsStore.shared.stats,
                          settings: taste.settings, profile: taste.profile, related: home.related,
                          genreNames: names, unavailable: PlayerController.shared.unavailable,
                          removed: removedKeys, now: now, calendar: .current, tempos: TempoStore.shared.tempos,
                          shown: MixCache(shown: shown).shownAgo(kind?.rawValue ?? Self.wishId, skippingLatest: toppingUp))
    }

    private static func songKey(_ track: Track) -> String {
        TextNormalizer.listeningKey(title: track.title, artist: track.primaryArtist)
    }

    // MARK: Storage

    private func persist() {
        let cache = MixCache(mixes: PersonalMix.Kind.allCases.compactMap { mixes[$0] }, lastWish: lastWish,
                             removed: removed, shown: shown).pruned(now: Date())
        removed = cache.removed
        saveTask?.cancel()
        let url = url
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            try? cache.save(to: url)
        }
    }

    /// Writes now (the app going to the background), if a write is waiting.
    func flush() {
        guard let saveTask else { return }
        saveTask.cancel()
        self.saveTask = nil
        let cache = MixCache(mixes: PersonalMix.Kind.allCases.compactMap { mixes[$0] }, lastWish: lastWish,
                             removed: removed, shown: shown)
        try? cache.save(to: url)
    }
}

private extension PersonalMix.Kind {
    /// Made from the catalog's answers, not only the listener's own tracks.
    var usesCatalog: Bool { self == .fresh || request != nil }
}
